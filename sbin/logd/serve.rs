//! /dev/log's calls: a handle for each open, named once, whose writes are
//! made into lines and queued. Each call is answered at once, and nothing
//! here calls the file or the console server.

use crate::shared::{self, Shared};
use core::sync::atomic::{AtomicBool, Ordering};
use trylog::{Piece, Queue, Splitter};
use trynum::{DWord, Word};
use trystd::prelude::*;
use trystd::sys::{self, Received, Words, index, word};

/// Trytes of a write copied in at a time.
const PIECE: usize = 729;

/// Ticks between two looks for files past their age: an hour, as an idle
/// machine counts them.
const SWEEP: DWord = DWord::new(3_600_000_000);

/// SIGTERM came.
static STOP: AtomicBool = AtomicBool::new(false);

/// SIGTERM's handler. It may have cut in while this thread holds the lock,
/// so it does no more than have `receive` return, now or when next called.
pub fn stop(_: Word) {
    STOP.store(true, Ordering::SeqCst);
    sys::alarm_until(sys::ticks());
}

/// One open of /dev/log.
struct Handle {
    log: Option<usize>, // once it is named
    /// Its rules are set: once, for svcd sets them and then gives the
    /// descriptor to a service, which is not to change them.
    set: bool,
    lines: Splitter,
    /// The last process to write, for a line the closing ends.
    process: Word,
}

/// Answer calls for ever; `fs` is the file server, whose passed opens
/// alone are taken.
pub fn run(shared: &Shared, fs: Word) -> ! {
    let mut handles: Vec<Option<Handle>> = Vec::new();
    handles.resize_with(index::NHANDLE, || None);
    sys::alarm_until(sys::ticks() + SWEEP);
    let mut ending = false;
    loop {
        // After the alarm is set, here and below, so that one set over
        // `stop`'s is seen here.
        if !ending && STOP.load(Ordering::SeqCst) {
            ending = true;
            // Writes and opens from now on are refused, not taken and lost.
            for i in 0..handles.len() {
                close(shared, &mut handles, sys::len(i));
            }
            shared.stop();
        }
        match sys::receive() {
            // An old descriptor would name a new open's handle.
            Received::Call { from, words: [op, ..], .. } if ending && op == word::PASSED => {
                let _ = sys::reply(from, word::E_NOPROC);
            }
            Received::Call { from, words: [op, by, ..], .. } if op == word::PASSED => {
                let answer = if by == fs { open(&mut handles, from) } else { word::E_PERM };
                let _ = sys::reply(from, answer);
            }
            Received::Call { from, process, words: [op, handle, x, y] } => {
                let answer = match handle_at(&mut handles, handle) {
                    None => word::E_BADF,
                    Some(h) if op == word::IO_WRITE => write(shared, h, from, process, x, y),
                    Some(h) if op == word::IO_LOGNAME => name(shared, h, from, x, y),
                    Some(h) if op == word::IO_LOGSET => set(shared, h, from, x),
                    Some(_) if op == word::IO_READ => word::E_BADF, // write-only
                    Some(_) => word::E_INVAL,
                };
                let _ = sys::reply(from, answer);
            }
            Received::Notice { note, about } if note == word::NOTE_CLOSED => close(shared, &mut handles, about),
            // Not `stop`'s alarm: the lines go first, and init waits for them
            // only so long.
            Received::Notice { note, .. } if note == word::NOTE_ALARM && !STOP.load(Ordering::SeqCst) => {
                shared.sweep();
                sys::alarm_until(sys::ticks() + SWEEP);
            }
            Received::Notice { .. } => {}
        }
    }
}

fn handle_at(handles: &mut [Option<Handle>], handle: Word) -> Option<&mut Handle> {
    handles.get_mut(handle.to_usize()?)?.as_mut()
}

/// Give the caller a descriptor for a handle of its own.
fn open(handles: &mut [Option<Handle>], from: Word) -> Word {
    let Some(free) = handles.iter().position(Option::is_none) else {
        return word::E_MFILE;
    };
    let fd = sys::call(word::SYS_GIVE, &[from, sys::len(free)]);
    if fd >= Word::ZERO {
        handles[free] = Some(Handle { log: None, set: false, lines: Splitter::default(), process: Word::ZERO });
    }
    fd
}

/// IO_LOGNAME: the first call on a handle, and once.
fn name(shared: &Shared, h: &mut Handle, from: Word, at: Word, n: Word) -> Word {
    let mut name = [0u8; trylog::NAME_MAX];
    let Some(name) = n.to_usize().and_then(|n| name.get_mut(..n)) else {
        return word::E_INVAL;
    };
    if h.log.is_some() {
        return word::E_INVAL;
    }
    if sys::copy_in(from, at, name).is_err() {
        return word::E_FAULT;
    }
    match core::str::from_utf8(name) {
        Ok(text) if trylog::valid_name(name) => {
            h.log = shared.log(text);
            if h.log.is_some() { Word::ZERO } else { word::E_NOMEM }
        }
        _ => word::E_INVAL,
    }
}

/// IO_LOGSET: the rules of the log the handle names, once.
fn set(shared: &Shared, h: &mut Handle, from: Word, at: Word) -> Word {
    let (Some(log), false) = (h.log, h.set) else {
        return word::E_INVAL;
    };
    let mut rules: Words<{ index::LOG_RULES + 4 }> = Words::new();
    if sys::copy_in_words(from, at, index::LOG_RULES, &mut rules).is_err() {
        return word::E_FAULT;
    }
    let asked = [index::LR_SIZE, index::LR_KEEP, index::LR_AGE, index::LR_CONSOLE]
        .map(|k| Some(rules.word(k)).filter(|&w| w != word::LOG_DEFAULT));
    shared.set(log, asked);
    h.set = true;
    Word::ZERO
}

/// IO_WRITE: how many trytes were taken, all of them unless the buffer
/// runs out of the caller's memory.
fn write(shared: &Shared, h: &mut Handle, from: Word, process: Word, at: Word, n: Word) -> Word {
    let (Some(log), Some(n)) = (h.log, n.to_usize()) else {
        return word::E_INVAL;
    };
    h.process = process;
    let mut piece = [0u8; PIECE];
    let mut done = 0;
    while done < n {
        let part = &mut piece[..(n - done).min(PIECE)];
        if sys::copy_in(from, at + sys::len(done), part).is_err() {
            return if done == 0 { word::E_FAULT } else { sys::len(done) };
        }
        let origin = shared::origin(process);
        shared.queue(log, |q| h.lines.push(part, &mut |p| put(q, origin, p)));
        done += part.len();
    }
    sys::len(n)
}

fn put(q: &mut Queue, origin: trylog::Origin, piece: Piece) {
    match piece {
        Piece::Line { text, continues } => q.push(origin, continues, text),
        Piece::Lost => q.drop_line(),
    }
}

/// No descriptor names `handle` any more: its unfinished line is one now.
fn close(shared: &Shared, handles: &mut [Option<Handle>], handle: Word) {
    let Some(mut h) = handle.to_usize().and_then(|i| handles.get_mut(i)?.take()) else {
        return;
    };
    if let Some(log) = h.log {
        let origin = shared::origin(h.process);
        shared.queue(log, |q| h.lines.finish(&mut |p| put(q, origin, p)));
    }
}
