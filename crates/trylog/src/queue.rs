//! The lines of one log that wait to be written, in bounded room.

use alloc::vec::Vec;
use trynum::Word;

/// What the waiting lines may take: their bytes, and LINE_COST for each,
/// so that empty lines are bounded too.
pub const QUEUE_MAX: usize = 8192;
pub const LINE_COST: usize = 32;

/// When a line was taken, and who wrote it.
#[derive(Clone, Copy, PartialEq)]
#[cfg_attr(test, derive(Debug))]
pub struct Origin {
    pub seconds: Word, // since 1970, UTC
    pub millis: Word,
    pub process: Word,
}

struct Entry {
    origin: Origin,
    continues: bool,
    end: usize, // where its bytes end; they start where the last one's do
}

/// A line as it waits.
#[derive(Clone, Copy, PartialEq)]
#[cfg_attr(test, derive(Debug))]
pub struct Line<'a> {
    pub origin: Origin,
    pub continues: bool,
    pub text: &'a [u8],
}

/// Whole lines in the order they came. Once one is dropped so is every
/// later one until `clear`: the gap is then in one place, after the lines
/// kept, and `dropped` says how wide it is.
#[derive(Default)]
pub struct Queue {
    bytes: Vec<u8>,
    entries: Vec<Entry>,
    dropped: usize,
}

impl Queue {
    pub fn new() -> Queue {
        Queue::default()
    }

    pub fn push(&mut self, origin: Origin, continues: bool, text: &[u8]) {
        let cost = self.bytes.len() + text.len() + (self.entries.len() + 1) * LINE_COST;
        if self.dropped > 0
            || cost > QUEUE_MAX
            || self.bytes.try_reserve(text.len()).is_err()
            || self.entries.try_reserve(1).is_err()
        {
            return self.drop_line();
        }
        self.bytes.extend_from_slice(text);
        self.entries.push(Entry { origin, continues, end: self.bytes.len() });
    }

    /// Count a line that never got here.
    pub fn drop_line(&mut self) {
        self.dropped += 1;
    }

    /// Nothing to write, and nothing to say of lines dropped.
    pub fn is_empty(&self) -> bool {
        self.entries.is_empty() && self.dropped == 0
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn dropped(&self) -> usize {
        self.dropped
    }

    pub fn lines(&self) -> impl Iterator<Item = Line<'_>> {
        let mut start = 0;
        self.entries.iter().map(move |e| {
            let text = &self.bytes[start..e.end];
            start = e.end;
            Line { origin: e.origin, continues: e.continues, text }
        })
    }

    /// Empty it, keeping its room.
    pub fn clear(&mut self) {
        self.bytes.clear();
        self.entries.clear();
        self.dropped = 0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::LINE_MAX;
    use alloc::vec;

    fn origin(n: usize) -> Origin {
        let w = Word::from_usize(n).unwrap();
        Origin { seconds: w, millis: w + Word::ONE, process: w + Word::new(2) }
    }

    #[test]
    fn lines_come_out_as_they_went_in() {
        let mut q = Queue::new();
        assert!(q.is_empty());
        q.push(origin(1), false, b"one");
        q.push(origin(2), true, b"");
        q.push(origin(3), false, b"three");
        let got: Vec<_> = q.lines().collect();
        assert_eq!(got[0], Line { origin: origin(1), continues: false, text: b"one" });
        assert_eq!(got[1], Line { origin: origin(2), continues: true, text: b"" });
        assert_eq!(got[2], Line { origin: origin(3), continues: false, text: b"three" });
        q.clear();
        assert!(q.is_empty() && q.lines().next().is_none());
    }

    #[test]
    fn what_does_not_fit_is_dropped_whole_and_counted() {
        for len in [0, 1, 80, 1000, LINE_MAX] {
            let text = vec![b'x'; len];
            let mut q = Queue::new();
            for i in 0..1000 {
                q.push(origin(i), false, &text);
            }
            assert_eq!(q.len(), QUEUE_MAX / (len + LINE_COST));
            assert!(q.len() > 0 && q.dropped() > 0); // both happened
            assert_eq!(q.len() + q.dropped(), 1000);
            assert!(q.lines().all(|l| l.text == text));
        }
    }

    #[test]
    fn after_a_drop_nothing_is_kept_until_it_is_emptied() {
        let mut q = Queue::new();
        q.push(origin(0), false, &[b'x'; LINE_MAX]);
        q.push(origin(1), false, &[b'x'; LINE_MAX]);
        assert_eq!((q.len(), q.dropped()), (1, 1));
        q.push(origin(2), false, b"small"); // would fit
        assert_eq!((q.len(), q.dropped()), (1, 2));
        q.clear();
        q.push(origin(3), false, b"small");
        assert_eq!((q.len(), q.dropped()), (1, 0));
    }

    #[test]
    fn a_drop_alone_is_something_to_say() {
        let mut q = Queue::new();
        q.drop_line();
        assert!(!q.is_empty());
    }
}
