//! The kernel's calls, in whole words through crates/trysys, and the
//! leaves of servers/fsd/fsd.s. Words in memory (a time, a stat buffer's
//! words) go through detrytus' word builtins, in buffers servers/fsd/fsd.s
//! lays out word-aligned, which Rust cannot do itself.

use tryfs::consts::{index, word as to_word};
use tryfs::layout::index::NWIN;
use tryfs::layout::word::SYS_PUTS;
use trynum::{Tryte, Word};

pub use trysys::{call, exit, more};

// The leaves take one register an argument and give one back, so their
// counts, positions and windows are `usize`, which is that register on
// detrytus' 32-bit target: rustc declares them as before, `i32` in the
// IR, and the translation is the same (#222's survey). A word crosses
// only through memory (fs_words, fs_key, fs_found).
unsafe extern "C" {
    /// SYS_CLOCK's seconds and microseconds, as two words at `out`.
    fn fs_clock(out: *mut u8);
    /// A block's sum over `n` words from `p`, word `skip` counted as 0,
    /// as a word at `out` (crates/tryfs/src/sum.rs).
    fn fs_sum(p: *const u8, n: usize, skip: usize, out: *mut u8);
    /// node::find in the leaf whose first word is at `node`, in window
    /// `k`, for the `n` words at `key`: the position and 1 if found
    /// exactly, at `out`. By window k's slots (servers/fsd/fs_find.s).
    /// Not 0 if window k has no slot array yet: nothing was found, `fs_slot_verify`
    /// makes it, and the call is made again.
    fn fs_find(node: *const u8, key: *const u8, n: usize, strict: usize, out: *mut u8, k: usize) -> usize;
    /// node::verify's walk of the items of the leaf at `node`, in window
    /// `k`, which makes its slot array too, for the residency number at
    /// `out + 6`: 1 if they are sound.
    fn fs_slot_verify(node: *const u8, k: usize, out: *mut u8) -> usize;
    /// An item of `size` words about to go in at `pos` in window k's leaf,
    /// to go from there, or the item at `pos` about to go from `old` to `new`.
    fn fs_slot_add(k: usize, pos: usize, size: usize);
    fn fs_slot_del(k: usize, pos: usize, size: usize);
    fn fs_slot_resize(k: usize, pos: usize, old: usize, new: usize);
    // ABI: detrytus docs/rust.md declares lw, sw and tex over `i64`.
    // `Word` is `repr(transparent)` over its `i64`, so the IR is the same,
    // as trysys's lw and sw are; a word loaded is in a word's range.
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> Word;
    #[link_name = "detrytus.sw"]
    fn sw(p: *mut u8, w: Word);
    #[link_name = "detrytus.tex"]
    fn tex(w: Word, pos: i32, len: i32) -> Word;
    /// Word-aligned buffers (servers/fsd/fsd.s): a path coming in, PATH_MAX + 1
    /// trytes, and the words of what goes out or in.
    static fs_pathbuf: u8;
    static fs_words: u8;
    static fs_runas: u8;
    static fs_key: u8;
    static fs_found: u8;
}

/// The time of day: seconds since 1970 and nanoseconds.
pub fn clock() -> (Word, Word) {
    let out = words();
    // SAFETY: out is fs_words, word-aligned and many words long, and
    // fs_clock stores two words there and touches nothing else.
    unsafe { fs_clock(out) };
    (word(out, 0), word(out, 1) * Word::new(1000))
}

/// The sum of the `n` words from `p`, word `skip` counted as 0.
pub fn sum(p: *const u8, n: usize, skip: usize) -> Word {
    let out = words();
    // SAFETY: p is a made window's first word and n at most BLOCK_WORDS
    // (Store::sum_words' callers), so fs_sum reads inside that window; it
    // stores one word at out, fs_words.
    unsafe { fs_sum(p, n, skip, out) };
    word(out, 0)
}

/// The items of the node at `node`, in window `k`, are as node::verify
/// wants them; and window `k`'s slot array is theirs.
pub fn slot_verify(node: *const u8, k: usize, id: Word) -> bool {
    let out = (&raw const fs_found).cast_mut();
    set_word(out, 2, id);
    // SAFETY: node is window k's first word, k < NWIN (a slot of the
    // store), and out is fs_found, three words; fs_slot_verify reads the
    // leaf in the window and writes only window k's slot record.
    unsafe { fs_slot_verify(node, k, out) != 0 }
}

/// An item of `size` words is about to go in at `pos` in window `k`'s leaf.
pub fn slot_add(k: usize, pos: usize, size: usize) {
    // SAFETY: k is a slot of the store, so below NWIN, and fs_slot_add
    // changes only window k's slot record, which it bounds itself
    // (FS_SLOT_CAP; an array that no longer fits is dropped).
    unsafe { fs_slot_add(k, pos, size) }
}

/// The item of `size` words at `pos` is about to go from window `k`'s leaf.
pub fn slot_del(k: usize, pos: usize, size: usize) {
    // SAFETY: as slot_add's: window k's record only, k below NWIN.
    unsafe { fs_slot_del(k, pos, size) }
}

/// The item at `pos` in window `k`'s leaf is about to go from `old` to
/// `new` words.
pub fn slot_resize(k: usize, pos: usize, old: usize, new: usize) {
    // SAFETY: as slot_add's: window k's record only, k below NWIN.
    unsafe { fs_slot_resize(k, pos, old, new) }
}

