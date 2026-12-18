//! rsig: trystd's signals, tried from inside a program (tests/test_signals.py).
//! Handlers only count, in atomics; the program says what it found.
#![no_std]

use core::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use trystd::prelude::*;
use trystd::os::{self, State};
use trystd::process::Command;
use trystd::signal::{self, Handler, SigSet};
use trystd::sys::{self, word};
use trynum::Word;

trystd::main!(run);

static COUNT: AtomicI32 = AtomicI32::new(0);
static LAST: AtomicI32 = AtomicI32::new(0);
static TOOK: AtomicI32 = AtomicI32::new(-1);
static CHILDREN: AtomicI32 = AtomicI32::new(0);
static GO: AtomicBool = AtomicBool::new(false);
static NESTED: AtomicBool = AtomicBool::new(false);
static IN_FIRST: AtomicBool = AtomicBool::new(false);
static FIRST_GOT_42: AtomicBool = AtomicBool::new(false);
static USR1_TRAP: AtomicBool = AtomicBool::new(true);
static FPE: AtomicBool = AtomicBool::new(false);

fn count(sig: Word) {
    // `rsig fpe`: whether a sent signal's handler sees a trap, and
    // SIGFPE's, which says the trap and ends (a return divides again).
    USR1_TRAP.store(signal::trap().is_some(), Ordering::SeqCst);
    if FPE.load(Ordering::SeqCst) {
        match signal::trap() {
            Some(t) => sayln!("trap ", t.cause, " ", t.tval),
            None => sayln!("no trap"),
        }
        trystd::process::exit_w(Word::ZERO);
    }
    COUNT.fetch_add(1, Ordering::SeqCst);
    LAST.store(sig.to_i32().unwrap_or(-1), Ordering::SeqCst);
    // `nested_calls`'s first handler: a recv of its own, which SIGUSR2
    // cuts short.
    if NESTED.load(Ordering::SeqCst) {
        IN_FIRST.store(true, Ordering::SeqCst);
        sys::call_w(word::SYS_RECV, &[]);
        FIRST_GOT_42.store(sys::more_w(0) == Word::new(42), Ordering::SeqCst);
    }
}

/// Which thread ran it, from a call of its own: a word call, as the
/// handler in `handler_calls` must make.
fn took(_: Word) {
    let id = sys::call_w(word::SYS_GETTID, &[]);
    TOOK.store(id.to_i32().unwrap_or(-1), Ordering::SeqCst);
}

fn child_ended(_: Word) {
    CHILDREN.fetch_add(1, Ordering::SeqCst);
}

/// What `a` holds, as a word.
fn load(a: &AtomicI32) -> Word {
    Word::new(a.load(Ordering::SeqCst).into())
}

/// Whether the thread numbered `id` took the signal (`took`).
fn took_by(id: Word) -> bool {
    load(&TOOK) == id
}

/// A bool as println! said it.
fn yes(b: bool) -> &'static str {
    if b { "true" } else { "false" }
}

/// A handler that makes a call of its own, while the signal has cut
/// main's recv short: the recv goes again with its own words (#241).
fn handler_calls() -> io::Result<()> {
    signal::signal_w(word::SIGUSR1, Handler::Catch(took))?;
    let main_w = thread::current_id_w();
    let worker = thread::spawn(move || {
        signal::block(SigSet::of_w(&[word::SIGUSR1])).ok();
        while os::process_w(main_w).map(|p| p.state) != Some(State::Recv) {
            thread::yield_now();
        }
        signal::kill_w(main_w, word::SIGUSR1).ok();
        sys::call_w(word::SYS_SEND, &[main_w, Word::new(42)])
    });
    let got = sys::call_w(word::SYS_RECV, &[]);
    let value = sys::more_w(0);
    let sent = worker.join().unwrap_or(Word::new(-2));
    let took = Word::from(u8::from(took_by(main_w)));
    sayln!("handler took ", took, " recv ", got, " ", value, " sent ", sent);
    Ok(())
}

