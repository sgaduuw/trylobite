// crates/tryfs/src/power.rs's tests of a torn superblock, on its script
// of ops (power_ops.tst says how they are run here): a commit's
// superblock write cut after every length of it that leaves a distinct
// disk, past its summed words, and healed by the next commit. Apart from
// power_script.tst's so that they run in another image beside it.

use layout::ROOT_INO;
use layout::T_DIR;
use layout::MODE_DIR;
use layout::SB_SEQ;
use layout::SB_SUM;
use layout::SB_TABLE;
use layout::SB_WORDS;
use layout::RT_WORDS;
use layout::E_IO;
use check;
use fs::Fs;
use fs::Super;
use mem::MemStore;
use store::Store;
use common::new;
use common::same;
use common::err_of;
use common::mount_fresh;
use common::same_state;
use common::remount_onto;
use power_ops::DISK_BLOCKS;
use power_ops::OPS;
use power_ops::spare;
use power_ops::writes_of;
use power_ops::cut_run;
use power_ops::next_image;

// Every torn superblock, at every length that leaves a distinct disk:
// words past entry 0 are zero in every superblock this version writes
// (entries 1 on are RT_NONE), so a tear past SB_TABLE + RT_WORDS leaves
// the disk a tear there does. Whatever reaches the disk, it mounts, it
// holds exactly the state before or the state after, and check agrees.
// Which lengths give which depends on the words the two superblocks
// share (the boot record, the root's block, RT_SUM), so no length is
// pinned to an outcome; each outcome is asserted to occur.
#[test]
fn every_torn_superblock_length_is_before_or_after() {
    let last = SB_TABLE + RT_WORDS;
    // Before and whole, before and damaged, after.
    let mut whole = 0;
    let mut damaged = 0;
    let mut after = 0;
    let mut cur = new(DISK_BLOCKS);
    let mut nxt = spare();
    let mut run = spare();
    let mut view = spare();
    for i in 0..OPS {
        nxt.store.assign(cur.store);
        next_image(inout nxt, i);
        mount_fresh(inout cur);
        mount_fresh(inout nxt);
        let writes = writes_of(inout run, cur.store, i);
        let b = 1 - cur.super_used; // the block this commit writes
        for k in last..SB_WORDS {
            assert(cur.store.word(b, k) == nxt.store.word(b, k));
        }
        let mut want = check::Text::new();
        want.s("superblock ");
        want.num(b);
        want.s(": damaged (its sum or its fields are wrong)");
        for torn in 1..last + 1 {
            let result = cut_run(inout run, cur.store, i, writes - 1, torn, inout view);
            assert_eq(err_of(result), E_IO);
            if same_state(inout view, inout nxt) {
                assert_eq(view.super_used, b);
                assert(view.supers[b] == Super::Good(cur.seq + 1));
                assert(check::check(inout view).is_empty());
                after += 1;
            } else {
                assert(same_state(inout view, inout cur)); // neither the state before nor after
                assert_eq(view.super_used, 1 - b);
                assert_eq(view.seq, cur.seq);
                if view.supers[b] == Super::Good(cur.seq - 1) {
                    assert(check::check(inout view).is_empty());
                    whole += 1;
                } else if view.supers[b] == Super::Damaged {
                    let bad = check::check(inout view);
                    assert_eq(bad.len(), 1);
                    assert(same(bad[0].text().text(), want.text()));
                    damaged += 1;
                } else {
                    panic("the torn block is neither whole nor damaged");
                }
            }
        }
        cur.store.assign(nxt.store);
    }
    assert(whole > 0 && damaged > 0 && after > 0);
}

// Whatever a torn superblock leaves, the next commit writes the block
// the mount did not take whole: both superblocks sound, check clean.
#[test]
fn a_torn_superblock_heals_at_the_next_commit() {
    let mut cur = new(DISK_BLOCKS);
    let mut run = spare();
    let mut view = spare();
    let mut again = spare();
    let torns = [1, SB_SEQ + 1, SB_SUM, SB_SUM + 1];
    let mut damaged = 0;
    for i in 0..OPS {
        let writes = writes_of(inout run, cur.store, i);
        for t in 0..4 {
            let _ = cut_run(inout run, cur.store, i, writes - 1, torns[t], inout view);
            let b = 1 - view.super_used; // the block the next commit writes
            if view.supers[b] == Super::Damaged {
                damaged += 1;
            }
            view.create(ROOT_INO, "heal", T_DIR, MODE_DIR).unwrap();
            view.commit().unwrap();
            remount_onto(view, inout again);
            assert(again.supers[b] == Super::Good(view.seq));
            assert(again.supers[1 - b] == Super::Good(view.seq - 1));
            assert(check::check(inout again).is_empty());
        }
        next_image(inout cur, i);
    }
    if damaged == 0 {
        panic("no tear left a damaged block to heal");
    }
}

#[test]
fn a_superblock_torn_past_its_summed_words_is_whole() {
    let mut cur = new(DISK_BLOCKS);
    let mut nxt = spare();
    let mut run = spare();
    let mut view = spare();
    for i in 0..OPS {
        nxt.store.assign(cur.store);
        next_image(inout nxt, i);
        mount_fresh(inout nxt);
        let w = writes_of(inout run, cur.store, i);
        let _ = cut_run(inout run, cur.store, i, w - 1, SB_WORDS, inout view);
        assert(same_state(inout view, inout nxt));
        assert(check::check(inout view).is_empty());
        cur.store.assign(nxt.store);
    }
}