/// node::find_from in the leaf whose first word is at `node`, in window
/// `w` (servers/fsd/fsd.s's fs_find), the walk starting at `from`: the position
/// of the first item whose key is `k` or more (more when `strict`), and
/// whether it is `k`.
pub fn find(node: *const u8, w: usize, id: Word, from: usize, k: &[Word], strict: bool) -> (usize, bool) {
    let key = (&raw const fs_key).cast_mut();
    let out = (&raw const fs_found).cast_mut();
    for (i, &w) in k.iter().enumerate() {
        set_word(key, i, w);
    }
    set_word(out, 0, to_word(from)); // where fs_find starts
    set_word(out, 2, id); // the window's residency number
    let (n, strict) = (k.len(), usize::from(strict));
    // node is window w's first word, w a slot of the store (below NWIN),
    // key fs_key with k.len() words (KEY_MAX at most), out fs_found.
    // SAFETY: fs_find and fs_slot_verify read only that leaf and key and
    // write only out and window w's slot record, or for NWIN (no window)
    // walk the leaf and write only out.
    unsafe {
        let mut again = fs_find(node, key, n, strict, out, w);
        if again != 0 {
            fs_slot_verify(node, w, out); // a leaf nothing verified
            again = fs_find(node, key, n, strict, out, w);
        }
        if again != 0 {
            // Still no array that is this leaf's: walk, never use what is
            // not an answer. NWIN is no window.
            fs_find(node, key, n, strict, out, NWIN);
        }
    }
    // A position in the leaf and a 0 or 1, which fs_find stored.
    (index(word(out, 0)), word(out, 1) != Word::ZERO)
}

/// Word `i` from the word-aligned address `p`.
#[inline(always)]
pub fn word(p: *const u8, i: usize) -> Word {
    // SAFETY: each caller's p is a made window's first word, or a buffer's
    // of servers/fsd/fsd.s, and i below BLOCK_WORDS or the buffer's
    // length: p + 3i is a mapped, word-aligned word.
    unsafe { lw(p.wrapping_add(3 * i)) }
}

/// Make word `i` at the word-aligned address `p` `w`.
#[inline(always)]
pub fn set_word(p: *mut u8, i: usize, w: Word) {
    // SAFETY: as word_at's, and the window or buffer is writable.
    unsafe { sw(p.wrapping_add(3 * i), w) }
}

/// A word's three trytes, low first.
pub fn trytes(w: Word) -> [Tryte; 3] {
    // SAFETY: tex is a builtin on registers, one instruction, which reads
    // no memory; its positions are constants inside the word.
    let [a, b, c] = unsafe { [tex(w, 0, 9), tex(w, 9, 9), tex(w, 18, 9)] };
    [tryte(a), tryte(b), tryte(c)]
}

/// Nine of a word's trits as a tryte: a value tex made, in ±9,841.
#[inline(always)]
fn tryte(nine: Word) -> Tryte {
    // Unchecked twice: a checked conversion stays in the code, since tex
    // is a builtin the compiler cannot see into, and doubled this
    // function's steps (a trace of #201's lookups).
    // SAFETY: nine trits are within ±9,841, so the word fits an i32 and
    // is a tryte, which both unchecked calls require.
    unsafe { Tryte::from_i32_unchecked(nine.to_i32().unwrap_unchecked()) }
}

/// Say in the kernel log that block `b` failed its sum: one SYS_PUTS of
/// "fsd: bad sum in block N", so that no other line comes between its
/// words. Not inlined: serve calls it once a call is over, off the
/// stack's deepest chain, and its line buffer stays in its own frame.
#[inline(never)]
pub fn bad_sum(b: Word) {
    const HEAD: &[u8] = b"fsd: bad sum in block ";
    let ten = Word::new(10);
    let mut line = [0u8; HEAD.len() + 15]; // 13 digits, a newline, the 0
    let mut at = line.len() - 2;
    line[at] = b'\n';
    let mut n = b; // a block number: not negative, so its digits alone
    loop {
        at -= 1;
        line[at] = b'0' + (n % ten).to_u8().unwrap_or(0);
        n = n / ten;
        if n == Word::ZERO {
            break;
        }
    }
    at -= HEAD.len();
    line[at..at + HEAD.len()].copy_from_slice(HEAD);
    call(SYS_PUTS, &[addr(line[at..].as_ptr())]);
}

/// The incoming path's buffer: its first tryte.
pub fn pathbuf() -> *mut u8 {
    (&raw const fs_pathbuf).cast_mut().wrapping_sub(1)
}

/// The words buffer: its first word's address (a word's centre).
pub fn words() -> *mut u8 {
    (&raw const fs_words).cast_mut()
}

/// An FS_SPAWNAS record (SA_ARGS to SA_RUNAS + RA_RGID), a buffer of its
/// own, whose RA_ record at SA_RUNAS is the one spawnas reads: its first
/// word's address.
pub fn runas() -> *mut u8 {
    (&raw const fs_runas).cast_mut()
}

/// An address as a call's argument.
#[inline(always)]
pub fn addr(p: *const u8) -> Word {
    to_word(p as usize)
}
