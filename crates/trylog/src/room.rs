//! Memory that is asked for, never taken for granted: a plain `push` that
//! finds none ends the program.

use alloc::vec::Vec;

/// What is always left free: the names, paths and lists that writing and
/// rotating a log make, in sbin/logd and in trystd, which cannot fail. The most
/// of it is a rotation's, with `keep` at its highest: two lists of 243
/// numbers, one of them doubling.
pub const SPARE: usize = 8192;

/// Room in `v` for `n` more, or false: only if SPARE is left beside it, in
/// one piece. trystd's heap never gives memory back to the kernel, so what
/// is found free here stays logd's, whatever the rest of the machine takes.
///
/// ponytail: the check holds the spare for a moment, in which the other
/// thread could find nothing; a heap that says what it has free would not.
pub fn grow<T>(v: &mut Vec<T>, n: usize) -> bool {
    if v.capacity() - v.len() >= n {
        return true;
    }
    // A Vec doubles, to four at least.
    let most = 2 * (v.len() + n).max(4) * size_of::<T>();
    Vec::<u8>::new().try_reserve_exact(most + SPARE).is_ok() && v.try_reserve(n).is_ok()
}
