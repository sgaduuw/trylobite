// common.tst's same_state, which the power tests compare two mounts
// with where the Rust compares two `State`s: it must tell two mounts
// apart when they differ only in a file's contents, at a whole word, in
// a tail tryte, inline, or in a nested directory, or in a name or a
// kind, as the Rust's comparison does. No Rust test is its counterpart.

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::T_DIR;
use layout::MODE_DIR;
use fs::Fs;
use mem::MemStore;
use store::Store;
use common::new;
use common::mount_fresh;
use common::same_state;

const BLOCKS: Word = 60;

// `n` trytes all `t` at `pos` of file `ino`, a block at a time.
fn wr(inout fs: Fs[MemStore], ino: Word, pos: Word, t: Tryte, n: Word) {
    let mut done = 0;
    while done < n {
        let at = pos + done;
        let m = (PAGE - at % PAGE).min(n - done);
        let w = fs.write_at_begin(ino, at, m).unwrap();
        fs.store.fill_trytes(w.slot, w.at, m, t);
        fs.write_at_end(w).unwrap();
        done += m;
    }
    let mut node = fs.iget(ino).unwrap();
    node.size = node.size.max(pos + n);
    fs.iput(node).unwrap();
}

fn file(inout fs: Fs[MemStore], dir: Word, name: [Tryte]) -> Word {
    fs.create(dir, name, T_FILE, MODE_FILE).unwrap().ino
}

fn settle(inout a: Fs[MemStore], inout b: Fs[MemStore]) {
    a.commit().unwrap();
    b.commit().unwrap();
    mount_fresh(inout a);
    mount_fresh(inout b);
}

#[test]
fn probe_identical_files_are_the_same() {
    let mut a = new(BLOCKS);
    let mut b = new(BLOCKS);
    let ia = file(inout a, ROOT_INO, "f");
    wr(inout a, ia, 0, 1, PAGE + 5);
    let ib = file(inout b, ROOT_INO, "f");
    wr(inout b, ib, 0, 1, PAGE + 5);
    settle(inout a, inout b);
    assert(same_state(inout a, inout b));
}

#[test]
fn probe_a_tail_tryte_differs() {
    let mut a = new(BLOCKS);
    let mut b = new(BLOCKS);
    let ia = file(inout a, ROOT_INO, "f");
    wr(inout a, ia, 0, 1, PAGE + 5);
    let ib = file(inout b, ROOT_INO, "f");
    wr(inout b, ib, 0, 1, PAGE + 5);
    wr(inout b, ib, PAGE + 4, 2, 1);
    settle(inout a, inout b);
    assert(a.iget(ia).unwrap().size == b.iget(ib).unwrap().size);
    assert(!same_state(inout a, inout b));
}

#[test]
fn probe_a_whole_word_differs() {
    let mut a = new(BLOCKS);
    let mut b = new(BLOCKS);
    let ia = file(inout a, ROOT_INO, "f");
    wr(inout a, ia, 0, 1, PAGE + 5);
    let ib = file(inout b, ROOT_INO, "f");
    wr(inout b, ib, 0, 1, PAGE + 5);
    wr(inout b, ib, 3000, 2, 1);
    settle(inout a, inout b);
    assert(!same_state(inout a, inout b));
}

#[test]
fn probe_an_inline_tryte_differs() {
    let mut a = new(BLOCKS);
    let mut b = new(BLOCKS);
    let ia = file(inout a, ROOT_INO, "f");
    wr(inout a, ia, 0, 1, 10);
    let ib = file(inout b, ROOT_INO, "f");
    wr(inout b, ib, 0, 1, 10);
    wr(inout b, ib, 7, 2, 1);
    settle(inout a, inout b);
    assert(!same_state(inout a, inout b));
}

#[test]
fn probe_a_nested_file_differs_and_names_and_kinds_count() {
    let mut a = new(BLOCKS);
    let mut b = new(BLOCKS);
    let da = a.create(ROOT_INO, "d", T_DIR, MODE_DIR).unwrap().ino;
    let ia = file(inout a, da, "f");
    wr(inout a, ia, 0, 1, 100);
    let db = b.create(ROOT_INO, "d", T_DIR, MODE_DIR).unwrap().ino;
    let ib = file(inout b, db, "f");
    wr(inout b, ib, 0, 1, 100);
    settle(inout a, inout b);
    assert(same_state(inout a, inout b));
    wr(inout b, ib, 50, 3, 1);
    settle(inout a, inout b);
    assert(!same_state(inout a, inout b));
    // A name, and a kind, with the contents the same.
    let mut c = new(BLOCKS);
    let mut e = new(BLOCKS);
    file(inout c, ROOT_INO, "x");
    file(inout e, ROOT_INO, "y");
    settle(inout c, inout e);
    assert(!same_state(inout c, inout e));
    let mut g = new(BLOCKS);
    let mut h = new(BLOCKS);
    g.create(ROOT_INO, "x", T_DIR, MODE_DIR).unwrap();
    file(inout h, ROOT_INO, "x");
    settle(inout g, inout h);
    assert(!same_state(inout g, inout h));
}
