// crates/tryfs/src/power.rs's tests of its script of ops (power_ops.tst
// says how they are run here) that cut each op's commit at every block
// write, in a mount afresh and in one mount since the format; that the
// older superblock's tree survives cuts in the commit after; and what
// the script leaves inline. power_torn.tst has the tests of torn
// superblocks, power.tst the file's other tests.

use layout::ROOT_INO;
use layout::N_ITEMS;
use layout::E_IO;
use layout::CH_BLOCK;
use check;
use fs::Fs;
use mem::NO_CUT;
use mem::MemStore;
use store::Store;
use common::new;
use common::when;
use common::counts_ok;
use common::mount_fresh;
use common::same_state;
use common::newest_of;
use common::falls_back;
use common::inline_of;
use common::count_extents;
use common::VALUE_WORDS;
use node;
use power_ops::DISK_BLOCKS;
use power_ops::OPS;
use power_ops::apply;
use power_ops::spare;
use power_ops::writes_of;
use power_ops::cut;
use power_ops::cut_run;
use power_ops::one_mount;
use power_ops::next_image;
use power_ops::after;

#[test]
fn every_cut_leaves_the_state_before_or_after() {
    let mut cur = new(DISK_BLOCKS);
    let mut nxt = spare();
    let mut run = spare();
    let mut view = spare();
    for i in 0..OPS {
        nxt.store.assign(cur.store);
        next_image(inout nxt, i);
        mount_fresh(inout cur);
        mount_fresh(inout nxt);
        assert(!same_state(inout cur, inout nxt)); // the op changes something
        let w = writes_of(inout run, cur.store, i);
        assert(w >= 2); // a commit writes a node and a superblock
        for k in 0..w + 1 {
            let result = cut_run(inout run, cur.store, i, k, 0, inout view);
            assert(result.is_ok() == (k == w));
            if k == w {
                // Every block, those the state cannot reach too.
                assert(view.store.same(nxt.store));
                assert(same_state(inout view, inout nxt));
            } else {
                assert(same_state(inout view, inout cur));
            }
            assert(check::check(inout view).is_empty());
        }
        cur.store.assign(nxt.store);
    }
}

#[test]
fn every_cut_in_one_mount_leaves_the_state_before_or_after() {
    let mut cur = new(DISK_BLOCKS);
    let mut nxt = spare();
    let mut run = spare();
    let mut again = spare();
    for i in 0..OPS {
        nxt.store.assign(cur.store);
        next_image(inout nxt, i);
        mount_fresh(inout cur);
        mount_fresh(inout nxt);
        one_mount(inout run, i);
        run.store.cut_after(NO_CUT, 0);
        apply(inout run, i).unwrap();
        run.commit().unwrap();
        let w = run.store.writes();
        assert(w >= 2); // a commit writes a node and a superblock
        for k in 0..w + 1 {
            one_mount(inout run, i);
            run.store.cut_after(k, 0);
            apply(inout run, i).unwrap();
            let result = run.commit();
            again.store.assign_disk_image(run.store);
            mount_fresh(inout again);
            assert(result.is_ok() == (k == w));
            if k == w {
                assert(same_state(inout again, inout nxt));
            } else {
                assert(same_state(inout again, inout cur));
            }
            assert(check::check(inout again).is_empty());
        }
        cur.store.assign(nxt.store);
    }
}

// The tree the older superblock names stays whole through the next
// commit, however far it got: with the newest tree damaged, the mount
// falls back to the state before the last op. Without the hold, that
// commit's fresh nodes land on blocks of the older tree, which the
// commit before freed, and the fallback fails its sums. Each cut starts
// from a mount afresh, which rebuilds the hold by walking the older
// tree, and from one mount since the format, where each commit hands
// what it freed to the hold.
#[test]
fn the_last_but_one_tree_survives_a_cut_in_the_next_commit() {
    // The image before op `i`, and op `i` committed: its tree is the
    // newest.
    let mut prev = new(DISK_BLOCKS);
    let mut newest = spare();
    let mut run = spare();
    let mut view = spare();
    for i in 0..OPS {
        newest.store.assign(prev.store);
        next_image(inout newest, i);
        if i >= 1 {
            mount_fresh(inout prev);
            mount_fresh(inout newest);
            let at = newest_of(newest);
            assert_eq(at.b, newest.super_used);
            let next = after(i);
            // What there is to protect: the older superblock's tree, as
            // the mount falls back to it, has a root of its own and
            // blocks the newest tree does not use, and every block it
            // uses is in use now.
            view.store.assign(newest.store);
            view.store.flip(at.root, N_ITEMS + 2);
            mount_fresh(inout view);
            assert(same_state(inout view, inout prev)); // the fallback
            assert(view.live.root != at.root);
            assert(newest.held_count() > 0); // nothing held
            for x in 0..newest.blocks {
                assert(!view.in_use(x) || newest.in_use(x)); // the older tree is all held
            }
            let w = writes_of(inout run, newest.store, next);
            for k in 0..w {
                let _ = cut(inout run, newest.store, next, k, 0);
                falls_back(inout view, run.store, at, inout prev);
            }
            one_mount(inout run, i + 1);
            let at = newest_of(run);
            run.store.cut_after(NO_CUT, 0);
            apply(inout run, next).unwrap();
            run.commit().unwrap();
            let w = run.store.writes();
            for k in 0..w {
                one_mount(inout run, i + 1);
                run.store.cut_after(k, 0);
                apply(inout run, next).unwrap();
                assert(run.commit() == Err(E_IO));
                falls_back(inout view, run.store, at, inout prev);
            }
        }
        prev.store.assign(newest.store);
    }
}

