//! While one module is on `Word` and a module that calls it is not, the
//! caller converts here (#220's plan, pattern 11). The last stage of the
//! migration deletes this file, and the build then shows nothing uses it.

use trynum::Word;

/// The word of an `i64` the caller holds, which is a word's value by
/// construction (it came from one); one outside a word aborts.
#[inline(always)]
pub(crate) fn w(v: i64) -> Word {
    match Word::from_i64(v) {
        Some(w) => w,
        None => panic!("tryfs: an i64 outside a word"),
    }
}

/// The `i64` of a word.
#[inline(always)]
pub(crate) fn i(w: Word) -> i64 {
    w.to_i64()
}