/// `handler_calls` on a spawned thread, whose words are the block
/// thread::spawn gives it: main blocks the signal, so the worker takes
/// it in its recv.
fn thread_handler_calls() -> io::Result<()> {
    signal::signal_w(word::SIGUSR1, Handler::Catch(took))?;
    let me = thread::current_id_w();
    let worker = thread::spawn(|| {
        let got = sys::call_w(word::SYS_RECV, &[]);
        (got, sys::more_w(0))
    });
    signal::block(SigSet::of_w(&[word::SIGUSR1]))?;
    let id_w = worker.id_w();
    while os::process_w(id_w).map(|p| p.state) != Some(State::Recv) {
        thread::yield_now();
    }
    signal::kill_w(me, word::SIGUSR1).ok();
    let sent = sys::call_w(word::SYS_SEND, &[id_w, Word::new(42)]);
    let (got, value) = worker.join().unwrap_or((Word::new(-2), Word::new(-2)));
    let took = Word::from(u8::from(took_by(id_w)));
    sayln!("thread handler took ", took, " recv ", got, " ", value, " sent ", sent);
    signal::unblock(SigSet::of_w(&[word::SIGUSR1]))?;
    Ok(())
}

/// A handler cut short by another signal whose handler calls: each
/// recv, main's and the first handler's, goes again as itself.
fn nested_calls() -> io::Result<()> {
    NESTED.store(true, Ordering::SeqCst);
    signal::signal_w(word::SIGUSR1, Handler::Catch(count))?;
    signal::signal_w(word::SIGUSR2, Handler::Catch(took))?;
    let main_w = thread::current_id_w();
    let worker = thread::spawn(move || {
        signal::block(SigSet::of_w(&[word::SIGUSR1, word::SIGUSR2])).ok();
        while os::process_w(main_w).map(|p| p.state) != Some(State::Recv) {
            thread::yield_now();
        }
        signal::kill_w(main_w, word::SIGUSR1).ok();
        while !IN_FIRST.load(Ordering::SeqCst)
            || os::process_w(main_w).map(|p| p.state) != Some(State::Recv)
        {
            thread::yield_now();
        }
        signal::kill_w(main_w, word::SIGUSR2).ok();
        sys::call_w(word::SYS_SEND, &[main_w, Word::new(42)]);
        // 42 may wait in the mailbox until the first handler takes it.
        loop {
            let r = sys::call_w(word::SYS_SEND, &[main_w, Word::new(43)]);
            if r != word::E_FULL {
                return r;
            }
            thread::yield_now();
        }
    });
    let got = sys::call_w(word::SYS_RECV, &[]);
    let value = sys::more_w(0);
    let sent = worker.join().unwrap_or(Word::new(-2));
    let took = Word::from(u8::from(took_by(main_w)));
    let first = Word::from(u8::from(FIRST_GOT_42.load(Ordering::SeqCst)));
    sayln!("nested took ", took, " first ", first, " main ", got, " ", value, " sent ", sent);
    Ok(())
}

/// 7 over `by`, one `div` for both `fpe` modes.
#[inline(never)]
fn divide(by: Word) -> Word {
    Word::new(7).wrapping_div(by)
}

/// rsig fpe (or fpe-default, SIGFPE at its default): what signal::trap
/// says outside a handler, in a sent signal's, and in SIGFPE's.
fn traps(catch: bool, zero: Word) -> io::Result<()> {
    if catch {
        let none = |t: bool| if t { "some" } else { "none" };
        signal::signal_w(word::SIGUSR1, Handler::Catch(count))?;
        signal::raise_w(word::SIGUSR1)?;
        let usr1 = USR1_TRAP.load(Ordering::SeqCst);
        sayln!("outside ", none(signal::trap().is_some()), " usr1 ", none(usr1));
        FPE.store(true, Ordering::SeqCst);
        signal::signal_w(word::SIGFPE, Handler::Catch(count))?;
    }
    sayln!("quotient ", divide(zero));
    Ok(())
}

