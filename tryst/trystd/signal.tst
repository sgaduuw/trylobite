// Signals, as crates/trystd's signal has them: their names, sending one,
// holding one off, and catching one to do nothing, to end the input or to be
// told of it.

use env;
use io::Out;
use io::STDOUT;
use layout::ALARM_SIGNAL;
use layout::FOR_SELF;
use layout::KILL_ANY;
use layout::NSIG;
use layout::SIG_BLOCK;
use layout::SIG_DFL;
use layout::SIG_UNBLOCK;
use layout::SIGALRM;
use layout::SIGCHLD;
use layout::SIGCONT;
use layout::SIGFPE;
use layout::SIGHUP;
use layout::SIGINT;
use layout::SIGKILL;
use layout::SIGPIPE;
use layout::SIGQUIT;
use layout::SIGSTOP;
use layout::SIGTERM;
use layout::SIGTSTP;
use layout::SIGTTIN;
use layout::SIGTTOU;
use layout::SIGUSR1;
use layout::SIGUSR2;
use layout::SYS_ALARM;
use layout::SYS_KILL;
use layout::SYS_KILLPG;
use layout::SYS_SIGACTION;
use layout::SYS_SIGMASK;
use process;
use sys::halves;
use sys::tst_sys;

// Add the name of signal `sig`, without SIG: nothing for one without a name.
pub fn say_name(sig: Word, inout o: String) {
    match sig {
        SIGHUP => o.append("HUP"),
        SIGINT => o.append("INT"),
        SIGQUIT => o.append("QUIT"),
        SIGFPE => o.append("FPE"),
        SIGKILL => o.append("KILL"),
        SIGUSR1 => o.append("USR1"),
        SIGUSR2 => o.append("USR2"),
        SIGPIPE => o.append("PIPE"),
        SIGALRM => o.append("ALRM"),
        SIGTERM => o.append("TERM"),
        SIGCHLD => o.append("CHLD"),
        SIGCONT => o.append("CONT"),
        SIGSTOP => o.append("STOP"),
        SIGTSTP => o.append("TSTP"),
        SIGTTIN => o.append("TTIN"),
        SIGTTOU => o.append("TTOU"),
        _ => {}
    }
}

// The signal a name gives, with or without SIG, in any case.
pub fn by_name(name: [Tryte]) -> Option[Word] {
    let short = name[(if name.len() > 3 && alike(name[..3], "SIG") { 3 } else { 0 })..];
    let mut known = String::new();
    for sig in 1..NSIG {
        known.clear();
        say_name(sig, inout known);
        if known.len() > 0 && alike(short, known[..]) {
            return Some(sig);
        }
    }
    None
}

// The signal `s` names, by number or name.
pub fn parse(s: [Tryte]) -> Option[Word] {
    match env::number(s, 10, 6) {
        Some(n) => if n < NSIG { Some(n) } else { None },
        None => by_name(s),
    }
}

// Print every signal that has a name, by number.
pub fn list() -> Result[(), Word] {
    let mut out = Out::to(STDOUT);
    let mut name = String::new();
    for sig in 1..NSIG {
        name.clear();
        say_name(sig, inout name);
        if name.len() > 0 {
            write(inout out, "{:>2} {}\n", sig, name);
        }
    }
    out.flush()
}

// Whether `s` is `upper`, but for the case of its letters.
fn alike(s: [Tryte], upper: [Tryte]) -> bool {
    if s.len() != upper.len() {
        return false;
    }
    for i in 0..s.len() {
        let t = s[i];
        if (if t >= 'a' && t <= 'z' { t - 32 } else { t }) != upper[i] {
            return false;
        }
    }
    true
}

// Send signal `sig` to process `pid`, any but init; 0 only checks that it
// is there.
pub fn kill(pid: Word, sig: Word) -> Result[(), Word] {
    send(SYS_KILL, pid, KILL_ANY, sig)
}

// Send it to `pid`, a child of this program, whoever it runs as.
pub fn kill_child(pid: Word, sig: Word) -> Result[(), Word] {
    send(SYS_KILL, pid, FOR_SELF, sig)
}

// Send it to each process of group `group` that this program started, or
// that those started.
pub fn kill_group(group: Word, sig: Word) -> Result[(), Word] {
    send(SYS_KILLPG, group, FOR_SELF, sig)
}

fn send(call: Word, to: Word, whose: Word, sig: Word) -> Result[(), Word] {
    // SAFETY: neither call names memory.
    let got = unsafe { tst_sys(call, to, whose, sig, 0, 0) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// lib/tryst-catch.s: catch it, and come straight back.
extern fn tst_catch(sig: Word) -> Word;

// Catch signal `sig` and do nothing: it neither ends nor stops this
// program, and its children start with the default again, which they would
// not if it were ignored.
pub fn catch(sig: Word) -> Result[(), Word] {
    // SAFETY: the entry it names only goes back to where the signal came.
    let got = unsafe { tst_catch(sig) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// lib/tryst-end-input.s: catch it, and close standard input.
extern fn tst_end_input(sig: Word) -> Word;

// Have signal `sig` end this program's standard input: from then on every
// read of it fails, one that waits when the signal comes too. For a program
// that has something to save before it ends, which it does where its input
// ends. A process has one entry for every signal it catches, so this holds
// for all of them, those given to catch too, until the next call of either.
pub fn end_input(sig: Word) -> Result[(), Word] {
    // SAFETY: the entry it names closes a descriptor and goes back.
    let got = unsafe { tst_end_input(sig) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// lib/tryst-notice.s: catch it, and have it set the word at `flag` to 1 and
// the alarm of the thread it comes to for now.
extern fn tst_notice(sig: Word, flag: Word) -> Word;

// Have signal `sig` make `flag`, which is to be a static, 1, and ipc::receive
// give a NOTE_ALARM notice, now or when next called, in place of any alarm set
// before: for a server that has something to do before it ends. It is the
// thread the signal comes to whose alarm that is, so every other is to `block`
// it. A process has one entry for every signal it catches, as `end_input`
// says.
pub fn notice(sig: Word, flag: AtomicWord) -> Result[(), Word] {
    // SAFETY: the entry it names writes the one word, a static's, sets an
    // alarm and goes back.
    let got = unsafe { tst_notice(sig, builtin::addr(flag) as Word) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// Have SIGALRM come to this process, which it ends unless caught, once the
// machine's clock reaches `until` (time::ticks), in place of any alarm this
// thread set before, ipc::alarm_until's too; NO_ALARM for none.
pub fn alarm_until(until: DWord) {
    let (low, high) = halves(until);
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_ALARM, low, high, ALARM_SIGNAL, 0, 0) };
}

// Hold signal `sig` off this thread, and those it starts from now on: it
// waits until one lets it in.
pub fn block(sig: Word) { mask(SIG_BLOCK, sig); }

// Let it in again, to this thread alone.
pub fn unblock(sig: Word) { mask(SIG_UNBLOCK, sig); }

fn mask(how: Word, sig: Word) {
    let mut set = 1; // a set has bit 2^sig for each signal
    for _ in 0..sig {
        set *= 2;
    }
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_SIGMASK, how, set, 0, 0, 0) };
}

// End this program by signal `sig`, one that ends a program by default,
// caught or blocked here or not: whoever waits for it hears that it was
// killed. It does not come back.
pub fn end_by(sig: Word) {
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_SIGACTION, sig, SIG_DFL, 0, 0, 0) };
    unblock(sig);
    let _ = kill(process::id(), sig);
}
