// A lock for threads (thread.tst): a word that is free, taken, or taken
// with a thread asleep waiting for it, as crates/trystd's RawLock is. A
// thread that finds it taken sleeps in the kernel on the word itself
// (FUTEX_WAIT_WORD, docs/kernel.md, Threads), and the holder wakes one
// when it lets go, so a lock held long costs its waiters nothing. It
// guards no data of its own: what it guards are statics the program
// reaches only while it holds it. A Condvar, for a thread to sleep until
// what a lock guards has changed. And a Mutex, a lock with what it guards.

use layout::FUTEX_WAIT_WORD;
use layout::FUTEX_WAKE;
use layout::NPROC;
use layout::SYS_FUTEX;
use sys::tst_sys;

const FREE: Word = 0;
const TAKEN: Word = 1;
const WAITED: Word = 2;

// One in a static: `static LOCK: RawLock = RawLock::new();`.
pub struct RawLock {
    state: AtomicWord,
}

impl RawLock {
    pub const fn new() -> RawLock {
        RawLock { state: AtomicWord::new(FREE) }
    }

    // Take it, sleeping until it is free if another thread has it.
    pub fn lock(self) {
        if self.state.compare_exchange(FREE, TAKEN, Order::Acquire).is_ok() {
            return;
        }
        // Say a thread waits, and sleep until the holder wakes one; the
        // lock is ours once the swap finds it free.
        while self.state.swap(WAITED, Order::Acquire) != FREE {
            // SAFETY: the word is the lock's own, aligned and in this
            // process's memory. E_AGAIN, the word changed first, only
            // means another look.
            unsafe { tst_sys(SYS_FUTEX, self.word(), FUTEX_WAIT_WORD, WAITED, 0, 0) };
        }
    }

    // Take it if it is free: whether it was.
    pub fn try_lock(self) -> bool {
        self.state.compare_exchange(FREE, TAKEN, Order::Acquire).is_ok()
    }

    // Let it go, waking a thread that sleeps for it.
    pub fn unlock(self) {
        if self.state.swap(FREE, Order::Release) == WAITED {
            // SAFETY: as in lock.
            unsafe { tst_sys(SYS_FUTEX, self.word(), FUTEX_WAKE, 1, 0, 0) };
        }
    }

    // The address of the lock's word, where its threads sleep. A RawLock
    // is passed as its place, not a copy (it is not Copy), so this is the
    // static's own word.
    fn word(self) -> Word {
        // SAFETY: only the address is taken.
        unsafe { builtin::addr(self.state) as Word }
    }
}

// Where threads sleep until another says that what they wait for may be
// there, as crates/trystd's Condvar. One in a static, beside its lock.
pub struct Condvar {
    seq: AtomicWord, // counts the notifies
}

impl Condvar {
    pub const fn new() -> Condvar {
        Condvar { seq: AtomicWord::new(0) }
    }

    // Let `lock`, which the caller holds, go, sleep until a notify, and take
    // it again. It may come back without one: look again at what was waited
    // for.
    pub fn wait(self, lock: RawLock) {
        // Read with the lock held: a notify between letting it go and
        // sleeping changes seq, so that the kernel does not let this thread
        // sleep through it.
        let seq = self.seq.load(Order::Relaxed);
        lock.unlock();
        // SAFETY: the word is the Condvar's own, aligned and in this
        // process's memory.
        unsafe { tst_sys(SYS_FUTEX, self.word(), FUTEX_WAIT_WORD, seq, 0, 0) };
        lock.lock();
    }

    // Wake one thread that waits, after changing what it waits for.
    pub fn notify_one(self) { self.notify(1); }

    // Wake every one.
    pub fn notify_all(self) { self.notify(NPROC); }

    fn notify(self, most: Word) {
        self.seq.fetch_add(1, Order::Release);
        // SAFETY: as in wait.
        unsafe { tst_sys(SYS_FUTEX, self.word(), FUTEX_WAKE, most, 0, 0) };
    }

    // The address of its word, as RawLock's.
    fn word(self) -> Word {
        // SAFETY: only the address is taken.
        unsafe { builtin::addr(self.seq) as Word }
    }
}

// A lock and the value it guards, which only `with` and `wait` reach.
pub struct Mutex[T] { lock: RawLock, value: UnsafeCell[T] }

impl[T] Mutex[T] {
    pub fn new(sink value: T) -> Mutex[T] {
        Mutex { lock: RawLock::new(), value: UnsafeCell::new(value) }
    }

    // What `f` gives of the value, which is its alone meanwhile. An `f` that
    // comes back here waits for itself for ever.
    pub fn with[R, F: FnOnce(inout T) -> R](self, sink f: F) -> R {
        self.lock.lock();
        // SAFETY: the lock is held.
        let got: R = unsafe { f(inout *self.value.get()) };
        self.lock.unlock();
        got
    }

    // The same for an `f` that gives None until the value is as it needs it:
    // it is asked again after each notify of `changed`.
    pub fn wait[R, F: FnMut(inout T) -> Option[R]](self, changed: Condvar, inout f: F) -> R {
        self.lock.lock();
        loop {
            // SAFETY: the lock is held, as it is again after a wait.
            if let Some(got) = unsafe { f(inout *self.value.get()) } {
                self.lock.unlock();
                return got;
            }
            changed.wait(self.lock);
        }
    }
}
