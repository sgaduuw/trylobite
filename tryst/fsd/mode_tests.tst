// mode.tst's and who.tst's arithmetic held to the Rust's binary reading
// of a mode, row for row: mode_table.tst, which a program on the host
// wrote once from servers/fsd/src/lib.rs's own functions over trynum's
// B32. Every mode a mode can be (0 to MODE_MAX), and words no mode can
// be, either side of 32 bits. A module of the test image's root
// (tests.tst) alone, so that the server's section, which stores every
// static it has, does not carry the table.

use tryfs::layout::MODE_SETGID;
use tryfs::layout::MODE_SETUID;
use tryfs::layout::MODE_STICKY;
use tryfs::layout::ROOT_UID;
use tryfs::layout::UMASK_DEFAULT;
use mode;
use mode::SPECIAL;
use mode_table::EDGES;
use mode_table::ROWS;
use who::Who;

// The group bits, 0o077.
const GROUP_OTHER: Word = 63;

// 1 for true, else 0: one flag of a row's column 5.
fn flag(b: bool, k: Word) -> Word {
    if b { k } else { 0 }
}

// 2^k, for the bits of columns 6 and 7.
fn two_to(k: Word) -> Word {
    let mut p = 1;
    for _ in 0..k {
        p *= 2;
    }
    p
}

// Mode `m`'s row, as mode_table.tst's columns lay it out.
fn row(m: Word) -> [Word; 8] {
    let mut user = Who::zeroed();
    user.uid = 5;
    user.gid = 7;
    user.ngroups = 1;
    user.groups[0] = 9;
    let mut root = Who::zeroed();
    root.uid = ROOT_UID;
    let flags = flag(mode::has_one(m, MODE_SETGID), 1)
        + flag(mode::has_one(m, MODE_SETUID), 2)
        + flag(mode::has_one(m, MODE_STICKY), 4)
        + flag(mode::any(m, SPECIAL), 8);
    // Owner, group, others: the file's uid and gid for `user`.
    let classes: [(Word, Word); 3] = [(5, 8), (6, 7), (6, 8)];
    let mut user_may = 0;
    for c in 0..3 {
        let (uid, gid) = classes[c];
        for want in 1..8 {
            if user.may_as(m, uid, gid, false, want) {
                user_may += two_to(7 * c + want - 1);
            }
        }
    }
    let mut root_may = 0;
    for d in 0..2 {
        for want in 1..8 {
            if root.may_as(m, 6, 8, d == 1, want) {
                root_may += two_to(7 * d + want - 1);
            }
        }
    }
    [
        mode::without(m, SPECIAL),
        mode::without_one(m, MODE_SETGID),
        mode::without(m, UMASK_DEFAULT),
        mode::without(m, GROUP_OTHER),
        mode::with(m, MODE_SETGID),
        flags,
        user_may,
        root_may,
    ]
}

#[test]
fn bits_match_the_rust_b32_reading() {
    for m in 0..ROWS.len() {
        let got = row(m);
        for k in 0..8 {
            assert_eq(got[k], ROWS[m][k]);
        }
    }
    for e in 0..EDGES.len() {
        let got = row(EDGES[e][0]);
        for k in 0..8 {
            assert_eq(got[k], EDGES[e][k + 1]);
        }
    }
}
