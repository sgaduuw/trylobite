//! Threads, as std's: `thread::spawn` runs a closure beside the rest of
//! the program, in the same memory, and its `JoinHandle` gives back
//! what the closure returned. Each is a thread of the kernel's
//! (docs/kernel.md, Threads), so threads run on different harts at once
//! when the machine has more than one; `sync` has the locks to share
//! data between them.
//!
//! Where trylobite differs from std: a panic in any thread ends the
//! whole program (detrytus aborts on panic), so `join` never reports
//! one; `process::exit` or returning from main ends every thread, as
//! on Unix; and a thread's stack is a block of the heap, `Builder`'s
//! `stack_size` or DEFAULT_STACK trytes, not one that grows.
//!
//! A `JoinHandle` dropped without `join` lets its thread run on alone:
//! the thread's slot and stack go back once it has ended, the next time
//! the program spawns a thread or joins one.

use alloc::boxed::Box;
use alloc::sync::Arc;
use alloc::vec::Vec;
use core::cell::UnsafeCell;
use core::sync::atomic::{AtomicBool, Ordering};

use trynum::{DWord, Word};

use crate::io;
use crate::sync::Mutex;
use crate::sys;

/// A thread's stack, in trytes, unless `Builder::stack_size` says.
pub const DEFAULT_STACK: usize = 16_384;

/// Trytes a stack needs at least: the thread's own words, and room for
/// a few calls.
const MIN_STACK: usize = 729;

/// Trytes at the bottom of each stack block for the thread's own words
/// (lib/rust-start.s, sys: what a call leaves in a1 to a3), three words
/// and room to align them.
const OWN: usize = 12;

/// What a thread leaves for its join: the closure's value.
struct Packet<T> {
    value: UnsafeCell<Option<T>>,
    done: AtomicBool,
}

// SAFETY: the thread writes `value` before it ends, and the joiner reads
// it only after join has seen it end: never both at once. T: Send lets
// the value cross from one thread to the other.
unsafe impl<T: Send> Sync for Packet<T> {}

/// Threads whose handles were dropped: each one's number and stack,
/// until it has ended.
static LOOSE: Mutex<Vec<(i32, Vec<u8>)>> = Mutex::new(Vec::new());

/// A thread to wait for: `join` gives what its closure returned.
pub struct JoinHandle<T> {
    tid: i32,
    packet: Arc<Packet<T>>,
    stack: Option<Vec<u8>>,
}

impl<T> JoinHandle<T> {
    /// Wait for the thread to end, and take what its closure returned.
    pub fn join(mut self) -> io::Result<T> {
        let r = sys::call(sys::SYS_JOIN, &[self.tid, sys::JOIN_WAIT]);
        sys::check(r)?;
        self.stack = None; // it has gone: its stack is free
        reap();
        // SAFETY: SYS_JOIN has seen the thread end, after its one write to
        // the cell, and its clone of the Arc went with its closure.
        unsafe { (*self.packet.value.get()).take() }.ok_or(io::Error::from_raw(sys::E_NOCHILD))
    }

    /// Whether the thread has ended (its closure has returned).
    pub fn is_finished(&self) -> bool {
        self.packet.done.load(Ordering::Acquire)
    }

    /// The thread's number, as the kernel's calls (and ps) know it.
    pub fn id(&self) -> i32 {
        self.tid
    }

    pub fn id_w(&self) -> Word {
        sys::from_i32(self.tid)
    }
}

impl<T> Drop for JoinHandle<T> {
    fn drop(&mut self) {
        if let Some(stack) = self.stack.take() {
            // Not joined: it runs on alone, and reap frees it later.
            let mut loose = LOOSE.lock().unwrap_or_else(|_| poisoned());
            loose.push((self.tid, stack));
        }
    }
}

/// A lock never poisons here (`sync`: a panic ends the program), so this
/// cannot run today; if that changes, it says so and ends the program.
fn poisoned() -> ! {
    let _ = io::Write::write_all(&mut io::stderr(), b"thread: a lock was poisoned\n");
    crate::abort()
}

/// Give back the slots and stacks of loose threads that have ended.
fn reap() {
    let mut loose = LOOSE.lock().unwrap_or_else(|_| poisoned());
    loose.retain(|&(tid, _)| sys::call(sys::SYS_JOIN, &[tid, sys::JOIN_POLL]) == sys::E_BUSY);
}

