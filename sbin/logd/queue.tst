// The lines of one log that wait to be written, in bounded room.

use room;

// What the waiting lines may take: their trytes, and LINE_COST for each, so
// that empty lines are bounded too.
pub const QUEUE_MAX: Word = 8192;
pub const LINE_COST: Word = 32;

// When a line was taken, in seconds since 1970 (UTC) and milliseconds, and
// the process that wrote it.
#[derive(Copy, Clone)]
pub struct Origin { pub seconds: Word, pub millis: Word, pub process: Word }

// Where its text ends, which starts where the last one's does.
struct Entry { origin: Origin, continues: bool, end: Word }

// A line as it waits.
pub struct Line { pub origin: Origin, pub continues: bool, pub text: [Tryte] }

// Whole lines in the order they came. Once one is dropped so is every later
// one until `clear`: the gap is then in one place, after the lines kept, and
// `dropped` says how wide it is.
pub struct Queue { text: Vec[Tryte], entries: Vec[Entry], dropped: Word }

impl Queue {
    pub fn new() -> Queue { Queue { text: Vec::new(), entries: Vec::new(), dropped: 0 } }

    pub fn push(inout self, origin: Origin, continues: bool, text: [Tryte]) {
        let cost = self.text.len() + text.len() + (self.entries.len() + 1) * LINE_COST;
        if self.dropped > 0
            || cost > QUEUE_MAX
            || !room::grow(inout self.text, text.len())
            || !room::grow(inout self.entries, 1)
        {
            self.drop_line();
            return;
        }
        self.text.append(text);
        self.entries.push(Entry { origin: origin, continues: continues, end: self.text.len() });
    }

    // Count a line that never got here.
    pub fn drop_line(inout self) { self.dropped += 1; }

    // Nothing to write, and nothing to say of lines dropped.
    pub fn is_empty(self) -> bool { self.entries.is_empty() && self.dropped == 0 }

    pub fn len(self) -> Word { self.entries.len() }

    pub fn dropped(self) -> Word { self.dropped }

    // Line `i` of them, the first 0.
    pub fn line(self, i: Word) -> Line from self {
        let start = if i == 0 { 0 } else { self.entries[i - 1].end };
        let origin = self.entries[i].origin;
        let continues = self.entries[i].continues;
        Line { origin: origin, continues: continues, text: self.text[start..self.entries[i].end] }
    }

    // Empty it, keeping its room.
    pub fn clear(inout self) {
        self.text.truncate(0);
        self.entries.truncate(0);
        self.dropped = 0;
    }
}
