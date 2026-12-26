// What logd's two threads share: the logs, each with its rules and the lines
// that wait, behind one lock. Neither thread makes a call of another server
// while it holds it, so neither waits long for it.

use queue::Origin;
use queue::Queue;
use room;
use rules;
use rules::Rules;
use trystd::process;
use trystd::sync::Condvar;
use trystd::sync::RawLock;
use trystd::time;

// logd's own log, always there: what it has to say goes in it, and its lines
// go to the console too.
const OWN: Word = 0;

// Trytes of a line of logd's own at most: what it says may hold a line of
// /etc/logd, which can be longer than a log's line or its whole queue.
const SAY_MAX: Word = 512;

// How writing a log has gone: the writer's, kept with the log.
#[derive(Copy, Clone)]
pub struct Trouble {
    // Lines not written, and not yet said in the log: some whenever the last
    // try failed.
    pub owed: Word,
    // Whether `current` is known to end with a whole line. Not when logd
    // starts, nor after a failure: a write stops at the end of a block, so a
    // full disk or the power going can leave part of a line.
    pub whole: bool,
}

struct Log { name: Vec[Tryte], rules: Rules, queue: Queue, trouble: Trouble }

impl Log {
    fn new(sink name: Vec[Tryte], rules: Rules) -> Log {
        Log { name: name, rules: rules, queue: Queue::new(), trouble: Trouble { owed: 0, whole: false } }
    }
}

struct State {
    logs: Vec[Log], // never shrinks, so an index is a log's for good
    // The log whose lines are looked for first: the one after the last
    // written, so that a busy one keeps no other waiting.
    next: Word,
    sweep: bool, // it is time to delete by age
    stop: bool,  // to end once every line is written
    defaults: Rules,
}

// What the writer does next: write the lines `next` put in its batch; delete
// by age; or end, as no line waits and none will.
pub enum Work { Lines(Job), Sweep, Stop }

// The log a batch is of.
pub struct Job { pub log: Word, pub name: Vec[Tryte], pub rules: Rules, pub trouble: Trouble }

static LOCK: RawLock = RawLock::new();
// Notified when a log that had nothing waiting has, for a sweep and to stop.
static WORK: Condvar = Condvar::new();
// `start` makes it, before there is a second thread; from then on `with` and
// `next` alone reach it, with LOCK held.
static mut STATE: Option[State] = None;

pub fn start(defaults: Rules) {
    let mut own = defaults;
    own.console = true;
    let mut logs: Vec[Log] = Vec::new();
    logs.push(Log::new(Vec::of("logd"), own));
    let state = State { logs: logs, next: OWN, sweep: false, stop: false, defaults: defaults };
    // SAFETY: there is one thread.
    unsafe { STATE = Some(state); }
}

// What `f` gives of the state, which is its alone meanwhile.
fn with[R, F: FnOnce(inout State) -> R](sink f: F) -> R {
    LOCK.lock();
    // SAFETY: LOCK is held.
    let got: R = unsafe { on(inout STATE, f) };
    LOCK.unlock();
    got
}

fn on[R, F: FnOnce(inout State) -> R](inout state: Option[State], sink f: F) -> R {
    match state {
        Some(s) => f(inout s),
        None => panic("logd: no state"),
    }
}

// This moment, for a line `process` wrote.
pub fn origin(process: Word) -> Origin {
    let (seconds, micros) = time::now_parts();
    Origin { seconds: seconds, millis: micros / 1000, process: process }
}

// The log called `name`, made if there is none: None if there is no memory
// for it.
pub fn log(name: [Tryte]) -> Option[Word] {
    with(fn(inout s) {
        if let Some(i) = s.logs[..].position(fn(l) l.name[..].same(name)) {
            return Some(i);
        }
        let mut own: Vec[Tryte] = Vec::new();
        if !room::grow(inout s.logs, 1) || !room::grow(inout own, name.len()) {
            return None;
        }
        own.append(name);
        s.logs.push(Log::new(own, s.defaults));
        Some(s.logs.len() - 1)
    })
}

// Set a log's rules to what an IO_LOGSET's `words` ask for.
pub fn set(log: Word, words: [Word; 4]) {
    let (name, defaults) = with(fn(inout s) (Vec::of(s.logs[log].name[..]), s.defaults));
    let mut rules = rules::asked(words, defaults, fn(key) {
        say(format("{}: log.{} is out of range: the default is used", name[..], key)[..]);
    });
    rules.console = rules.console || log == OWN;
    with(fn(inout s) { s.logs[log].rules = rules; });
}

// Have `add` put lines in a log's queue, and wake the writer for them.
pub fn queue[F: FnOnce(inout Queue)](log: Word, sink add: F) {
    let wake = with(fn(inout s) {
        let idle = s.logs[log].queue.is_empty();
        add(inout s.logs[log].queue);
        idle && !s.logs[log].queue.is_empty()
    });
    if wake {
        WORK.notify_one();
    }
}

// Say something of logd's own, after `logd: `, cut at SAY_MAX.
pub fn say(what: [Tryte]) {
    let mut line = Vec::of("logd: ");
    line.append(what);
    line.truncate(SAY_MAX);
    let origin = origin(process::id());
    queue(OWN, fn(inout q) q.push(origin, false, line[..]));
}

// Have the writer delete by age.
pub fn sweep() {
    with(fn(inout s) { s.sweep = true; });
    WORK.notify_one();
}

// Have the writer end logd once it has written every line.
pub fn stop() {
    with(fn(inout s) { s.stop = true; });
    WORK.notify_one();
}

// Wait for work. Lines are swapped into `batch`, which is empty, so the log
// has room again while they are written.
pub fn next(inout batch: Queue) -> Work {
    LOCK.lock();
    loop {
        // SAFETY: LOCK is held.
        if let Some(work) = unsafe { on(inout STATE, fn(inout s) s.work(inout batch)) } {
            LOCK.unlock();
            return work;
        }
        WORK.wait(LOCK);
    }
}

impl State {
    fn work(inout self, inout batch: Queue) -> Option[Work] {
        if self.sweep {
            self.sweep = false;
            return Some(Work::Sweep);
        }
        let n = self.logs.len();
        for k in 0..n {
            let i = (self.next + k) % n;
            if self.logs[i].queue.is_empty() {
                continue;
            }
            self.next = (i + 1) % n;
            swap(inout self.logs[i].queue, inout batch);
            return Some(Work::Lines(Job {
                log: i,
                name: Vec::of(self.logs[i].name[..]),
                rules: self.logs[i].rules,
                trouble: self.logs[i].trouble,
            }));
        }
        if self.stop { Some(Work::Stop) } else { None }
    }
}

// Keep how writing a log went, for the next time.
pub fn wrote(log: Word, trouble: Trouble) {
    with(fn(inout s) { s.logs[log].trouble = trouble; });
}

// The name and rules of log `i`, None past the last.
pub fn nth(i: Word) -> Option[(Vec[Tryte], Rules)] {
    with(fn(inout s) {
        if i < s.logs.len() { Some((Vec::of(s.logs[i].name[..]), s.logs[i].rules)) } else { None }
    })
}