/// A thread's settings before it starts, as std's `Builder`.
pub struct Builder {
    stack: usize,
}

impl Builder {
    pub fn new() -> Builder {
        Builder {
            stack: DEFAULT_STACK,
        }
    }

    /// Its stack, in trytes, at least 729. There is no guard page below
    /// it, so a thread that runs past it writes over the heap: one that
    /// prints with `eprint!`, `eprintln!` or `io::Line` needs some 520
    /// trytes for the line's buffer, plus core::fmt's frames for the
    /// macros (not measured against 729).
    pub fn stack_size(mut self, trytes: usize) -> Builder {
        self.stack = trytes.max(MIN_STACK);
        self
    }

    /// Start the thread: its handle, or the kernel's error (no free
    /// slot in the process table, or no memory for its stack).
    pub fn spawn<F, T>(self, f: F) -> io::Result<JoinHandle<T>>
    where
        F: FnOnce() -> T + Send + 'static,
        T: Send + 'static,
    {
        reap();
        crate::sync::threaded(); // from here on, the library locks
        let packet = Arc::new(Packet {
            value: UnsafeCell::new(None),
            done: AtomicBool::new(false),
        });
        let theirs = packet.clone();
        let main = move || {
            let value = f();
            // SAFETY: only this thread writes the cell, once, and the
            // joiner reads it only after this thread has ended.
            unsafe { *theirs.value.get() = Some(value) };
            theirs.done.store(true, Ordering::Release);
        };
        let entry = entry_of(&main);
        let mut stack: Vec<u8> = Vec::new();
        if stack.try_reserve_exact(self.stack).is_err() {
            return Err(io::Error::from_raw(sys::E_NOMEM));
        }
        // Only the thread's own words need a value to start with: the
        // rest of a large stack would cost a store per tryte for nothing.
        stack.resize(OWN, 0);
        // set_len asks for the trytes past OWN to be initialised, and they
        // are not: this relies on Rust never reading them. The thread
        // writes its stack before reading it; dropping a Vec<u8> reads none.
        // SAFETY: the capacity is self.stack, reserved above; see the note.
        unsafe { stack.set_len(self.stack) };
        let base = stack.as_mut_ptr() as usize;
        // Words are at multiples of 3, each from the tryte below.
        let own = (base + 1).div_ceil(3) * 3;
        let top = (base + self.stack - 1) / 3 * 3;
        let arg = Box::into_raw(Box::new(main));
        let tid = sys::call(
            sys::SYS_THREAD,
            &[entry as usize as i32, top as i32, arg as i32, own as i32],
        );
        if tid < 0 {
            // SAFETY: `arg` is the Box given up just above, and no thread
            // started to take it.
            drop(unsafe { Box::from_raw(arg) });
            return Err(io::Error::from_raw(tid));
        }
        Ok(JoinHandle {
            tid,
            packet,
            stack: Some(stack),
        })
    }
}

impl Default for Builder {
    fn default() -> Builder {
        Builder::new()
    }
}

/// Where a thread whose closure is an M starts (SYS_THREAD's entry): a0
/// is the closure, boxed; it runs it and ends alone. One per closure
/// type, so no trait object is needed (ruling 8).
extern "C" fn start<M: FnOnce()>(arg: usize) -> ! {
    // SAFETY: `spawn` passes this entry only with a Box<M> it gave up,
    // and the kernel hands it to this thread alone.
    let main = unsafe { Box::from_raw(arg as *mut M) };
    main();
    loop {
        sys::call(sys::SYS_TEXIT, &[0]);
    }
}

/// `start` for `main`'s type, which `spawn` cannot name.
fn entry_of<M: FnOnce()>(_: &M) -> extern "C" fn(usize) -> ! {
    start::<M>
}

/// Run `f` in a new thread, as std's `thread::spawn`: its handle. Ends
/// the program (as a panic) if no thread can start.
pub fn spawn<F, T>(f: F) -> JoinHandle<T>
where
    F: FnOnce() -> T + Send + 'static,
    T: Send + 'static,
{
    match Builder::new().spawn(f) {
        Ok(h) => h,
        Err(e) => {
            crate::eprintln!("thread::spawn: {e}");
            crate::abort()
        }
    }
}

