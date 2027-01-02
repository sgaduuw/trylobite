// System calls: which routine each number goes to, and the few small calls
// with no subsystem of their own.

use console;
use cred;
use desc;
use devices;
use info;
use ipc;
use jobs;
use kdata;
use layout::E_INVAL;
use layout::E_NOCALL;
use layout::E_PERM;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::LOCK_CLOCK;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_HART;
use layout::PCB_ENDING;
use layout::PCB_PARENT;
use layout::PCB_RGID;
use layout::PCB_RUID;
use layout::POWER_CLOCK;
use layout::POWER_CLOCK_US;
use layout::POWER_MONO;
use layout::POWER_MONO_NS;
use layout::SYS_ALARM;
use layout::SYS_ARM;
use layout::SYS_BRK;
use layout::SYS_CALL;
use layout::SYS_CLOCK;
use layout::SYS_CLOSE;
use layout::SYS_CONOUT;
use layout::SYS_COPYIN;
use layout::SYS_COPYOUT;
use layout::SYS_DRIVE;
use layout::SYS_DUP2;
use layout::SYS_ENVIRON;
use layout::SYS_EXIT;
use layout::SYS_FDFLAGS;
use layout::SYS_FILL;
use layout::SYS_FUTEX;
use layout::SYS_GETCRED;
use layout::SYS_GETPGRP;
use layout::SYS_GETPID;
use layout::SYS_GETTID;
use layout::SYS_GIVE;
use layout::SYS_HART;
use layout::SYS_HARTINFO;
use layout::SYS_INFO;
use layout::SYS_IOCALL;
use layout::SYS_JOIN;
use layout::SYS_KILL;
use layout::SYS_KILLPG;
use layout::SYS_LOADW;
use layout::SYS_LOG;
use layout::SYS_LOOKUP;
use layout::SYS_MONOTONIC;
use layout::SYS_NAME;
use layout::SYS_NOTIFY;
use layout::SYS_ORPHANED;
use layout::SYS_PASS;
use layout::SYS_PHYS;
use layout::SYS_PROC;
use layout::SYS_PUTC;
use layout::SYS_PUTS;
use layout::SYS_RANDOM;
use layout::SYS_READ;
use layout::SYS_RECEIVE;
use layout::SYS_RECV;
use layout::SYS_REGISTER;
use layout::SYS_REPLY;
use layout::SYS_RESERVE;
use layout::SYS_SEND;
use layout::SYS_SETGID;
use layout::SYS_SETGROUPS;
use layout::SYS_SETPGRP;
use layout::SYS_SETUID;
use layout::SYS_SIGACTION;
use layout::SYS_SIGMASK;
use layout::SYS_SIGRETURN;
use layout::SYS_SLEEP;
use layout::SYS_SPAWN;
use layout::SYS_SPAWNAS;
use layout::SYS_SPAWNW;
use layout::SYS_STEPCLOCK;
use layout::SYS_TEXIT;
use layout::SYS_THREAD;
use layout::SYS_WAIT;
use layout::SYS_WAITPID;
use layout::SYS_WINDOW;
use layout::SYS_WRITE;
use layout::SYS_YIELD;
use layout::V_POWER;
use layout::WAIT_EXITED;
use lock;
use names;
use proc::Proc;
use proc::lock_proc;
use proc::unlock_proc;
use procinfo;
use signal;
use space;
use spawn;
use thread;
use wait;
use word::load;

// What happens once a call has run (kernel/syscall.s, on_syscall).
// The outcome alone says what this hart does next: once the kernel lock is
// split another hart may wake, run or bury a sleeper, so nothing reads its
// state after the call (#234).
const RESUME: Word = 0; // the caller goes on
const BLOCKED: Word = 1; // it sleeps: another process runs
const RELEASE: Word = 2; // it has ended: its pages go and it is buried
const YIELD: Word = 3; // it can run again, after those ready

// A second in microseconds.
const MICROS: Word = 1000000;

