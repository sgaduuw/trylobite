// What svcd says of its services (SVC_STATUS): a line each, NAME STATE LISTED
// PID RESTARTS LAST, how the service's process is and what its file says (on,
// off or gone) being two words, so that neither hides the other.

use trystd::ipc;
use trystd::text;
use trystd::text::Span;

const ROOM: Word = 1024; // to ask with at first, and more of at a time

pub struct Status { text: Vec[Tryte] }

impl Status {
    // As svcd has it now. A list that was cut is asked for again with more
    // room: it must not pass for a whole one.
    pub fn ask() -> Result[Status, Word] {
        let more: [Tryte; ROOM] = [0; ROOM];
        let mut text = Vec::of(more[..]);
        loop {
            let n = ipc::svc_status(inout text[..])?;
            if n <= text.len() {
                text.truncate(n);
                return Ok(Status { text: text });
            }
            while text.len() < n {
                text.append(more[..]);
            }
        }
    }

    // The next service from `at` on, 0 for the first, and `at` moved past it.
    pub fn next(self, inout at: Word) -> Option[Row] {
        let line = text::next_line(self.text[..], inout at)?;
        let mut word = line.start;
        Some(Row {
            name: text::next_word(self.text[..line.end], inout word)?,
            state: text::next_word(self.text[..line.end], inout word)?,
            listed: text::next_word(self.text[..line.end], inout word)?,
        })
    }

    pub fn of(self, part: Span) -> [Tryte] from self { part.of(self.text[..]) }

    fn find(self, name: [Tryte]) -> Option[Row] {
        let mut at = 0;
        while let Some(row) = self.next(inout at) {
            if self.of(row.name).same(name) {
                return Some(row);
            }
        }
        None
    }

    // Whether service `name` is there and in `state`.
    pub fn is(self, name: [Tryte], state: [Tryte]) -> bool {
        self.find(name).is_some_and(fn(r) self.of(r.state).same(state))
    }

    // Whether it is there and its file says it is on.
    pub fn is_on(self, name: [Tryte]) -> bool {
        self.find(name).is_some_and(fn(r) self.of(r.listed).same("on"))
    }
}

// Where a service's words are in the text.
#[derive(Copy, Clone)]
pub struct Row { pub name: Span, pub state: Span, pub listed: Span }
