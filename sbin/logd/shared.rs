//! What logd's two threads share: the logs, each with its rules and the
//! lines that wait, behind one lock. Neither thread makes a call of
//! another server while it holds it, so neither waits long for it.

use trylog::{Origin, Queue, Rules};
use trynum::Word;
use trystd::prelude::*;
use trystd::process;
use trystd::sync::{Condvar, Mutex, MutexGuard, PoisonError};
use trystd::time::SystemTime;

/// logd's own log, always there: what it has to say goes in it, and its
/// lines go to the console too.
pub const OWN: usize = 0;

/// How writing a log has gone: the writer's, kept with the log.
#[derive(Clone, Copy, Default)]
pub struct Trouble {
    /// Lines not written, and not yet said in the log: some whenever the
    /// last try failed.
    pub owed: usize,
    /// Whether `current` is known to end with a whole line. Not when logd
    /// starts, nor after a failure: a write stops at the end of a block, so
    /// a full disk or the power going can leave part of a line.
    pub whole: bool,
}

struct Log {
    name: String,
    rules: Rules,
    queue: Queue,
    trouble: Trouble,
}

struct State {
    logs: Vec<Log>, // never shrinks, so an index is a log's for good
    /// The log whose lines are looked for first: the one after the last
    /// written, so that a busy one keeps no other waiting.
    next: usize,
    /// Whether it is time to delete by age.
    sweep: bool,
    /// Whether to end once every line is written.
    stop: bool,
}

pub struct Shared {
    state: Mutex<State>,
    /// Notified when a log that had nothing waiting has, and for a sweep.
    work: Condvar,
    defaults: Rules,
}

/// What the writer does next.
pub enum Work {
    /// Write the lines `next` put in its batch.
    Lines { log: usize, name: String, rules: Rules, trouble: Trouble },
    Sweep,
    /// No line waits, and none will: end.
    Stop,
}

/// This moment, for a line `process` wrote.
pub fn origin(process: Word) -> Origin {
    let now = SystemTime::now();
    Origin { seconds: now.unix_seconds(), millis: now.subsec_nanos() / Word::new(1_000_000), process }
}

impl Shared {
    pub fn new(defaults: Rules) -> Shared {
        let own = Log { name: String::from(trylog::OWN), rules: Rules { console: true, ..defaults }, queue: Queue::default(), trouble: Trouble::default() };
        let state = State { logs: Vec::from([own]), next: OWN, sweep: false, stop: false };
        Shared { state: Mutex::new(state), work: Condvar::new(), defaults }
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The log called `name`, made if there is none: None if there is no
    /// memory for it.
    pub fn log(&self, name: &str) -> Option<usize> {
        let mut state = self.lock();
        if let Some(i) = state.logs.iter().position(|l| l.name == name) {
            return Some(i);
        }
        let mut own = Vec::new();
        if !trylog::grow(&mut state.logs, 1) || !trylog::grow(&mut own, name.len()) {
            return None;
        }
        own.extend_from_slice(name.as_bytes());
        let name = String::from_utf8(own).ok()?;
        state.logs.push(Log { name, rules: self.defaults, queue: Queue::default(), trouble: Trouble::default() });
        Some(state.logs.len() - 1)
    }

    /// Set a log's rules to what `asked` says, None for a default.
    pub fn set(&self, log: usize, asked: [Option<Word>; 4]) {
        let mut bad = [None; 4];
        let mut n = 0;
        let mut rules = trylog::asked(asked, &self.defaults, |key| {
            bad[n] = Some(key);
            n += 1;
        });
        rules.console |= log == OWN;
        let mut state = self.lock();
        state.logs[log].rules = rules;
        let name = state.logs[log].name.clone();
        drop(state);
        for key in bad.into_iter().flatten() {
            self.say(&[&name, ": log.", key, " is out of range: the default is used"]);
        }
    }

    /// Have `add` put lines in a log's queue, and wake the writer for them.
    pub fn queue<F: FnOnce(&mut Queue)>(&self, log: usize, add: F) {
        let mut state = self.lock();
        let queue = &mut state.logs[log].queue;
        let idle = queue.is_empty();
        add(queue);
        let wake = idle && !queue.is_empty();
        drop(state);
        if wake {
            self.work.notify_one();
        }
    }

    /// Say something of logd's own, `logd: ` and the parts.
    pub fn say(&self, parts: &[&str]) {
        let mut line = Line::new();
        line.str("logd: ");
        parts.iter().for_each(|p| {
            line.str(p);
        });
        self.queue(OWN, |q| q.push(origin(process::id()), false, line.as_bytes()));
    }

    /// Have the writer delete by age.
    pub fn sweep(&self) {
        self.lock().sweep = true;
        self.work.notify_one();
    }

    /// Have the writer end logd once it has written every line.
    pub fn stop(&self) {
        self.lock().stop = true;
        self.work.notify_one();
    }

    /// Wait for work. Lines are swapped into `batch`, which is empty, so
    /// the log has room again while they are written.
    pub fn next(&self, batch: &mut Queue) -> Work {
        let mut state = self.lock();
        loop {
            if state.sweep {
                state.sweep = false;
                return Work::Sweep;
            }
            let n = state.logs.len();
            let first = state.next;
            if let Some(i) = (0..n).map(|k| (first + k) % n).find(|&i| !state.logs[i].queue.is_empty()) {
                state.next = (i + 1) % n;
                let log = &mut state.logs[i];
                core::mem::swap(&mut log.queue, batch);
                return Work::Lines { log: i, name: log.name.clone(), rules: log.rules, trouble: log.trouble };
            }
            if state.stop {
                return Work::Stop;
            }
            state = self.work.wait(state).unwrap_or_else(PoisonError::into_inner);
        }
    }

    /// Keep how writing a log went, for the next time.
    pub fn wrote(&self, log: usize, trouble: Trouble) {
        self.lock().logs[log].trouble = trouble;
    }

    /// The name and rules of log `i`, None past the last.
    pub fn nth(&self, i: usize) -> Option<(String, Rules)> {
        self.lock().logs.get(i).map(|l| (l.name.clone(), l.rules))
    }
}
