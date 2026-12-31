// The kernel's locks, for its Tryst: kernel/lock.s takes and gives them, and
// checks their order (LOCK_*, include/layout.s). kdata.tst gives each lock's
// address, and its setters check that their writer holds the owner. Last,
// the sequence counts that stand for H[h].

extern fn ltake_a(lock: Word, rank: Word);
extern fn lgive_a(lock: Word, rank: Word);
extern fn lheld(lock: Word) -> Word;
extern fn khold(at: Word);
extern fn kcount(at: Word);
extern fn khold_ticks(at: Word);

// Wait until this hart holds the lock at `lock`, of rank `rank`; out of order
// is a panic.
pub fn take(lock: Word, rank: Word) {
    // SAFETY: kernel/lock.s's: it writes the lock word and this hart's
    // lock_held and lock_owed, no Tryst value.
    unsafe { ltake_a(lock, rank) }
}

// Let the lock at `lock`, of rank `rank`, go; this hart must hold it.
pub fn give(lock: Word, rank: Word) {
    // SAFETY: as take's.
    unsafe { lgive_a(lock, rank) }
}

// Whether this hart holds the lock at `lock`.
pub fn held(lock: Word) -> bool {
    // SAFETY: it reads the lock word.
    let says = unsafe { lheld(lock) };
    says != 0
}

// Wait as many steps as the word at `at` says, 0 but in tests: a window
// another hart may act in (kdata::copy_hold and the other holds).
pub fn hold(at: Word) {
    // SAFETY: kernel/lock.s's: it reads the word only.
    unsafe { khold(at) }
}

// Wait as many ticks as the word at `at` says, 0 but in tests: a window by
// time rather than by steps (kernel/lock.s).
pub fn hold_ticks(at: Word) {
    // SAFETY: kernel/lock.s's: it reads the word and the clock only.
    unsafe { khold_ticks(at) }
}

// Add 1 to the word at `at`, a count for tests (kdata::gap_seen).
pub fn count(at: Word) {
    // SAFETY: kernel/lock.s's: it writes that word only.
    unsafe { kcount(at) }
}

// H[h], a hart's counters: no lock but a sequence count (kernel/lock.s,
// design section 5.5). k is the hart's entry in the hart tables.
extern fn kopen(k: Word);
extern fn kclose(k: Word);
extern fn seq_begin(k: Word) -> Word;
extern fn seq_same(k: Word, s: Word) -> Word;
extern fn floor_raise(at: Word, now: Word) -> Word;

// Open and close hart k's window, around writes to its words by a hart that
// starts it, while it is stopped (harts::start); a hart's own windows are
// kernel/trap.s's and kernel/sched.s's.
pub fn open(k: Word) {
    // SAFETY: kernel/lock.s's: it writes hart k's sequence count only.
    unsafe { kopen(k) }
}

pub fn close(k: Word) {
    // SAFETY: as open's.
    unsafe { kclose(k) }
}

// A read of hart k's words: begin gives the count to pass to same, which
// says whether no window overlapped the reads between; if one did, read
// again.
pub fn read_begin(k: Word) -> Word {
    // SAFETY: it reads hart k's sequence count.
    unsafe { seq_begin(k) }
}

pub fn read_same(k: Word, s: Word) -> bool {
    // SAFETY: as read_begin's.
    let says = unsafe { seq_same(k, s) };
    says != 0
}

// Raise the floor at `at` (hart_seen or hart_dozed) to later(it, now), as one
// step, ordered before the reads that follow; what it is now.
pub fn raise(at: Word, now: Word) -> Word {
    // SAFETY: it writes that one word, with lr and sc.
    unsafe { floor_raise(at, now) }
}
