//! Writes `layout.rs`: every `.equ NAME, EXPR` of include/layout.s that
//! is worked out from numbers and earlier names with + - * and
//! parentheses, as a Rust constant, so that the library repeats none of
//! the kernel's numbers (AGENTS.md). One that fits an i32 is an i32, any
//! other an i64; one that needs a name from a build (such as NPROG) is
//! left out. The kernel's crate (kernel/rust/trykern), the filesystem's
//! (crates/tryfs), the file server (servers/fsd), the IP server
//! (servers/ipd) and the host disk tool (tools/rust/tryfs) share this
//! script and get every one as an i64, since they work in words.
//!
//! A crate that depends on trynum (its Cargo.toml names it) also gets two
//! typed views of every constant: `word::NAME: Word`, and, for one that
//! is not negative and fits 32 bits, `index::NAME: usize`. The check is
//! the manifest, not a list of crate names, so a crate that adopts trynum
//! gets them with no edit here; the kernel's and the IP server's crates
//! do not depend on trynum, where `Word` would not resolve.

use std::path::Path;

/// Ask cargo to run this script again when `path` changes. Written
/// out rather than with `println!`, which the subset counts
/// (docs/rust-subset.md, `fmt-macro`), host-only code included.
fn rerun_if_changed(path: &Path) {
    use std::io::Write;
    let mut line = b"cargo::rerun-if-changed=".to_vec();
    line.extend_from_slice(path.as_os_str().as_encoded_bytes());
    line.push(b'\n');
    std::io::stdout().write_all(&line).expect("standard output");
}

fn main() {
    // The crates sharing this script sit at different depths (crates/tryfs,
    // kernel/rust/trykern, tools/rust/tryfs), so look up from the crate for
    // the repository's root, the first directory with rust-toolchain.toml:
    // not for include/layout.s itself, which a worktree nested in a
    // checkout (.worktrees/) would find in the outer checkout if its own
    // were missing.
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .find(|dir| dir.join("rust-toolchain.toml").exists())
        .expect("rust-toolchain.toml above the crate");
    let layout = root.join("include/layout.s");
    rerun_if_changed(&layout);
    let text = std::fs::read_to_string(&layout).expect("include/layout.s");
    let words = std::env::var("CARGO_PKG_NAME").is_ok_and(|name| {
        matches!(
            name.as_str(),
            "trykern" | "tryfs" | "fsd" | "ipd" | "tryfs-tool"
        )
    });
    let manifest = Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml");
    rerun_if_changed(&manifest);
    let typed = std::fs::read_to_string(&manifest)
        .expect("Cargo.toml")
        .lines()
        .any(|line| line.trim_start().starts_with("trynum"));
    // Few names, one pass over one file: a list of pairs, searched in
    // order, is all the parser needs.
    let mut names: Vec<(String, i64)> = Vec::new();
    let mut out = String::from("// Written by build.rs from include/layout.s.\n");
    let mut word_view = String::new();
    let mut indexes = String::new();
    let mut checks = String::new();
    for line in text.lines() {
        let Some(rest) = line.trim_start().strip_prefix(".equ") else {
            continue;
        };
        let rest = rest.split('#').next().unwrap_or("");
        let Some((name, expr)) = rest.split_once(',') else {
            continue;
        };
        let name = name.trim();
        let mut p = Parser {
            s: expr.trim().as_bytes(),
            i: 0,
            names: &names,
        };
        let Some(value) = p.expr().filter(|_| p.done()) else {
            continue;
        };
        names.push((name.to_string(), value));
        let ty = if !words && i32::try_from(value).is_ok() {
            "i32"
        } else {
            "i64"
        };
        let text = value.to_string();
        out.push_str(&["pub const ", name, ": ", ty, " = ", &text, ";\n"].concat());
        // The views are of the same number, so a constant a word cannot
        // hold has none. Only the names in BEYOND_A_WORD may be so: a new
        // one that does not fit is a mistake to stop the build on, not a
        // view to drop in silence, and a listed one that now fits is a
        // stale entry.
        let fits = value.abs() <= WORD_MAX;
        if fits == BEYOND_A_WORD.contains(&name) {
            let why = [
                name,
                " = ",
                &text,
                ": BEYOND_A_WORD in build.rs is out of date",
            ];
            std::panic::panic_any(why.concat());
        }
        if !fits {
            continue;
        }
        let word = ["    pub const ", name, ": Word = Word::new(", &text, ");\n"];
        word_view.push_str(&word.concat());
        if u32::try_from(value).is_ok() {
            let index = ["    pub const ", name, ": usize = ", &text, ";\n"];
            indexes.push_str(&index.concat());
            let same = [
                "        assert_eq!(index::",
                name,
                ", ",
                name,
                " as usize);\n",
            ];
            checks.push_str(&same.concat());
        }
        let same = [
            "        assert_eq!(word::",
            name,
            ".to_i64(), i64::from(",
            name,
            "));\n",
        ];
        checks.push_str(&same.concat());
    }
    if typed {
        out.push_str("pub mod word {\n    use trynum::Word;\n");
        out.push_str(&word_view);
        out.push_str("}\npub mod index {\n");
        out.push_str(&indexes);
        // One assertion per name: the views are written from the same
        // number as the raw constant, and this proves it stays so.
        out.push_str("}\n#[cfg(test)]\n#[test]\nfn typed_views_equal_the_raw_constants() {\n    use self::*;\n");
        out.push_str(&checks);
        out.push_str("}\n");
    }
    let dest = Path::new(&std::env::var("OUT_DIR").unwrap()).join("layout.rs");
    std::fs::write(dest, out).unwrap();
}

