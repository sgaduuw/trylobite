// The Rust server's sys.rs's counterpart: the kernel's calls and the
// leaves of servers/fsd/fsd.s, which the Tryst file server reaches as
// `extern fn`s, and the word-aligned buffers fsd.s lays out, as `extern
// static`s. The leaves' names are fsd.s's own; fs_syscall is
// servers/fsd/fs_tryst.s's, and fs_tmove and fs_tfill servers/fsd/fs_tcopy.s's,
// the host's part for Tryst alone.
//
// A Rust server passes a call's words through six words at tp
// (lib/rust-sys.s, crates/trysys), since its 32-bit target would cut a
// word in a register.
// A Tryst word is a register, so fs_syscall takes the call in a0 to a5 as
// the kernel does, and leaves a0 to a5 in fs_sysw, where `more` reads them.
//
// An address here is a Word, as the Rust's `*const u8`: a buffer's or a
// window's, turned into a pointer only where it is read or written.

use tryfs::layout::KEY_MAX;
use tryfs::layout::NWIN;
use tryfs::layout::PATH_MAX;
use tryfs::layout::SPAWNAS;
use tryfs::layout::SYS_EXIT;
use tryfs::layout::SYS_PUTS;

// System call n with a to e in a1 to a5, made again after a caught
// signal's E_INTR: its a0, and a0 to a5 in fs_sysw.
extern fn fs_syscall(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;
// SYS_CLOCK's seconds and microseconds, as two words at `out`.
extern fn fs_clock(out: *mut Word);
// A block's sum over `n` words from `p`, word `skip` counted as 0, as a
// word at `out` (servers/fsd/fs_sum.s).
extern fn fs_sum(p: *const Word, n: Word, skip: Word, out: *mut Word);
// node::find in the leaf whose first word is at `node`, in window `k`,
// for the `n` words at `key`: the position and 1 if found exactly, at
// `out`. Not 0 if window k has no slot array yet: nothing was found,
// fs_slot_verify makes it, and the call is made again
// (servers/fsd/fs_find.s).
extern fn fs_find(node: *const Word, key: *const Word, n: Word, strict: Word, out: *mut Word, k: Word) -> Word;
// node::verify's walk of the items of the leaf at `node`, in window `k`,
// which makes its slot array too, for the residency number at `out + 6`:
// 1 if they are sound.
extern fn fs_slot_verify(node: *const Word, k: Word, out: *mut Word) -> Word;
// An item of `size` words about to go in at `pos` in window k's leaf, to
// go from there, or the item at `pos` about to go from `old` to `new`.
extern fn fs_slot_add(k: Word, pos: Word, size: Word);
extern fn fs_slot_del(k: Word, pos: Word, size: Word);
extern fn fs_slot_resize(k: Word, pos: Word, old: Word, new: Word);
// The `n` trytes from `src` to `dst`, as through a temporary, whatever
// the overlap (tmove), and `n` trytes `c` from `dst` (tfill).
extern fn fs_tmove(dst: *mut Tryte, src: *const Tryte, n: Word);
extern fn fs_tfill(dst: *mut Tryte, c: Word, n: Word);

// Words a path coming in takes: PATH_MAX + 1 trytes.
const PATH_WORDS: Word = (PATH_MAX + 3) / 3;

// Word-aligned buffers (servers/fsd/fsd.s): a system call's a0 to a5, a
// path coming in, the words of what goes out or in, an FS_SPAWNAS record,
// a key fs_find looks for, and what it found.
extern static fs_sysw: [Word; 6];
extern static fs_pathbuf: [Word; PATH_WORDS];
extern static fs_words: [Word; PATH_WORDS];
extern static fs_runas: [Word; SPAWNAS / 3];
extern static fs_key: [Word; KEY_MAX];
extern static fs_found: [Word; 3];

// System call `n` with up to five arguments, the rest 0: its a0.
pub fn call(n: Word, args: [Word]) -> Word {
    // SAFETY: fs_syscall makes the call and writes only fs_sysw; the
    // kernel refuses a bad argument itself.
    unsafe { fs_syscall(n, arg(args, 0), arg(args, 1), arg(args, 2), arg(args, 3), arg(args, 4)) }
}

// System call `n` with no arguments: its a0.
pub fn call0(n: Word) -> Word {
    // SAFETY: as in `call`.
    unsafe { fs_syscall(n, 0, 0, 0, 0, 0) }
}

// Argument `k` of a call, 0 past those given.
fn arg(args: [Word], k: Word) -> Word {
    if k < args.len() { args[k] } else { 0 }
}

// What the last call left in a1 (`k` = 0) to a5 (`k` = 4).
pub fn more(k: Word) -> Word {
    // SAFETY: fs_sysw is six words fsd.s lays out, which only fs_syscall
    // writes; k past 4 reads a5, and below 0 a1.
    unsafe { fs_sysw[k.max(0).min(4) + 1] }
}

// End with `code`.
pub fn exit(code: Word) {
    call(SYS_EXIT, [code][..]);
    // SYS_EXIT does not come back.
    loop {}
}

// The time of day: seconds since 1970 and nanoseconds.
pub fn clock() -> (Word, Word) {
    let out = words();
    // SAFETY: out is fs_words, word-aligned and many words long, and
    // fs_clock stores two words there and touches nothing else.
    unsafe { fs_clock(out as *mut Word) };
    (word(out, 0), word(out, 1) * 1000)
}

// The sum of the `n` words from `p`, word `skip` counted as 0.
pub fn sum(p: Word, n: Word, skip: Word) -> Word {
    let out = words();
    // SAFETY: p is a made window's first word and n at most BLOCK_WORDS
    // (Store::sum_words' callers), so fs_sum reads inside that window; it
    // stores one word at out, fs_words.
    unsafe { fs_sum(p as *const Word, n, skip, out as *mut Word) };
    word(out, 0)
}

// The items of the node at `node`, in window `k`, are as node::verify
// wants them; and window `k`'s slot array is theirs.
pub fn slot_verify(node: Word, k: Word, id: Word) -> bool {
    // SAFETY: node is window k's first word, k < NWIN (a slot of the
    // store), and fs_found is three words; fs_slot_verify reads the leaf in
    // the window and writes only window k's slot record.
    unsafe {
        fs_found[2] = id;
        fs_slot_verify(node as *const Word, k, builtin::addr_mut(fs_found[0])) != 0
    }
}

// An item of `size` words is about to go in at `pos` in window `k`'s leaf.
pub fn slot_add(k: Word, pos: Word, size: Word) {
    // SAFETY: k is a slot of the store, so below NWIN, and fs_slot_add
    // changes only window k's slot record, which it bounds itself
    // (FS_SLOT_CAP; an array that no longer fits is dropped).
    unsafe { fs_slot_add(k, pos, size) }
}

// The item of `size` words at `pos` is about to go from window `k`'s leaf.
pub fn slot_del(k: Word, pos: Word, size: Word) {
    // SAFETY: as slot_add's: window k's record only, k below NWIN.
    unsafe { fs_slot_del(k, pos, size) }
}

// The item at `pos` in window `k`'s leaf is about to go from `old` to
// `new` words.
pub fn slot_resize(k: Word, pos: Word, old: Word, new: Word) {
    // SAFETY: as slot_add's: window k's record only, k below NWIN.
    unsafe { fs_slot_resize(k, pos, old, new) }
}

// node::find_from in the leaf whose first word is at `node`, in window
// `w` (fs_find), the walk starting at `start`: the position of the first
// item whose key is `k` or more (more when `strict`), and whether it is
// `k`.
pub fn find(node: Word, w: Word, id: Word, start: Word, k: [Word], strict: bool) -> (Word, bool) {
    let s = if strict { 1 } else { 0 };
    // node is window w's first word, w a slot of the store (below NWIN),
    // the key k.len() words (KEY_MAX at most, which fs_key's indexing
    // checks), fs_found three words.
    // SAFETY: fs_find and fs_slot_verify read only that leaf and fs_key,
    // and write only fs_found and window w's slot record, or for NWIN (no
    // window) walk the leaf and write only fs_found.
    unsafe {
        for i in 0..k.len() {
            fs_key[i] = k[i];
        }
        fs_found[0] = start; // where fs_find starts
        fs_found[2] = id; // the window's residency number
        let key = builtin::addr(fs_key[0]);
        let out = builtin::addr_mut(fs_found[0]);
        let p = node as *const Word;
        let mut again = fs_find(p, key, k.len(), s, out, w);
        if again != 0 {
            fs_slot_verify(p, w, out); // a leaf nothing verified
            again = fs_find(p, key, k.len(), s, out, w);
        }
        if again != 0 {
            // Still no array that is this leaf's: walk, never use what is
            // not an answer. NWIN is no window.
            fs_find(p, key, k.len(), s, out, NWIN);
        }
        // A position in the leaf and a 0 or 1, which fs_find stored.
        (fs_found[0], fs_found[1] != 0)
    }
}

// Word `i` from the word-aligned address `p`.
pub fn word(p: Word, i: Word) -> Word {
    // SAFETY: each caller's p is a made window's first word, or a buffer's
    // of servers/fsd/fsd.s, and i below BLOCK_WORDS or the buffer's
    // length: p + 3i is a mapped, word-aligned word.
    unsafe { *((p + 3 * i) as *const Word) }
}

// Make word `i` at the word-aligned address `p` `w`.
pub fn set_word(p: Word, i: Word, w: Word) {
    // SAFETY: as word's, and the window or buffer is writable.
    unsafe { *((p + 3 * i) as *mut Word) = w; }
}

// Copy `n` trytes from address `src` to address `dst`, which may overlap.
pub fn copy(dst: Word, src: Word, n: Word) {
    // SAFETY: each caller's dst and src are within made windows, the n
    // trytes too (Windows' moves and copies, which tryfs bounds); tmove
    // reads only the source's trytes.
    unsafe { fs_tmove(dst as *mut Tryte, src as *const Tryte, n) }
}

// Make the `n` trytes from address `dst` zeros.
pub fn clear(dst: Word, n: Word) {
    // SAFETY: each caller's dst is a made window's first tryte and n a
    // block's trytes (Windows::zeros and scratch).
    unsafe { fs_tfill(dst as *mut Tryte, 0, n) }
}

// A word's three trytes, low first.
pub fn trytes(w: Word) -> [Tryte; 3] {
    [builtin::tex(w, 0, 9) as Tryte, builtin::tex(w, 9, 9) as Tryte, builtin::tex(w, 18, 9) as Tryte]
}

// Code points: '0', a newline.
const ZERO_CP: Tryte = 48;
const NEWLINE: Tryte = 10;
// "fsd: bad sum in block ", and its length.
const HEAD_LEN: Word = 22;
// The line: the head, 13 digits, a newline and the 0.
const LINE_LEN: Word = HEAD_LEN + 15;

// "fsd: bad sum in block N\n", ended with 0, into `line`: where it starts.
// Apart from bad_sum so that a test can read it.
pub fn bad_sum_line(b: Word, inout line: [Tryte; LINE_LEN]) -> Word {
    let mut at = LINE_LEN - 2;
    line[at] = NEWLINE;
    line[at + 1] = 0;
    let mut n = b; // a block number: not negative, so its digits alone
    loop {
        at -= 1;
        line[at] = ZERO_CP + (n % 10) as Tryte;
        n = n / 10;
        if n == 0 {
            break;
        }
    }
    let head = "fsd: bad sum in block ";
    at -= HEAD_LEN;
    for i in 0..HEAD_LEN {
        line[at + i] = head[i];
    }
    at
}

// Say in the kernel log that block `b` failed its sum: one SYS_PUTS of
// "fsd: bad sum in block N", so that no other line comes between its
// words. Its line buffer stays in its own frame, off the stack's deepest
// chain: serve calls it once a call is over.
pub fn bad_sum(b: Word) {
    let mut line: [Tryte; LINE_LEN] = [0; LINE_LEN];
    let at = bad_sum_line(b, inout line);
    // SAFETY: the address of a tryte of a local, which SYS_PUTS reads up
    // to the 0 bad_sum_line put at its end.
    let p = unsafe { builtin::addr(line[at]) } as Word;
    call(SYS_PUTS, [p][..]);
}

// The incoming path's buffer: its first tryte.
pub fn pathbuf() -> Word {
    // SAFETY: only the address of fs_pathbuf, word-aligned, is taken.
    unsafe { builtin::addr(fs_pathbuf[0]) as Word - 1 }
}

// The words buffer: its first word's address (a word's centre).
pub fn words() -> Word {
    // SAFETY: only the address is taken.
    unsafe { builtin::addr(fs_words[0]) as Word }
}

// An FS_SPAWNAS record (SA_ARGS to SA_RUNAS + RA_RGID), a buffer of its
// own, whose RA_ record at SA_RUNAS is the one spawnas reads: its first
// word's address.
pub fn runas() -> Word {
    // SAFETY: only the address is taken.
    unsafe { builtin::addr(fs_runas[0]) as Word }
}

#[test]
fn trytes_split_a_word_low_first() {
    let w = 5 + (-7 << 9) + (9841 << 18);
    let t = trytes(w);
    assert_eq(t[0], 5);
    assert_eq(t[1], -7);
    assert_eq(t[2], 9841);
    let z = trytes(0);
    assert_eq(z[0] + z[1] + z[2], 0);
}

#[test]
fn words_are_read_and_written_where_they_are() {
    let out = words();
    set_word(out, 0, 11);
    set_word(out, 5, -3812798742493);
    assert_eq(word(out, 0), 11);
    assert_eq(word(out, 5), -3812798742493);
    // A word is three trytes on from the last: word 1 is untouched.
    set_word(out, 1, 7);
    set_word(out, 2, 8);
    assert_eq(word(out, 1), 7);
    assert_eq(word(out, 0), 11);
    // The path buffer's first tryte is one below its first word's centre.
    let first = pathbuf();
    set_word(first + 1, 0, 65 + (66 << 9) + (67 << 18));
    let t = trytes(word(first + 1, 0));
    assert_eq(t[0], 65);
    assert_eq(t[2], 67);
}

#[test]
fn the_bad_sum_line_names_the_block() {
    let mut line: [Tryte; LINE_LEN] = [0; LINE_LEN];
    let at = bad_sum_line(3812798742493, inout line);
    assert_eq(at, 0);
    let want = "fsd: bad sum in block 3812798742493\n";
    for i in 0..want.len() {
        assert_eq(line[at + i], want[i]);
    }
    assert_eq(line[want.len()], 0);
    let at = bad_sum_line(0, inout line);
    let want = "fsd: bad sum in block 0\n";
    for i in 0..want.len() {
        assert_eq(line[at + i], want[i]);
    }
    assert_eq(line[at + want.len()], 0);
}

#[test]
fn copies_overlap_and_clears_stop_where_told() {
    let out = words();
    // Each word's top tryte its own, so that a tryte short shows.
    for i in 0..4 {
        set_word(out, i, 100 + i + ((i + 1) << 18));
    }
    // Two words up by one, over themselves: as through a temporary.
    copy(out - 1 + 3, out - 1, 6);
    assert_eq(word(out, 0), 100 + (1 << 18));
    assert_eq(word(out, 1), 100 + (1 << 18));
    assert_eq(word(out, 2), 101 + (2 << 18));
    assert_eq(word(out, 3), 103 + (4 << 18));
    clear(out - 1, 6);
    assert_eq(word(out, 0), 0);
    assert_eq(word(out, 1), 0);
    assert_eq(word(out, 2), 101 + (2 << 18));
}
