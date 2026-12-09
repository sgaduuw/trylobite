//! The kernel's calls, in whole words through crates/trysys, and the
//! leaves of servers/fsd/fsd.s. Words in memory (a time, a stat buffer's
//! words) go through detrytus' word builtins, in buffers servers/fsd/fsd.s
//! lays out word-aligned, which Rust cannot do itself.

use tryfs::layout::{NWIN, SYS_PUTS};
use trynum::{Tryte, Word};

unsafe extern "C" {
    /// SYS_CLOCK's seconds and microseconds, as two words at `out`.
    fn fs_clock(out: *mut u8);
    /// A block's sum over `n` words from `p`, word `skip` counted as 0,
    /// as a word at `out` (crates/tryfs/src/sum.rs).
    fn fs_sum(p: *const u8, n: i32, skip: i32, out: *mut u8);
    /// node::find in the leaf whose first word is at `node`, in window
    /// `k`, for the `n` words at `key`: the position and 1 if found
    /// exactly, at `out`. By window k's slots (servers/fsd/fs_find.s).
    /// Not 0 if window k has no slot array yet: nothing was found, `fs_slot_verify`
    /// makes it, and the call is made again.
    fn fs_find(node: *const u8, key: *const u8, n: i32, strict: i32, out: *mut u8, k: i32) -> i32;
    /// node::verify's walk of the items of the leaf at `node`, in window
    /// `k`, which makes its slot array too, for the residency number at
    /// `out + 6`: 1 if they are sound.
    fn fs_slot_verify(node: *const u8, k: i32, out: *mut u8) -> i32;
    /// An item of `size` words about to go in at `pos` in window k's leaf,
    /// to go from there, or the item at `pos` about to go from `old` to `new`.
    fn fs_slot_add(k: i32, pos: i32, size: i32);
    fn fs_slot_del(k: i32, pos: i32, size: i32);
    fn fs_slot_resize(k: i32, pos: i32, old: i32, new: i32);
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> i64;
    #[link_name = "detrytus.sw"]
    fn sw(p: *mut u8, w: i64);
    #[link_name = "detrytus.tex"]
    fn tex(w: i64, pos: i32, len: i32) -> i64;
    /// Word-aligned buffers (servers/fsd/fsd.s): a path coming in, PATH_MAX + 1
    /// trytes, and the words of what goes out or in.
    static fs_pathbuf: u8;
    static fs_words: u8;
    static fs_runas: u8;
    static fs_key: u8;
    static fs_found: u8;
}

/// A word the server holds as an i64 until its own move to trynum.
#[inline(always)]
fn w(v: i64) -> Word {
    // Nearly every i64 the server passes is a word: a call's result, a
    // word it loaded, a constant, or a position lseek keeps within one.
    // An address a client gave, with a small sum on it (path_in, spawnas,
    // zeros_out), may step past a word's end: the join wraps it to an
    // address the kernel refuses with E_FAULT, as any bad one.
    // SAFETY: as above. Not Word::new: its panic would end the server.
    unsafe { Word::from_i64_unchecked(v) }
}

/// System call `n`: its a0, whole.
pub fn call(n: i64, a1: i64, a2: i64, a3: i64, a4: i64, a5: i64) -> i64 {
    trysys::call(w(n), &[w(a1), w(a2), w(a3), w(a4), w(a5)]).to_i64()
}

/// What the last call left in a1 (k = 0) to a5 (k = 4), whole.
pub fn more(k: usize) -> i64 {
    trysys::more(k).to_i64()
}

pub fn exit(code: i64) -> ! {
    trysys::exit(w(code))
}

/// The time of day: seconds since 1970 and nanoseconds.
pub fn clock() -> (i64, i64) {
    let out = words();
    unsafe { fs_clock(out) };
    (word(out, 0), word(out, 1) * 1000)
}

/// The sum of the `n` words from `p`, word `skip` counted as 0.
pub fn sum(p: *const u8, n: usize, skip: usize) -> i64 {
    let out = words();
    unsafe { fs_sum(p, n as i32, skip as i32, out) };
    word(out, 0)
}

