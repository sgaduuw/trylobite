// Words in the kernel's memory, by address, and the clock.

// The wall clock, the `time` CSR (detrytus isa.md 8.2): its low word, and
// its high word, `timeh`.
const CSR_TIME: Word = -8747;
const CSR_TIMEH: Word = -8744;

extern fn memset(at: Word, c: Word, n: Word) -> Word;
extern fn kstore_rel(at: Word, w: Word);
extern fn fetch_add(at: Word, by: Word) -> Word;

// The word at `at`, a word-aligned address in the kernel's own memory.
pub fn load(at: Word) -> Word {
    // SAFETY: the caller's address is of a word of the kernel's data, a
    // table or a record, which no Tryst value is in.
    unsafe { *(at as *const Word) }
}

// Store `w` in the word at `at`.
pub fn store(at: Word, w: Word) {
    // SAFETY: as load's.
    unsafe {
        *(at as *mut Word) = w;
    }
}

// Add `by` to the word at `at` as one step, so that adds from harts that hold
// no lock in common all count (amoadd); what it was.
pub fn add(at: Word, by: Word) -> Word {
    // SAFETY: kernel/rt.s's, of a word as load's.
    unsafe { fetch_add(at, by) }
}

// Store `w` at `at` once every store before it is seen: what a reader that
// takes no lock finds there, it finds made.
pub fn store_release(at: Word, w: Word) {
    // SAFETY: kernel/rt.s's, of a word as load's.
    unsafe { kstore_rel(at, w) }
}

// The tryte at `at`, in the kernel's data.
pub fn load_tryte(at: Word) -> Word {
    // SAFETY: as load's.
    unsafe { *(at as *const Tryte) as Word }
}

// Store `c` in the tryte at `at`.
pub fn store_tryte(at: Word, c: Word) {
    // SAFETY: as load's.
    unsafe {
        *(at as *mut Tryte) = c as Tryte;
    }
}

// Copy `n` trytes, 0 or more, to `to` from `at`, as they are.
pub fn copy(to: Word, at: Word, n: Word) {
    debug_assert(n >= 0);
    // SAFETY: as load's, of `n` trytes at each.
    unsafe { builtin::copy(to as *mut Tryte, at as *const Tryte, n) }
}

// Clear `n` trytes at `at`.
pub fn clear(at: Word, n: Word) {
    debug_assert(n >= 0);
    // SAFETY: kernel/rt.s's, of memory as load's.
    unsafe {
        memset(at, 0, n);
    }
}

// A time on the clock, which counts in 54 trits: `high` x 3^27 + `low`.
// The fields are in that order so that the derived comparison, the high
// words first and the low only when they are equal, orders times as the
// counts: a balanced low word takes each of the 3^27 values once.
#[derive(Copy, Clone, Eq, Ord)]
pub struct Time {
    pub high: Word,
    pub low: Word,
}

impl Time {
    // The clock's low word alone: one read, for a difference far shorter
    // than its wrap (Proc::enter's stretches).
    pub fn now_low() -> Word {
        // SAFETY: reading the clock changes nothing.
        unsafe { builtin::csrr(CSR_TIME) }
    }

    // The clock, its two words read so that they agree: the high word, the
    // low, the high again, until it did not change.
    pub fn now() -> Time {
        loop {
            // SAFETY: reading the clock changes nothing.
            let high = unsafe { builtin::csrr(CSR_TIMEH) };
            let low = unsafe { builtin::csrr(CSR_TIME) };
            if unsafe { builtin::csrr(CSR_TIMEH) } == high {
                return Time { high: high, low: low };
            }
        }
    }

    // `ticks` later, for 0 <= `ticks` < 3^27: a low word that wraps, and so
    // comes out below what it was, carries into the high.
    pub fn plus(self, ticks: Word) -> Time {
        debug_assert(ticks >= 0);
        let low = self.low + ticks;
        Time { high: if low < self.low { self.high + 1 } else { self.high }, low: low }
    }
}
