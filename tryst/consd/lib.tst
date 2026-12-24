// The console server: the console's driver, as a process, built as a
// section of the kernel image (tools/server.py). Its entry is consd_main,
// which servers/consd/consd.s calls. It drives source SRC_CONSOLE, so the
// console's registers are mapped into it and its input interrupts come to
// it as notices, and registers as "console", protocol CONSOLE_PROTOCOL,
// before it takes its first call; clients find it by that name
// (SYS_LOOKUP). The kernel still prints its own messages to the console's
// output directly, and SYS_PUTC and SYS_PUTS with them: that is its log.
//
// A console call is a SYS_CALL with a CN_ operation. The server also
// answers descriptor calls, IO_READ, IO_WRITE and IO_WINSIZE, on its one
// handle, CONSOLE_HANDLE, which CN_OPEN gives the caller as a descriptor:
// the shell makes that its standard input, output and error, and programs
// it starts inherit them, so they reach the console with SYS_READ and
// SYS_WRITE.
//
// Input passes through the server (typed.tst), so that Ctrl-C can be seen
// while nobody reads. It reads the console only while a process waits for
// input (readers.tst), or while the console has a foreground
// (foreground.tst): a Ctrl-C then interrupts that process (SIGINT), or a
// Ctrl-Z stops it (SIGTSTP), instead of being read. Otherwise the console
// is left alone, so input typed ahead waits in it for whoever comes to
// read it, and a Ctrl-C typed ahead finds the program it was meant for. A
// reader's call is held, unanswered, until there is a code point for it,
// or until the kernel says its caller has a caught signal waiting or has
// stopped (NOTE_INTR), when it is answered E_INTR, to be made again. A
// read is answered once, with all it gets, so a held read has had nothing.
//
// The shell names each job it runs with CN_FOREGROUND, and the server
// signals it on the shell's behalf, which the kernel allows a driver. A
// process that leads its group stands for the group, which SYS_KILLPG
// signals whole: every program of a pipeline, and what they start. A
// process that is not the caller's child is not refused when named, but
// the kill then fails, and the key is read as an ordinary code point.
// CN_KEYS names a foreground for which Ctrl-C and Ctrl-Z are keys, as the
// shell's prompt wants them.
//
// While the console has a foreground, a process of another group that
// reads it is a background job wanting input meant for the foreground, and
// is answered as Unix answers one (refuse_background).

mod foreground;
mod readers;
mod sys;
mod typed;

use foreground::Foreground;
use readers::Read;
use readers::Readers;
use typed::Typed;
use layout::CN_FOREGROUND;
use layout::CN_GETC;
use layout::CN_KEYS;
use layout::CN_OPEN;
use layout::CN_WRITE;
use layout::CONSOLE_EMPTY;
use layout::CONSOLE_HANDLE;
use layout::CONSOLE_PROTOCOL;
use layout::E_BADF;
use layout::E_FAULT;
use layout::E_INTR;
use layout::E_INVAL;
use layout::E_IO;
use layout::FROM_KERNEL;
use layout::GETC_NONE;
use layout::IO_READ;
use layout::IO_WINSIZE;
use layout::IO_WRITE;
use layout::KILL_ANY;
use layout::KILL_CAUGHT;
use layout::KILL_STOPPED;
use layout::NOTE_ENDED;
use layout::NOTE_INTR;
use layout::NOTE_IRQ;
use layout::NO_FOREGROUND;
use layout::NPROC;
use layout::PROCINFO;
use layout::SIGTTIN;

const CHUNK: Word = 243; // trytes a write copies in at a time

struct Server {
    // The console's output register: kept here, not a constant where it is
    // used, since the compiler would load a constant again for each tryte
    // printed, two more steps on four.
    output: *mut Word,
    // In the heap, with no Tryst value in them: a procinfo record, at a
    // word's address, and CHUNK trytes for what is on its way.
    record: Word,
    chunk: Word,
    readers: Readers,
    typed: Typed,
    foreground: Foreground,
    closed: bool, // the console: no more is typed
}

pub fn consd_main() {
    trysrv::set_name("consd\0"); // for ps: a program of the image has no argv[0]
    match set_up() {
        Ok(heap) => serve(heap),
        Err(why) => trysrv::exit(why),
    }
}

// The answer of a system call, a failure if it is negative.
fn tried(answer: Word) -> Result[Word, Word] {
    if answer < 0 { Err(answer) } else { Ok(answer) }
}

// Take the console, make the heap and register: where the heap is, or why
// it cannot serve.
fn set_up() -> Result[Word, Word] {
    tried(sys::drive())?;
    let heap = trysrv::heap();
    tried(trysrv::grow(heap + PROCINFO + CHUNK))?;
    tried(trysrv::register_as("console\0", CONSOLE_PROTOCOL))?;
    Ok(heap)
}

