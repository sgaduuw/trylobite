// The kernel's locks, for its Tryst: kernel/lock.s takes and gives them, and
// checks their order (LOCK_*, include/layout.s). kdata.tst gives each lock's
// address, and its setters check that their writer holds the owner.

extern fn ltake_a(lock: Word, rank: Word);
extern fn lgive_a(lock: Word, rank: Word);
extern fn lheld(lock: Word) -> Word;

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