// The calls whose handlers here take the locks of what they touch and run
// without K (design 7, C1, C3, C4a to C4c3). Written here, by the
// handlers, and not read from free_calls (kernel/data.s), the table ktrap goes
// by: run's assert holds each to the other, which a check reading the table
// could not. A match on numbers close together is one jump through a table
// (tryst.md, section 5), as the assert runs on every call of a checked kernel,
// and eight compares there were enough to move test_syscalls's clock test
// (MEASURED 2026-12-30).
fn runs_free(n: Word) -> bool {
    match n {
        SYS_SEND | SYS_RECV | SYS_YIELD | SYS_GETPID | SYS_HART => true,
        SYS_IOCALL | SYS_READ | SYS_WRITE | SYS_CALL | SYS_RECEIVE | SYS_REPLY => true,
        SYS_COPYIN | SYS_COPYOUT | SYS_ARM | SYS_LOG | SYS_INFO | SYS_PROC => true,
        SYS_SLEEP | SYS_NOTIFY | SYS_ALARM | SYS_CLOCK | SYS_FUTEX | SYS_GETTID => true,
        SYS_HARTINFO | SYS_MONOTONIC | SYS_GETPGRP | SYS_GETCRED | SYS_RANDOM => true,
        SYS_ORPHANED | SYS_WINDOW | SYS_DRIVE | SYS_PHYS | SYS_BRK | SYS_THREAD => true,
        SYS_CLOSE | SYS_GIVE | SYS_DUP2 | SYS_FDFLAGS | SYS_RESERVE | SYS_FILL => true,
        SYS_REGISTER | SYS_LOOKUP | SYS_PASS => true,
        SYS_NAME | SYS_STEPCLOCK | SYS_ENVIRON | SYS_SETPGRP | SYS_KILLPG => true,
        SYS_SIGACTION | SYS_SIGMASK | SYS_SIGRETURN => true,
        SYS_SETUID | SYS_SETGID | SYS_SETGROUPS => true,
        SYS_EXIT | SYS_TEXIT | SYS_SPAWN | SYS_SPAWNW | SYS_SPAWNAS | SYS_LOADW => true,
        SYS_WAIT | SYS_WAITPID | SYS_JOIN | SYS_KILL => true,
        9 | 11 | 12 | 14 => true, // no call: E_NOCALL, which touches nothing
        _ => false,
    }
}

// on_syscall (lib.tst): the number is in `p`'s saved a0, the arguments in a1 to
// a5. A call that gives a value has it stored in the saved a0 here; the others,
// which may block, end the caller or set more registers, do so themselves.
pub fn run(p: Proc) -> Word {
    // A call in free_calls comes without K (kernel/trap.s, ktrap and retry),
    // every other with it.
    debug_assert(lock::held(kdata::klock()) != runs_free(p.get(PCB_A0)));
    let r = match p.get(PCB_A0) {
        SYS_PUTC => {
            console::putc(p.get(PCB_A1));
            0
        }
        SYS_SEND => ipc::send(p),
        SYS_RECV => return blocks(ipc::recv(p)),
        SYS_YIELD => {
            p.set(PCB_A0, 0);
            return YIELD;
        }
        SYS_EXIT => {
            exit(p);
            return RELEASE;
        }
        SYS_GETPID => p.space().pid(),
        SYS_PUTS => console::user_puts(p),
        SYS_SPAWN => spawn::program(p),
        SYS_HART => p.get(PCB_HART),
        SYS_WAIT => return blocks(wait::wait(p)),
        SYS_KILL => wait::kill(p),
        SYS_SPAWNW => {
            spawn::file(p); // its results are in a0 and a1
            return RESUME;
        }
        SYS_CLOSE => desc::close(p),
        SYS_GIVE => desc::give(p),
        SYS_DUP2 => desc::dup2(p),
        SYS_IOCALL => return blocks(desc::iocall(p)),
        SYS_READ => return blocks(desc::io(p, IO_READ, p.get(PCB_A2), p.get(PCB_A3))),
        SYS_WRITE => return blocks(desc::io(p, IO_WRITE, p.get(PCB_A2), p.get(PCB_A3))),
        SYS_FDFLAGS => desc::fdflags(p),
        SYS_CALL => return blocks(ipc::user_call(p)),
        SYS_RECEIVE => return blocks(ipc::receive(p)),
        SYS_REPLY => ipc::reply(p),
        SYS_COPYIN => ipc::copyin(p),
        SYS_COPYOUT => ipc::copyout(p),
        SYS_REGISTER => names::register(p),
        SYS_LOOKUP => return blocks(names::lookup(p)),
        SYS_WINDOW => space::window(p),
        SYS_DRIVE => devices::drive(p),
        SYS_ARM => devices::arm(p),
        SYS_PHYS => space::phys(p),
        SYS_LOG => info::log(p),
        SYS_INFO => info::info(p),
        SYS_PROC => procinfo::info(p),
        SYS_NAME => procinfo::name(p),
        SYS_SLEEP => return blocks(procinfo::sleep(p)),
        SYS_NOTIFY => ipc::notify(p),
        SYS_ALARM => procinfo::alarm(p),
        SYS_BRK => space::brk(p),
        SYS_CLOCK => clock(p),
        SYS_STEPCLOCK => step_clock(p),
        SYS_THREAD => thread::start(p),
        SYS_TEXIT => {
            if thread::exit(p) {
                return RELEASE;
            }
            E_PERM
        }
        SYS_JOIN => return blocks(thread::join(p)),
        SYS_FUTEX => return blocks(thread::futex(p)),
        SYS_GETTID => p.pid(),
        SYS_HARTINFO => info::hartinfo(p),
        SYS_SIGACTION => signal::sigaction(p),
        SYS_SIGMASK => signal::sigmask(p),
        SYS_SIGRETURN => {
            signal::sigreturn(p); // its registers are the frame's, a0 with them
            return RESUME;
        }
        SYS_MONOTONIC => monotonic(p),
        SYS_ENVIRON => spawn::environ(p),
        SYS_WAITPID => return blocks(wait::waitpid(p)),
        SYS_SETPGRP => jobs::setpgrp(p),
        SYS_GETPGRP => jobs::getpgrp(p),
        SYS_KILLPG => jobs::killpg(p),
        SYS_GETCRED => cred::getcred(p),
        SYS_SETUID => cred::set_ids(p, PCB_RUID),
        SYS_SETGID => cred::set_ids(p, PCB_RGID),
        SYS_SETGROUPS => cred::setgroups(p),
        SYS_RANDOM => devices::random(),
        SYS_LOADW => spawn::loadw(p),
        SYS_SPAWNAS => {
            spawn::file_as(p);
            return RESUME;
        }
        SYS_RESERVE => desc::reserve(p),
        SYS_FILL => desc::fill(p),
        SYS_ORPHANED => jobs::group_orphaned(p),
        SYS_PASS => ipc::pass(p),
        SYS_CONOUT => console::conout(p),
        _ => E_NOCALL,
    };
    p.set(PCB_A0, r);
    RESUME
}

