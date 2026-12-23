//! How much of a log is kept: `size`, `keep`, `age` and `console`, from
//! /etc/logd or from the words of an IO_LOGSET.

use trynum::Word;

/// A log's rules.
#[derive(Clone, Copy, PartialEq)]
#[cfg_attr(test, derive(Debug))]
pub struct Rules {
    /// KiB `current` may take before it is rotated.
    pub size: Word,
    /// Rotated files kept.
    pub keep: Word,
    /// Days a rotated file is kept; 0 for as long as `keep` lets it.
    pub age: Word,
    /// Whether each line goes to the console too.
    pub console: bool,
}

/// The rules where nothing says otherwise.
pub const DEFAULTS: Rules = Rules { size: Word::new(64), keep: Word::new(4), age: Word::ZERO, console: false };

/// A rule by its name and the range its value may have.
struct Range {
    key: &'static str,
    min: Word,
    max: Word,
}

const SIZE: Range = Range { key: "size", min: Word::ONE, max: Word::new(65_536) };
const KEEP: Range = Range { key: "keep", min: Word::ONE, max: Word::new(243) };
const AGE: Range = Range { key: "age", min: Word::ZERO, max: Word::new(3_650) };
const CONSOLE: Range = Range { key: "console", min: Word::ZERO, max: Word::ONE };

impl Range {
    fn holds(&self, n: Word) -> bool {
        (self.min..=self.max).contains(&n)
    }
}

/// The rules an IO_LOGSET asks for: `size`, `keep`, `age` and `console`,
/// each None for the default. One out of range is the default too, and
/// `bad` hears its name.
pub fn asked<F: FnMut(&'static str)>(asked: [Option<Word>; 4], defaults: &Rules, mut bad: F) -> Rules {
    let mut pick = |range: &Range, n: Option<Word>, default: Word| match n {
        None => default,
        Some(n) if range.holds(n) => n,
        Some(_) => {
            bad(range.key);
            default
        }
    };
    let [size, keep, age, console] = asked;
    Rules {
        size: pick(&SIZE, size, defaults.size),
        keep: pick(&KEEP, keep, defaults.keep),
        age: pick(&AGE, age, defaults.age),
        console: pick(&CONSOLE, console, Word::from(defaults.console)) == Word::ONE,
    }
}

/// `text` as a whole number of digits only, or None. Held once it is past
/// every range, so that no run of digits leaves a word.
pub fn number(text: &str) -> Option<Word> {
    if text.is_empty() || !text.bytes().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let past = Word::new(1_000_000);
    Some(text.bytes().fold(Word::ZERO, |n, c| (n * Word::new(10) + Word::from(c - b'0')).min(past)))
}

/// The defaults /etc/logd gives: `size=`, `keep=` and `age=` lines, with
/// comments (`#`) and empty lines left out, the last of a key winning.
/// `bad` hears each line that is none of these or out of range, which
/// changes nothing.
pub fn read_defaults<F: FnMut(&str)>(text: &str, mut bad: F) -> Rules {
    let mut rules = DEFAULTS;
    for line in text.lines().filter(|l| !l.is_empty() && !l.starts_with('#')) {
        let (key, value) = line.split_once('=').unwrap_or((line, ""));
        let (range, to) = match key {
            "size" => (&SIZE, &mut rules.size),
            "keep" => (&KEEP, &mut rules.keep),
            "age" => (&AGE, &mut rules.age),
            _ => {
                bad(line);
                continue;
            }
        };
        match number(value).filter(|&n| range.holds(n)) {
            Some(n) => *to = n,
            None => bad(line),
        }
    }
    rules
}

#[cfg(test)]
mod tests {
    use super::*;
    use alloc::string::{String, ToString};
    use alloc::vec::Vec;

    fn set(words: [i64; 4], defaults: &Rules) -> (Rules, Vec<&'static str>) {
        let mut said = Vec::new();
        // As logd reads LOG_DEFAULT.
        let r = asked(words.map(|w| (w != -1).then_some(Word::new(w))), defaults, |k| said.push(k));
        (r, said)
    }

    fn rules(size: i64, keep: i64, age: i64, console: bool) -> Rules {
        Rules { size: Word::new(size), keep: Word::new(keep), age: Word::new(age), console }
    }

    #[test]
    fn what_a_program_asks_for() {
        assert_eq!(set([-1; 4], &DEFAULTS), (rules(64, 4, 0, false), Vec::new()));
        assert_eq!(set([1, 1, 0, 0], &DEFAULTS), (rules(1, 1, 0, false), Vec::new()));
        assert_eq!(set([65_536, 243, 3_650, 1], &DEFAULTS), (rules(65_536, 243, 3_650, true), Vec::new()));
        // No age limit, over a default that has one.
        let aged = rules(9, 8, 30, false);
        assert_eq!(set([-1, -1, 0, -1], &aged).0, rules(9, 8, 0, false));
        assert_eq!(set([-1; 4], &aged).0, aged);
    }

    #[test]
    fn past_a_range_is_said_and_the_default() {
        let d = rules(9, 8, 30, false);
        assert_eq!(set([0, 0, -2, 2], &d), (d, Vec::from(["size", "keep", "age", "console"])));
        assert_eq!(set([65_537, 244, 3_651, 0], &d), (d, Vec::from(["size", "keep", "age"])));
    }

    #[test]
    fn etc_logd() {
        let read = |text: &str| {
            let mut said: Vec<String> = Vec::new();
            let r = read_defaults(text, |l| said.push(l.to_string()));
            (r, said)
        };
        assert_eq!(read(""), (DEFAULTS, Vec::new()));
        assert_eq!(read("# a comment\n\nsize=100\nkeep=2\nage=7\nsize=200\n"), (rules(200, 2, 7, false), Vec::new()));
        let bad = ["size", "size=", "size=0", "keep=244", "age=-1", "age= 3", "colour=red", "console=1", "keep=99999999999999999999"];
        let (r, said) = read(&bad.join("\n"));
        assert_eq!(r, DEFAULTS);
        assert_eq!(said, bad);
    }
}
