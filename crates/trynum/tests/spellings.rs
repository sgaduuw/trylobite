//! Tern and Hept spellings (#221) read back by a parser written from the
//! plan's alphabet alone, each of minimal length and given in one `out`
//! call, and Hept agreeing with Tern taken three trits at a time. From
//! the Task 1 review (Granny).

use trynum::Word;

const WORD_MAX: i64 = (3i64.pow(27) - 1) / 2;
// The plan's ruling 2, written out digit by digit, not trynum's constant.
const PLAN_HEPT: &[u8] = b"MNPQRSTUVWXYZ0123456789ABCD";

fn spell(v: i64, hept: bool) -> (Vec<u8>, usize) {
    let mut got = Vec::new();
    let mut calls = 0;
    let mut out = |b: &[u8]| {
        calls += 1;
        got.extend_from_slice(b)
    };
    if hept {
        Word::new(v).write_hept(&mut out)
    } else {
        Word::new(v).write_tern(&mut out)
    }
    (got, calls)
}

fn value(c: u8, hept: bool) -> i128 {
    if hept {
        PLAN_HEPT.iter().position(|&x| x == c).expect("hept digit") as i128 - 13
    } else {
        match c {
            b'-' => -1,
            b'0' => 0,
            b'+' => 1,
            _ => panic!("tern digit"),
        }
    }
}

fn parse(s: &[u8], hept: bool) -> i128 {
    let base = if hept { 27 } else { 3 };
    s.iter().fold(0i128, |v, &c| v * base + value(c, hept))
}

/// Fewest balanced digits of `base` that hold `v`.
fn min_digits(v: i128, base: i128) -> usize {
    let (mut k, mut half) = (1, (base - 1) / 2);
    while v.abs() > half {
        k += 1;
        half = half * base + (base - 1) / 2;
    }
    k
}

fn check(v: i64) {
    for hept in [false, true] {
        let (s, calls) = spell(v, hept);
        assert_eq!(calls, 1, "{v}: one call to out");
        assert_eq!(parse(&s, hept), v as i128, "{v} read back");
        let base = if hept { 27 } else { 3 };
        assert_eq!(s.len(), min_digits(v as i128, base), "{v}: minimal length");
    }
    // Hept is Tern taken three trits at a time.
    let (t, _) = spell(v, false);
    let mut t = t;
    while t.len() % 3 != 0 {
        t.insert(0, b'0');
    }
    let (h, _) = spell(v, true);
    let from_tern: Vec<u8> = t
        .chunks(3)
        .map(|c| {
            let d = 9 * value(c[0], false) + 3 * value(c[1], false) + value(c[2], false);
            PLAN_HEPT[(13 + d) as usize]
        })
        .collect();
    let mut from_tern: &[u8] = &from_tern;
    while from_tern.len() > 1 && from_tern[0] == b'0' {
        from_tern = &from_tern[1..];
    }
    assert_eq!(from_tern, &h[..], "{v}: hept is tern in triples");
}

#[test]
fn spellings_read_back_minimal_and_agree() {
    for v in -100_000..=100_000 {
        check(v);
    }
    for k in 1..=27u32 {
        let h = (3i64.pow(k) - 1) / 2; // the largest k-trit value
        for v in [h - 1, h, h + 1, -h - 1, -h, -h + 1] {
            if v.abs() <= WORD_MAX {
                check(v);
            }
        }
    }
    for d in 0..100_000 {
        check(WORD_MAX - d);
        check(-WORD_MAX + d);
    }
}

#[test]
fn the_plans_examples() {
    let cases: [(i64, &str); 11] = [
        (0, "0"),
        (13, "D"),
        (-13, "M"),
        (14, "1M"),
        (-14, "ZD"),
        (9_841, "DDD"),
        (-9_841, "MMM"),
        (WORD_MAX, "DDDDDDDDD"),
        (-WORD_MAX, "MMMMMMMMM"),
        (1, "1"),
        (-1, "Z"),
    ];
    for (v, want) in cases {
        assert_eq!(spell(v, true).0, want.as_bytes(), "{v}");
    }
}