// What comes after a call that left its caller asleep, or did not.
fn blocks(asleep: bool) -> Word {
    // Asleep, another hart may run it: nothing of it is read here (design 5.2).
    if asleep { BLOCKED } else { RESUME }
}

// exit(code): how the process ends, every thread of it, with WAIT_EXITED and the
// code (saved a1) for the parent's wait, unless another end comes first: release
// decides, and says it (wait.tst, releases).
fn exit(p: Proc) {
    p.set(PCB_A0, WAIT_EXITED);
    lock::hold_ticks(kdata::exit_hold()); // a kill's window, in tests
    // Read without PROC, a count for tests: an end came after its trap's look.
    if p.space().get(PCB_ENDING) != 0 {
        lock::count(kdata::exit_kills());
    }
}

// clock(): the time of day, seconds in a0 and microseconds in a1: the real-time
// clock plus the offset stepclock keeps. Reading the seconds latches the
// microseconds for this hart, so the two are one moment: nothing else runs on
// this hart between the loads.
fn clock(p: Proc) -> Word {
    lock::take(kdata::clock_lk(), LOCK_CLOCK); // the offset's two words at once
    let mut seconds = load(V_POWER + POWER_CLOCK) + kdata::clock_secs();
    let mut micros = load(V_POWER + POWER_CLOCK_US) + kdata::clock_us();
    lock::give(kdata::clock_lk(), LOCK_CLOCK);
    if micros >= MICROS {
        micros -= MICROS;
        seconds += 1;
    }
    p.set(PCB_A1, micros);
    seconds
}

// monotonic(): the machine's monotonic clock, seconds since it started in a0
// and nanoseconds in a1 (detrytus platform.md, The monotonic clock). Nothing
// steps it, so the kernel adds nothing; reading the seconds latches the
// nanoseconds for this hart, as with clock.
fn monotonic(p: Proc) -> Word {
    let seconds = load(V_POWER + POWER_MONO);
    p.set(PCB_A1, load(V_POWER + POWER_MONO_NS));
    seconds
}

// stepclock(seconds, micros): move the time of day by a1 seconds and a2
// microseconds, both of one sign. The machine's clock cannot be set (detrytus
// platform.md, The real-time clock), so the kernel keeps an offset from it, its
// microseconds always 0..MICROS. Only init's children may (and their threads):
// the servers and the programs /etc/init names, not what the shell runs.
fn step_clock(p: Proc) -> Word {
    let (s, us) = (p.get(PCB_A1), p.get(PCB_A2));
    // Init is process 0; a thread asks as its process does. Under PROC, as
    // leave makes init's children NO_PARENT's when it dies (design 6).
    lock_proc();
    let ours = p.space().get(PCB_PARENT) == 0;
    unlock_proc();
    if !ours {
        return E_PERM;
    }
    if us <= -MICROS || us >= MICROS || (s < 0 && us > 0) || (s > 0 && us < 0) {
        return E_INVAL;
    }
    lock::take(kdata::clock_lk(), LOCK_CLOCK);
    let was = kdata::clock_secs();
    let mut secs = was + s;
    let mut micros = kdata::clock_us() + us;
    if micros >= MICROS {
        micros -= MICROS;
        secs += 1;
    } else if micros < 0 {
        micros += MICROS;
        secs -= 1;
    }
    // Boot moved with the clock, so uptime (SI_BOOTED) stays true.
    kdata::set_booted(kdata::booted() + secs - was);
    kdata::set_clock(secs, micros);
    lock::give(kdata::clock_lk(), LOCK_CLOCK);
    0
}