/// Run `f` on a stack of `trytes` from the heap, in this thread, and
/// give back what it gives: for work that recurses deeper than a
/// thread's own stack allows (the first thread has half a page) without
/// the process slot a new thread takes. If there is no memory for the
/// stack, `f` runs on this one.
pub fn with_stack<F: FnOnce() -> R, R>(trytes: usize, f: F) -> R {
    unsafe extern "C" {
        fn on_stack(top: usize, f: extern "C" fn(usize), data: usize);
    }
    extern "C" fn trampoline<F: FnOnce() -> R, R>(data: usize) {
        // SAFETY: `data` is `call` below, which outlives on_stack's call
        // and which nothing else touches meanwhile.
        let (f, out) = unsafe { &mut *(data as *mut (Option<F>, Option<R>)) };
        if let Some(f) = f.take() {
            *out = Some(f());
        }
    }
    let mut stack: Vec<u8> = Vec::new();
    if stack.try_reserve_exact(trytes).is_err() {
        return f();
    }
    let base = stack.as_mut_ptr() as usize;
    let top = (base + trytes - 1) / 3 * 3;
    let mut call: (Option<F>, Option<R>) = (Some(f), None);
    // SAFETY: `top` is a word inside the block reserved above, which
    // lives until after the call; on_stack moves sp there, calls
    // trampoline(data), and puts sp and ra back.
    unsafe { on_stack(top, trampoline::<F, R>, &mut call as *mut _ as usize) };
    drop(stack);
    match call.1 {
        Some(r) => r,
        None => unreachable!(),
    }
}

/// Let another thread or process run.
pub fn yield_now() {
    sys::call(sys::SYS_YIELD, &[]);
}

/// The calling thread's number (SYS_GETTID): the process's number in
/// its first thread.
pub fn current_id() -> i32 {
    sys::call(sys::SYS_GETTID, &[])
}

pub fn current_id_w() -> Word {
    sys::from_i32(current_id())
}

/// The hart running the calling thread just now (SYS_HART), which may
/// change at any time slice: for showing that threads run in parallel.
pub fn hart() -> i32 {
    sys::call(sys::SYS_HART, &[])
}

pub fn hart_w() -> Word {
    sys::from_i32(hart())
}

unsafe extern "C" {
    #[link_name = "sleep_ticks"]
    fn raw_sleep_ticks(ticks: u32);
}

/// Wait at least `d` of real time, by the monotonic clock (`Instant`),
/// this thread alone, as std's `sleep`. The kernel sleeps in ticks of
/// the time CSR, about a million a second while the machine idles with
/// a live console and as fast as it runs otherwise, so this sleeps a
/// tick a microsecond, and again for what is left if that was early.
/// Without a live console idle ticks take no time at all, so the
/// thread spins until the time has passed; with detrytus --clock the
/// monotonic clock is the ticks, and one sleep does.
pub fn sleep(d: crate::time::Duration) {
    let until = crate::time::Instant::now() + d;
    loop {
        let now = crate::time::Instant::now();
        if now >= until {
            return;
        }
        // A tick a microsecond, at most 2^31 - 1 of them (some 35
        // minutes) at a time, in u32s.
        let left = until - now;
        let ticks = if left.as_secs() >= 2147 {
            i32::MAX as u32
        } else {
            left.as_secs() as u32 * 1_000_000 + left.subsec_nanos() / 1000
        };
        sleep_ticks(ticks.max(1));
    }
}

/// Wait at least `ticks` ticks of the time CSR (SYS_SLEEP), this thread
/// alone: steps of the machine, about a million a second while it idles
/// with a live console (detrytus platform.md, Time), and as fast as it
/// runs otherwise. `sleep` waits real time.
pub fn sleep_ticks(ticks: u32) {
    // At most 2^31 - 1, which start.s takes as it is.
    // SAFETY: the start code reads the time and its argument, in
    // registers only, and sleeps (SYS_SLEEP): no memory is touched.
    unsafe { raw_sleep_ticks(ticks.min(i32::MAX as u32)) }
}

/// `sleep_ticks` in words, whole: past 2^31 - 1 ticks too, which
/// `sleep_ticks` cuts to that. One below 1 does not sleep.
pub fn sleep_ticks_w(ticks: Word) {
    sys::sleep_until_w(sys::ticks_w() + DWord::from(ticks));
}