// Two cuts with a reboot between, in the same commit: the first cut at
// every write (and a superblock torn after one word), a mount afresh,
// which rebuilds the hold from the disk the cut left, then the same op
// cut again at every write. The older superblock's tree must still be
// whole: with the newest tree damaged, the mount falls back to it.
//
// The disk the first cut leaves is held on `newest`'s disk, which is
// made again from `prev` for each first cut: the four disks are `prev`,
// `newest`, `run` and `view`.
#[test]
fn a_reboot_between_two_cuts_keeps_the_fallback() {
    let mut runs = 0;
    let mut prev = new(DISK_BLOCKS);
    let mut newest = spare();
    let mut run = spare();
    let mut view = spare();
    for i in 0..OPS {
        newest.store.assign(prev.store);
        next_image(inout newest, i);
        if i >= 1 {
            mount_fresh(inout prev);
            mount_fresh(inout newest);
            let at = newest_of(newest);
            let next = after(i);
            let w = writes_of(inout run, newest.store, next);
            for f in 0..w + 1 {
                let (k1, torn) = if f < w { (f, 0) } else { (w - 1, 1) };
                if f > 0 {
                    newest.store.assign(prev.store);
                    next_image(inout newest, i);
                }
                let _ = cut(inout run, newest.store, next, k1, torn);
                newest.store.assign_disk_image(run.store); // the first cut's disk
                let w2 = writes_of(inout run, newest.store, next);
                for k2 in 0..w2 {
                    let _ = cut(inout run, newest.store, next, k2, 0);
                    falls_back(inout view, run.store, at, inout prev);
                    runs += 1;
                }
            }
            newest.store.assign(prev.store);
            next_image(inout newest, i);
        }
        prev.store.assign(newest.store);
    }
    assert(runs > 0);
}

// The leaves under node `b`: the Rust's reserve_tests::leaves(..).len().
fn count_leaves(inout fs: Fs[MemStore], b: Word) -> Word {
    let s = fs.node(b).unwrap();
    if node::level(fs.store, s) == 0 {
        return 1;
    }
    let mut kids: [Word; 400] = [0; 400];
    let mut nkids = 0;
    let end = node::end(fs.store, s);
    let mut pos = node::ITEMS;
    while pos < end {
        kids[nkids] = node::value(fs.store, s, pos, CH_BLOCK);
        nkids += 1;
        pos += node::size(fs.store, s, pos);
    }
    let mut n = 0;
    for i in 0..nkids {
        n += count_leaves(inout fs, kids[i]);
    }
    n
}

// File `path`'s inline value's words, -1 for none, and its extents: the
// Rust's `inline` closure.
fn inline_is(inout fs: Fs[MemStore], path: [Tryte], words: Word, extents: Word) -> bool {
    let ino = fs.resolve(ROOT_INO, path).unwrap();
    let mut out: [Word; VALUE_WORDS] = [0; VALUE_WORDS];
    inline_of(inout fs, ino, inout out) == words && count_extents(inout fs, ino) == extents
}

#[test]
fn the_script_keeps_inline_files_moves_one_and_splits_a_leaf_growing_one() {
    let mut cur = new(DISK_BLOCKS);
    let mut was = 0;
    for i in 0..OPS {
        next_image(inout cur, i);
        // The image after op `i`, mounted afresh, as the Rust's `after`.
        cur.reset();
        cur.now = when();
        cur.mount().unwrap();
        counts_ok(cur);
        if i == 5 {
            assert(inline_is(inout cur, "/w", 729, 0)); // Put("/w", 2187)
            assert(inline_is(inout cur, "/s", 34, 0));
        } else if i == 6 {
            // The write past INLINE_MAX moved /s.
            assert(inline_is(inout cur, "/s", -1, 1)); // WriteAt("/s", 50, 3, 2500)
        } else if i == 7 {
            assert(inline_is(inout cur, "/d/u", 729, 0)); // Rename("/t", "/d/u")
        } else if i == 8 {
            assert(inline_is(inout cur, "/d/u", 2, 0)); // Put("/d/u", 5)
        } else if i == 18 {
            let root = cur.root;
            was = count_leaves(inout cur, root); // Put("/m17x", 10)
        } else if i == 19 {
            assert(inline_is(inout cur, "/m17x", 729, 0)); // WriteAt("/m17x", 10, 7, 2177)
            let root = cur.root;
            // Growing /m17x's value split its leaf.
            assert_eq(count_leaves(inout cur, root), was + 1);
        }
    }
}
