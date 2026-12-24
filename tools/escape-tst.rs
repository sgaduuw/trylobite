// Writes tryst/tryfs/escape.tst: the code points a tryte can hold (0 to
// 9,841) that Rust's `{:?}` writes as `\u{...}`, as runs, for the Tryst
// checker's names (check.tst), which must be what the Rust checker
// writes. They are Rust's Unicode tables (char::escape_debug: a
// grapheme extender, or a character that is not printable), which
// Python's unicodedata does not hold whole, so this is Rust:
//
//     rustc --edition 2021 -o /tmp/escape-tst tools/escape-tst.rs
//     /tmp/escape-tst > tryst/tryfs/escape.tst
//
// with the toolchain of rust-toolchain.toml. Run it again when that
// moves to a Rust of a newer Unicode, and commit what it writes. `make
// tryst-escape` (CI's `checks` job) fails while the two differ.

fn main() {
    let mut runs: Vec<(u32, u32)> = Vec::new();
    for c in 0..=9841u32 {
        let Some(ch) = char::from_u32(c) else { continue };
        let escaped: String = ch.escape_debug().collect();
        if !escaped.starts_with("\\u{") {
            continue;
        }
        match runs.last_mut() {
            Some(r) if r.1 + 1 == c => r.1 = c,
            _ => runs.push((c, c)),
        }
    }
    let (major, minor, update) = char::UNICODE_VERSION;
    println!("// Written by tools/escape-tst.rs (Unicode {major}.{minor}.{update}): do not edit.");
    println!("// The code points 0 to 9,841 that Rust's `{{:?}}` writes as `\\u{{...}}`,");
    println!("// a grapheme extender or a character that is not printable, as runs:");
    println!("// each run's first and last, in order.");
    println!();
    println!("pub const RUNS: Word = {};", runs.len());
    println!();
    println!("pub static ESCAPED: [Word; {}] = [", 2 * runs.len());
    for (lo, hi) in &runs {
        println!("    {lo}, {hi},");
    }
    println!("];");
}
