// When a log's files are rotated, and which are renamed and deleted.
// `current` is written; `1` is the newest rotated file, and higher numbers
// are older.

use trystd::log;

pub const DAY: Word = 86400;
const KIB: Word = 1024;

// The number of a rotated file by its name: digits with no 0 before them. A
// name logd did not give is None, and is left alone.
pub fn number_of(name: [Tryte]) -> Option[Word] {
    if name.len() > 6 || name.len() > 0 && name[0] == '0' { None } else { log::number(name) }
}

// Whether `current`, holding `held` trytes, is rotated before `more` go in,
// with a limit of `size` KiB. Never when empty: a line longer than the limit
// has to go somewhere.
pub fn due(held: Word, more: Word, size: Word) -> bool { held > 0 && held + more > size * KIB }

// The first number from 1 that no rotated file of `have` has. Before `current`
// becomes `1` those below it are renamed to the number above, the highest
// first: no rename then lands on a file, which the file server would refuse
// while anyone reads it, and a rotation that stopped part way is made good by
// the next.
pub fn first_free(have: [Word]) -> Word {
    let mut n = 1;
    while have.any(fn(h) h == n) {
        n += 1;
    }
    n
}

// Whether the rotated file `number`, last written at `modified`, goes: past
// `keep`, or older than `age` days (0 is no limit).
pub fn expired(number: Word, modified: Word, now: Word, keep: Word, age: Word) -> bool {
    number > keep || age > 0 && now - modified > age * DAY
}