fn serve(heap: Word) {
    // The heap starts at a page's first tryte, and the next is a word's
    // address.
    let mut server = Server {
        output: sys::output(),
        record: heap + 1,
        chunk: heap + PROCINFO,
        readers: Readers::new(),
        typed: Typed::new(),
        foreground: Foreground::nobody(),
        closed: false,
    };
    let mut words: [Word; 5] = [0; 5];
    loop {
        let sender = sys::receive(inout words);
        if sender == FROM_KERNEL {
            server.notice(words[0], words[1]);
        } else {
            server.call(sender, words[0], words[1], words[2], words[3]);
        }
    }
}

impl Server {
    // Process `who`'s call `op`, with its arguments. A descriptor's names
    // the handle first.
    fn call(inout self, who: Word, op: Word, a: Word, b: Word, c: Word) {
        if op == CN_GETC {
            self.read(who, Read { most: 1, buffer: 0, getc: true });
        } else if op == CN_WRITE {
            self.write(who, a, b);
        } else if op == CN_FOREGROUND {
            self.name(who, a, false);
        } else if op == CN_KEYS {
            self.name(who, a, true);
        } else if op == CN_OPEN {
            trysrv::reply(who, trysrv::give(who, CONSOLE_HANDLE));
        } else if op != IO_READ && op != IO_WRITE && op != IO_WINSIZE {
            trysrv::reply(who, E_INVAL);
        } else if a != CONSOLE_HANDLE {
            trysrv::reply(who, E_BADF);
        } else if op == IO_WRITE {
            self.write(who, b, c);
        } else if op == IO_WINSIZE {
            // 0 and 0 if the console does not know its size.
            trysrv::reply_with(who, sys::register(sys::ROWS), sys::register(sys::COLUMNS));
        } else if c < 0 {
            trysrv::reply(who, E_INVAL);
        } else if c == 0 {
            trysrv::reply(who, 0);
        } else {
            self.read(who, Read { most: c, buffer: b, getc: false });
        }
    }

    // Hold process `who`'s read until there is input for it.
    fn read(inout self, who: Word, read: Read) {
        self.readers.hold(who, read);
        self.pass();
    }

    // Print the `n` trytes at `buffer`, process `who`'s. A chunk that
    // cannot be copied in ends it: the answer is how many were printed
    // before, so a caller that writes the rest again prints nothing twice,
    // and E_FAULT only when none were.
    fn write(self, who: Word, buffer: Word, n: Word) {
        if n < 0 {
            trysrv::reply(who, E_INVAL);
            return;
        }
        let mut done = 0;
        while done < n {
            let some = (n - done).min(CHUNK);
            if trysrv::copy_in(who, buffer + done, self.chunk, some) != 0 {
                trysrv::reply(who, if done != 0 { done } else { E_FAULT });
                return;
            }
            sys::print(self.output, self.chunk, some);
            done += some;
        }
        trysrv::reply(who, n);
    }

    // foreground(process), or keys(process): give the console to a process,
    // the caller's child, or to nobody. It may have a Ctrl-C or Ctrl-Z
    // waiting for it.
    fn name(inout self, who: Word, process: Word, keys: bool) {
        if process == NO_FOREGROUND {
            self.foreground = Foreground::nobody();
        } else if process < 0 || process >= NPROC {
            trysrv::reply(who, E_INVAL);
            return;
        } else {
            self.foreground = Foreground::of(process, sys::group_of(process), who, keys);
        }
        trysrv::reply(who, 0);
        self.signal_typed_ahead();
        self.pass();
    }

    // A key typed ahead, and kept since it ended nothing then, is for the
    // foreground just named. The pass goes on after it, unlike after a key
    // from the console (take_in): give answers every held reader while
    // anything is typed, so with input left no reader is held, and none can
    // be the foreground's, stopped or about to run a handler.
    fn signal_typed_ahead(inout self) {
        for k in 0..self.typed.count {
            let signal = self.foreground.signal(self.typed.at(k));
            if signal != 0 {
                if self.send(signal) {
                    self.typed.take(k + 1); // and what was typed before it
                }
                return;
            }
        }
    }

    fn notice(inout self, what: Word, about: Word) {
        if what == NOTE_IRQ {
            self.pass(); // something is typed, or the console has closed
        } else if what == NOTE_INTR {
            // Reader `about` (a thread's slot, if a thread reads) has a
            // caught signal waiting, or its process has stopped. What comes
            // later is for its next read. No pass: the next notice may name
            // another reader, which must not be given input first. One that
            // reads no more (answered since) is left alone; the kernel
            // names only a held caller, so that is a guard.
            if self.readers.end(about) {
                trysrv::reply(about, E_INTR);
            }
        } else if what == NOTE_ENDED {
            self.readers.end(about);
            if self.foreground.ends_with(about) {
                self.foreground = Foreground::nobody();
            }
        }
        // NOTE_CLOSED: the one handle needs no tidying.
    }

    // Take in what is typed, give the readers what there is for them, and
    // let the console interrupt while it is still wanted.
    fn pass(inout self) {
        if self.take_in() {
            self.give();
        }
        self.arm();
    }