/// The largest word, (3^27 - 1) / 2: trynum's `Word::MAX`, repeated here
/// because a build script cannot depend on the crate it builds for.
const WORD_MAX: i64 = (3_i64.pow(27) - 1) / 2;

/// The constants too big for a word, which have no `word` view: a count
/// of ticks that needs a `DWord`.
const BEYOND_A_WORD: &[&str] = &["TIMEH_TICKS"];

struct Parser<'a> {
    s: &'a [u8],
    i: usize,
    names: &'a [(String, i64)],
}

impl Parser<'_> {
    fn skip(&mut self) {
        while self.s.get(self.i).is_some_and(|c| c.is_ascii_whitespace()) {
            self.i += 1;
        }
    }

    fn done(&mut self) -> bool {
        self.skip();
        self.i == self.s.len()
    }

    fn eat(&mut self, c: u8) -> bool {
        self.skip();
        let found = self.s.get(self.i) == Some(&c);
        if found {
            self.i += 1;
        }
        found
    }

    fn expr(&mut self) -> Option<i64> {
        let mut v = self.term()?;
        loop {
            if self.eat(b'+') {
                v = v.checked_add(self.term()?)?;
            } else if self.eat(b'-') {
                v = v.checked_sub(self.term()?)?;
            } else {
                return Some(v);
            }
        }
    }

    fn term(&mut self) -> Option<i64> {
        let mut v = self.unary()?;
        while self.eat(b'*') {
            v = v.checked_mul(self.unary()?)?;
        }
        Some(v)
    }

    fn unary(&mut self) -> Option<i64> {
        if self.eat(b'-') {
            return self.unary()?.checked_neg();
        }
        if self.eat(b'(') {
            let v = self.expr()?;
            return self.eat(b')').then_some(v);
        }
        self.skip();
        let start = self.i;
        while self
            .s
            .get(self.i)
            .is_some_and(|c| c.is_ascii_alphanumeric() || *c == b'_')
        {
            self.i += 1;
        }
        let word = std::str::from_utf8(&self.s[start..self.i]).ok()?;
        match word.parse::<i64>() {
            Ok(n) => Some(n),
            Err(_) => self
                .names
                .iter()
                .find(|(name, _)| name == word)
                .map(|&(_, v)| v),
        }
    }
}