/// The items of the node at `node`, in window `k`, are as node::verify
/// wants them; and window `k`'s slot array is theirs.
pub fn slot_verify(node: *const u8, k: usize, id: i64) -> bool {
    let out = (&raw const fs_found).cast_mut();
    set_word(out, 2, id);
    unsafe { fs_slot_verify(node, k as i32, out) != 0 }
}

/// An item of `size` words is about to go in at `pos` in window `k`'s leaf.
pub fn slot_add(k: usize, pos: usize, size: usize) {
    unsafe { fs_slot_add(k as i32, pos as i32, size as i32) }
}

/// The item of `size` words at `pos` is about to go from window `k`'s leaf.
pub fn slot_del(k: usize, pos: usize, size: usize) {
    unsafe { fs_slot_del(k as i32, pos as i32, size as i32) }
}

/// The item at `pos` in window `k`'s leaf is about to go from `old` to
/// `new` words.
pub fn slot_resize(k: usize, pos: usize, old: usize, new: usize) {
    unsafe { fs_slot_resize(k as i32, pos as i32, old as i32, new as i32) }
}

/// node::find_from in the leaf whose first word is at `node`, in window
/// `w` (servers/fsd/fsd.s's fs_find), the walk starting at `from`: the position
/// of the first item whose key is `k` or more (more when `strict`), and
/// whether it is `k`.
pub fn find(node: *const u8, w: usize, id: i64, from: usize, k: &[Word], strict: bool) -> (usize, bool) {
    let key = (&raw const fs_key).cast_mut();
    let out = (&raw const fs_found).cast_mut();
    for (i, &w) in k.iter().enumerate() {
        set_word(key, i, w.to_i64());
    }
    set_word(out, 0, from as i64); // where fs_find starts
    set_word(out, 2, id); // the window's residency number
    let (n, strict) = (k.len() as i32, strict as i32);
    unsafe {
        let mut again = fs_find(node, key, n, strict, out, w as i32);
        if again != 0 {
            fs_slot_verify(node, w as i32, out); // a leaf nothing verified
            again = fs_find(node, key, n, strict, out, w as i32);
        }
        if again != 0 {
            // Still no array that is this leaf's: walk, never use what is
            // not an answer. NWIN is no window.
            fs_find(node, key, n, strict, out, NWIN as i32);
        }
    }
    (word(out, 0) as usize, word(out, 1) != 0)
}

/// Word `i` from the word-aligned address `p`.
#[inline(always)]
pub fn word(p: *const u8, i: usize) -> i64 {
    unsafe { lw(p.wrapping_add(3 * i)) }
}

#[inline(always)]
pub fn set_word(p: *mut u8, i: usize, w: i64) {
    unsafe { sw(p.wrapping_add(3 * i), w) }
}

/// A word's three trytes, low first. Each is 9 trits, so in range:
/// `Tryte::new`'s check is never taken.
pub fn trytes(w: i64) -> [Tryte; 3] {
    // tex takes its position as a constant: no closure over it.
    let [a, b, c] = unsafe { [tex(w, 0, 9), tex(w, 9, 9), tex(w, 18, 9)] };
    [Tryte::new(a as i32), Tryte::new(b as i32), Tryte::new(c as i32)]
}

/// Say in the kernel log that block `b` failed its sum: one SYS_PUTS of
/// "fsd: bad sum in block N", so that no other line comes between its
/// words. Not inlined: serve calls it once a call is over, off the
/// stack's deepest chain, and its line buffer stays in its own frame.
#[inline(never)]
pub fn bad_sum(b: i64) {
    const HEAD: &[u8] = b"fsd: bad sum in block ";
    let mut line = [0u8; HEAD.len() + 12]; // ten digits, a newline, the 0
    let mut at = line.len() - 2;
    line[at] = b'\n';
    let mut n = b as u32; // a block number: u32 division is the machine's
    loop {
        at -= 1;
        line[at] = b'0' + (n % 10) as u8;
        n /= 10;
        if n == 0 {
            break;
        }
    }
    at -= HEAD.len();
    line[at..at + HEAD.len()].copy_from_slice(HEAD);
    call(SYS_PUTS, addr(line[at..].as_ptr()), 0, 0, 0, 0);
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
pub fn addr(p: *const u8) -> i64 {
    p as usize as i64
}