    // Take code points from the console until there are enough for the
    // readers, no more fit or it has none. No more than the readers need, so
    // that input typed ahead stays in the console, where a later Ctrl-C
    // finds the program it was meant for. But with a foreground that takes
    // signals, everything, to find a Ctrl-C, which throws away what was
    // typed before it, as a terminal does.
    //
    // False if a key signalled the foreground. That ends the pass, and the
    // rest waits in the console for its interrupt: the kernel's notices for
    // the foreground's held reads come before that, so a reader the key
    // stopped, or whose handler is to run, is answered before anything
    // typed after the key is given out.
    fn take_in(inout self) -> bool {
        while !self.closed && !self.typed.is_full() {
            if !self.foreground.takes_signals() && self.typed.count >= self.readers.waiting {
                break;
            }
            let code = sys::next_typed();
            if code < 0 {
                self.closed = code != CONSOLE_EMPTY; // or any other negative
                break;
            }
            let signal = self.foreground.signal(code);
            if signal != 0 && self.send(signal) {
                self.typed.take(self.typed.count);
                return false;
            }
            // A key that ended nothing is kept too, for the next foreground
            // or a reader.
            self.typed.push(code);
        }
        true
    }

    // Send the foreground `signal`, for the process that named it: whether
    // it did something. A foreground that ends reads nothing more, and the
    // console is nobody's; one that goes on, or stops, keeps the console,
    // and its reads are the kernel's to end (NOTE_INTR), as a read whose
    // signal is ignored or blocked goes on as if no key had come. No reader
    // is compared with the foreground here: its slot may be a thread's.
    fn send(inout self, signal: Word) -> bool {
        let process = self.foreground.process;
        let namer = self.foreground.namer;
        let came = if self.foreground.leads {
            sys::kill_group(self.foreground.group, namer, signal)
        } else {
            sys::kill(process, namer, signal)
        };
        if came == 0 {
            self.readers.end(process);
            self.foreground = Foreground::nobody();
        }
        came == 0 || came == KILL_CAUGHT || came == KILL_STOPPED
    }

    // Give each reader, in process order, what there is for it; once the
    // console has closed and nothing is left, the end.
    fn give(inout self) {
        let mut left = self.readers.waiting;
        let mut who = 0;
        while left > 0 {
            let read = self.readers.reads[who];
            if read.most != 0 {
                left -= 1;
                if !self.refuse_background(who) && (self.typed.count != 0 || self.closed) {
                    self.readers.end(who);
                    self.answer(who, read);
                }
            }
            who += 1;
        }
    }

    // Answer process `who`'s `read` with what is typed, as much as it takes,
    // or with the end if nothing is. All that is typed fits the chunk
    // (typed::MOST). It is taken once its reader has it: a reader that has
    // gone, or whose buffer is not its own, leaves it for the next.
    fn answer(inout self, who: Word, read: Read) {
        let n = read.most.min(self.typed.count);
        let mut says = n;
        if read.getc {
            says = if n == 0 { GETC_NONE } else { self.typed.at(0) };
        } else {
            for k in 0..n {
                sys::put(self.chunk + k, self.typed.at(k));
            }
            if trysrv::copy_out(who, self.chunk, read.buffer, n) != 0 {
                trysrv::reply(who, E_FAULT);
                return;
            }
        }
        if trysrv::reply(who, says) >= 0 {
            self.typed.take(n);
        }
    }

    // Whether process `who`, which reads, is in the background, and so has
    // its answer. As on Unix: E_IO, and nothing is sent, if a SIGTTIN would
    // stop nothing, since E_INTR would have it read again for ever, or if
    // its group is orphaned, since nobody is left to continue it. Otherwise
    // its group is sent SIGTTIN, and the read ends with E_INTR whatever came
    // of that: it reads again once it goes on, or after its handler. This is
    // decided before anything is sent, as what a kill returns comes after
    // the signal. A reader that has gone by then gets E_IO.
    fn refuse_background(inout self, who: Word) -> bool {
        if self.foreground.group < 0 {
            return false; // no foreground: anyone reads
        }
        let group = sys::group_of(who);
        if group <= 0 || group == self.foreground.group {
            return false; // gone, or init's group, which holds the servers
        }
        self.readers.end(who);
        if trysrv::procinfo(who, self.record) != 0
            || sys::orphaned(group) != 0
            || sys::ignores_ttin(self.record)
        {
            trysrv::reply(who, E_IO);
        } else {
            sys::kill_group(group, KILL_ANY, SIGTTIN);
            trysrv::reply(who, E_INTR);
        }
        true
    }

    // Let the console interrupt, once, while someone wants its input: a
    // reader, or a foreground that a key may signal.
    fn arm(self) {
        if !self.closed
            && !self.typed.is_full()
            && (self.foreground.takes_signals() || self.readers.waiting != 0)
        {
            sys::arm();
        }
    }
}
