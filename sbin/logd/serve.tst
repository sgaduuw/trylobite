// /dev/log's calls: a handle for each open, named once, whose writes are made
// into lines and queued. Each call is answered at once, and nothing here
// calls the file or the console server.

use layout::E_BADF;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_MFILE;
use layout::E_NOMEM;
use layout::E_NOPROC;
use layout::E_PERM;
use layout::IO_LOGNAME;
use layout::IO_LOGSET;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::LOG_NAME_MAX;
use layout::NHANDLE;
use layout::NOTE_ALARM;
use layout::NOTE_CLOSED;
use layout::PASSED;
use lines::Piece;
use lines::Splitter;
use queue::Origin;
use queue::Queue;
use shared;
use trystd::device;
use trystd::ipc;
use trystd::ipc::Received;
use trystd::log;
use trystd::time;

// Trytes of a write copied in at a time.
const PIECE: Word = 729;

// Ticks between two looks for files past their age: an hour, as an idle
// machine counts them.
const SWEEP: DWord = 3600000000;

// One open of /dev/log.
struct Handle {
    log: Option[Word], // once it is named
    // Its rules are set: once, for svcd sets them and then gives the
    // descriptor to a service, which is not to change them.
    set: bool,
    lines: Splitter,
    process: Word, // the last to write, for a line the closing ends
}

// SIGTERM has come: the signal's handler sets it (main.tst).
pub static ENDING: AtomicWord = AtomicWord::new(0);

fn told() -> bool { ENDING.load(Order::Acquire) != 0 }

// Answer calls for ever; `fs` is the file server, whose passed opens alone
// are taken.
pub fn run(fs: Word) {
    let mut handles: Vec[Option[Handle]] = Vec::new();
    for _ in 0..NHANDLE {
        handles.push(None);
    }
    ipc::alarm_until(time::ticks() + SWEEP);
    let mut ending = false;
    loop {
        // After the alarm is set, here and below, so that one set over the
        // signal's is seen here.
        if !ending && told() {
            ending = true;
            // Writes and opens from now on are refused, not taken and lost.
            for i in 0..NHANDLE {
                close(inout handles[i]);
            }
            shared::stop();
        }
        match ipc::receive() {
            Received::Call(who, process, words) => {
                let answer = if words[0] != PASSED {
                    if words[1] < 0 || words[1] >= NHANDLE {
                        E_BADF
                    } else {
                        call(inout handles[words[1]], who, process, words)
                    }
                } else if ending {
                    E_NOPROC // an old descriptor would name a new open's handle
                } else if words[1] == fs {
                    open(inout handles, who)
                } else {
                    E_PERM
                };
                ipc::reply(who, answer);
            }
            Received::Notice(NOTE_CLOSED, handle) => close(inout handles[handle]),
            // Not the signal's alarm: the lines go first, and init waits for
            // them only so long.
            Received::Notice(NOTE_ALARM, _) => {
                if !told() {
                    shared::sweep();
                    ipc::alarm_until(time::ticks() + SWEEP);
                }
            }
            Received::Notice(_, _) => {}
        }
    }
}

// Give the caller a descriptor for a handle of its own.
fn open(inout handles: Vec[Option[Handle]], who: Word) -> Word {
    let free = match handles[..].position(fn(h) h.is_none()) {
        Some(i) => i,
        None => return E_MFILE,
    };
    let fd = device::give(who, free);
    if fd >= 0 {
        handles[free] = Some(Handle { log: None, set: false, lines: Splitter::new(), process: 0 });
    }
    fd
}

// Answer a call on a handle.
fn call(inout handle: Option[Handle], who: Word, process: Word, words: [Word; 4]) -> Word {
    match handle {
        Some(h) => h.call(who, process, words),
        None => E_BADF,
    }
}

// No descriptor names the handle any more: its unfinished line is one now.
fn close(inout handle: Option[Handle]) {
    match handle {
        Some(h) => h.finish(),
        None => {}
    }
    handle = None;
}

fn put(inout q: Queue, origin: Origin, piece: Piece) {
    if piece.lost {
        q.drop_line();
    } else {
        q.push(origin, piece.continues, piece.text);
    }
}

impl Handle {
    // Its last line, if it has begun one, is whole.
    fn finish(inout self) {
        if let Some(log) = self.log {
            let origin = shared::origin(self.process);
            shared::queue(log, fn(inout q) self.lines.finish(fn(p) put(inout q, origin, p)));
        }
    }

    // The answer to a call on it.
    fn call(inout self, who: Word, process: Word, words: [Word; 4]) -> Word {
        match words[0] {
            IO_WRITE => self.write(who, process, words[2], words[3]),
            IO_LOGNAME => self.name(who, words[2], words[3]),
            IO_LOGSET => self.rules(who, words[2]),
            IO_READ => E_BADF, // write-only
            _ => E_INVAL,
        }
    }

    // IO_LOGNAME: the first call on a handle, and once.
    fn name(inout self, who: Word, at: Word, n: Word) -> Word {
        if self.log.is_some() || n < 1 || n > LOG_NAME_MAX {
            return E_INVAL;
        }
        let mut name: [Tryte; LOG_NAME_MAX] = [0; LOG_NAME_MAX];
        if ipc::copy_in(who, at, inout name[..n]).is_err() {
            return E_FAULT;
        }
        if !log::valid_name(name[..n]) {
            return E_INVAL;
        }
        self.log = shared::log(name[..n]);
        if self.log.is_some() { 0 } else { E_NOMEM }
    }

    // IO_LOGSET: the rules of the log the handle names, once.
    fn rules(inout self, who: Word, at: Word) -> Word {
        let log = match self.log {
            Some(i) => i,
            None => return E_INVAL,
        };
        if self.set {
            return E_INVAL;
        }
        let mut asked: [Word; 4] = [0; 4];
        if ipc::copy_in_words(who, at, inout asked[..]).is_err() {
            return E_FAULT;
        }
        shared::set(log, asked);
        self.set = true;
        0
    }

    // IO_WRITE: how many trytes were taken, all of them unless the buffer
    // runs out of the caller's memory.
    fn write(inout self, who: Word, process: Word, at: Word, n: Word) -> Word {
        let log = match self.log {
            Some(i) => i,
            None => return E_INVAL,
        };
        if n < 0 {
            return E_INVAL;
        }
        self.process = process;
        let mut piece: [Tryte; PIECE] = [0; PIECE];
        let mut done = 0;
        while done < n {
            let part = (n - done).min(PIECE);
            if ipc::copy_in(who, at + done, inout piece[..part]).is_err() {
                return if done == 0 { E_FAULT } else { done };
            }
            let origin = shared::origin(process);
            shared::queue(log, fn(inout q) {
                self.lines.push(piece[..part], fn(p) put(inout q, origin, p));
            });
            done += part;
        }
        n
    }
}