fn run() -> io::Result<()> {
    let args: Vec<&str> = env::args().collect();
    if let Some(&mode) = args.get(1).filter(|m| m.starts_with("fpe")) {
        // 0, from the arguments so the compiler cannot see it.
        let zero = Word::from_usize(args.len()).unwrap_or(Word::ONE) - Word::new(2);
        return traps(mode == "fpe", zero);
    }
    if args.get(1) == Some(&"sleep") {
        loop {
            thread::sleep_ticks_w(Word::new(100_000));
        }
    }
    if args.get(1) == Some(&"call") {
        return handler_calls();
    }
    if args.get(1) == Some(&"thread-call") {
        return thread_handler_calls();
    }
    if args.get(1) == Some(&"nested-call") {
        return nested_calls();
    }

    signal::signal_w(word::SIGUSR1, Handler::Catch(count))?;
    signal::raise_w(word::SIGUSR1)?;
    sayln!("raised ", load(&COUNT), " ", load(&LAST));

    signal::signal_w(word::SIGUSR2, Handler::Catch(count))?;
    signal::block(SigSet::of_w(&[word::SIGUSR2]))?;
    signal::raise_w(word::SIGUSR2)?;
    sayln!("blocked ", load(&COUNT));
    let had = signal::unblock(SigSet::of_w(&[word::SIGUSR2]))?;
    sayln!("unblocked ", load(&COUNT), " ", load(&LAST), " had ", yes(had.contains_w(word::SIGUSR2)));

    let was = signal::signal_w(word::SIGTERM, Handler::Ignore)?;
    signal::raise_w(word::SIGTERM)?;
    let was = match was {
        Handler::Default => "Default",
        Handler::Ignore => "Ignore",
        Handler::Catch(_) => "Catch",
    };
    Line::new().str("ignored, was ").str(was).print().ok();
    sayln!("kill refused ", yes(signal::signal_w(word::SIGKILL, Handler::Ignore).is_err()));

    signal::signal_w(word::SIGALRM, Handler::Catch(count))?;
    let before = load(&COUNT);
    signal::alarm_w(Word::new(2_000))?;
    // A sleep the alarm cuts short goes on to its end.
    thread::sleep_ticks_w(Word::new(20_000));
    sayln!("alarm ", load(&COUNT) - before, " ", load(&LAST));

    // Blocked here, once the worker has started with this thread's mask
    // as it was, the signal can only go to the worker.
    signal::signal_w(word::SIGUSR1, Handler::Catch(took))?;
    let worker = thread::spawn(|| {
        GO.store(true, Ordering::SeqCst);
        while TOOK.load(Ordering::SeqCst) < 0 {
            thread::yield_now();
        }
        thread::current_id_w()
    });
    signal::block(SigSet::of_w(&[word::SIGUSR1]))?;
    while !GO.load(Ordering::SeqCst) {
        thread::yield_now();
    }
    signal::raise_w(word::SIGUSR1)?;
    let tid = worker.join().unwrap_or(Word::new(-2));
    sayln!("thread took it ", yes(took_by(tid)));
    signal::unblock(SigSet::of_w(&[word::SIGUSR1]))?;

    signal::signal_w(word::SIGCHLD, Handler::Catch(child_ended))?;
    // The child keeps the SIGTERM this process ignores: SIGINT ends it.
    let mut child = Command::new("rsig").arg("sleep").spawn()?;
    child.signal_w(word::SIGTERM)?;
    child.signal_w(word::SIGINT)?;
    let status = child.wait()?;
    // As ExitStatus's Display and Option's Debug wrote them.
    let mut line = Line::new();
    line.str("child ");
    match (status.code_w(), status.signal_w()) {
        (Some(c), _) => line.str("exit ").emit(c),
        (None, Some(s)) => match signal::name_w(s) {
            Some(name) => line.str("killed by SIG").str(name),
            None => line.str("killed by signal ").emit(s),
        },
        (None, None) => line.str("fault"),
    };
    match status.signal_w() {
        Some(s) => line.str(" Some(").emit(s).str(")"),
        None => line.str(" None"),
    };
    line.str(" chld ").emit(load(&CHILDREN)).print().ok();
    Ok(())
}
