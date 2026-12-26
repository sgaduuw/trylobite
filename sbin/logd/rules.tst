// How much of a log is kept: `size`, `keep`, `age` and `console`, from
// /etc/logd or from the words of an IO_LOGSET.

use layout::LOG_DEFAULT;
use trystd::log;
use trystd::text;

// A log's rules: the KiB `current` may take before it is rotated, the rotated
// files kept, the days one is, 0 for as long as `keep` lets it, and whether
// each line goes to the console too.
#[derive(Copy, Clone)]
pub struct Rules { pub size: Word, pub keep: Word, pub age: Word, pub console: bool }

// The rules where nothing says otherwise.
pub fn standard() -> Rules { Rules { size: 64, keep: 4, age: 0, console: false } }

// A rule by the range its value may have.
#[derive(Copy, Clone)]
struct Range { min: Word, max: Word }

impl Range {
    fn holds(self, n: Word) -> bool { n >= self.min && n <= self.max }
}

fn size() -> Range { Range { min: 1, max: 65536 } }
fn keep() -> Range { Range { min: 1, max: 243 } }
fn age() -> Range { Range { min: 0, max: 3650 } }
fn console() -> Range { Range { min: 0, max: 1 } }

// The rules an IO_LOGSET asks for: `words` are `size`, `keep`, `age` and
// `console`, each LOG_DEFAULT for what `defaults` has. One out of range is the
// default too, and `bad` hears its name.
pub fn asked[F: FnMut([Tryte])](words: [Word; 4], defaults: Rules, inout bad: F) -> Rules {
    let mut pick = fn(n: Word, key: [Tryte], range: Range, default: Word) {
        if n == LOG_DEFAULT {
            default
        } else if range.holds(n) {
            n
        } else {
            bad(key);
            default
        }
    };
    Rules {
        size: pick(words[0], "size", size(), defaults.size),
        keep: pick(words[1], "keep", keep(), defaults.keep),
        age: pick(words[2], "age", age(), defaults.age),
        console: pick(words[3], "console", console(), if defaults.console { 1 } else { 0 }) == 1,
    }
}

// The defaults /etc/logd gives: `size=`, `keep=` and `age=` lines, with
// comments (`#`) and empty lines left out, the last of a key winning. `bad`
// hears each line that is none of these or out of range, which changes
// nothing.
pub fn read_defaults[F: FnMut([Tryte])](conf: [Tryte], inout bad: F) -> Rules {
    let mut rules = standard();
    let mut at = 0;
    while let Some(span) = text::next_line(conf, inout at) {
        let line = span.of(conf);
        if line.len() == 0 || line[0] == '#' {
            continue;
        }
        let equals = line.position(fn(t) t == '=').unwrap_or(line.len());
        let key = line[..equals];
        let n = if equals < line.len() { log::number(line[equals + 1..]).unwrap_or(-1) } else { -1 };
        if key.same("size") && size().holds(n) {
            rules.size = n;
        } else if key.same("keep") && keep().holds(n) {
            rules.keep = n;
        } else if key.same("age") && age().holds(n) {
            rules.age = n;
        } else {
            bad(line);
        }
    }
    rules
}
