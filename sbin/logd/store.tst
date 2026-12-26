// The writer thread: queued lines into /var/log/NAME/current, and the only
// code that makes, renames or deletes a file there.

use layout::E_BUSY;
use layout::E_EXIST;
use layout::E_NOENT;
use layout::SIGTERM;
use lines::LINE_MAX;
use queue::Line;
use queue::Queue;
use room;
use rotate;
use rules::Rules;
use shared;
use shared::Job;
use shared::Trouble;
use shared::Work;
use stamp;
use trystd::error;
use trystd::fs;
use trystd::fs::Dir;
use trystd::fs::File;
use trystd::io;
use trystd::process;
use trystd::signal;
use trystd::time;

// Trytes of stamped lines put together before they are written.
const CHUNK: Word = 2187;

const FILE_MODE: Word = 416; // 0o640, for root and its group to read
const DIR_MODE: Word = 493; // 0o755

// Write what `shared` has, until it says to stop.
pub fn run() {
    let mut batch = Queue::new();
    // Taken once, for the most it holds: a chunk not yet full and a line.
    let mut text: Vec[Tryte] = Vec::new();
    text.try_reserve(CHUNK + LINE_MAX + stamp::STAMP_MAX);
    loop {
        match shared::next(inout batch) {
            Work::Sweep => sweep_all(),
            Work::Stop => end(),
            Work::Lines(job) => {
                if job.rules.console {
                    to_console(batch, inout text);
                }
                shared::wrote(job.log, store(job, batch, inout text));
                batch.clear();
            }
        }
    }
}

// End logd by the signal that asked for it: init starts a program again that
// was killed, and not one that exited. The first thread blocks it while it is
// in the handler, so it is let in here.
fn end() {
    signal::end_by(SIGTERM);
    process::exit(1); // not reached
}

// The lines as they were written, with no stamp.
fn to_console(batch: Queue, inout text: Vec[Tryte]) {
    for i in 0..batch.len() {
        text.truncate(0);
        text.append(batch.line(i).text);
        text.push('\n');
        let _ = io::write_all(io::STDERR, text[..]);
    }
}

// Write a batch to its log, and how that went. What could not be written is
// owed: a line says how many, before the first that is written again.
fn store(job: Job, batch: Queue, inout text: Vec[Tryte]) -> Trouble {
    text.truncate(0);
    let owed = job.trouble.owed;
    let mut trouble = job.trouble;
    trouble.owed += batch.len() + batch.dropped();
    let written = write_batch(job, batch, inout trouble, inout text);
    trouble.whole = written.is_ok();
    if let Err(e) = written {
        if owed == 0 {
            shared::say(format("{}: {}: its lines are dropped until it can be written", job.name[..], why(e)[..])[..]);
        }
    }
    trouble
}

fn write_batch(job: Job, batch: Queue, inout trouble: Trouble, inout text: Vec[Tryte]) -> Result[(), Word] {
    let mut current = Current::open(job)?;
    current.gap(job.trouble.owed, inout trouble, inout text)?;
    for i in 0..batch.len() {
        current.line(batch.line(i), inout trouble, inout text)?;
    }
    current.gap(batch.dropped(), inout trouble, inout text)?;
    current.flush(inout trouble, inout text)
}

// What error `code` is, in words.
fn why(code: Word) -> String {
    let mut s = String::new();
    error::say(inout s, code);
    s
}

// A log's `current`, open. The lines on their way into it are in `text`, and
// `trouble` counts those owed: `store`'s, which outlive it.
struct Current {
    dir: String,
    rules: Rules,
    // Lines the first line of `text` stands for besides itself: it says how
    // many are missing.
    missing: Word,
    file: File,
    size: Word,
}

impl Current {
    fn open(job: Job) -> Result[Current, Word] {
        let dir = dir_of(job.name[..]);
        let (file, held) = open_current(dir[..])?;
        let mut size = held;
        if !job.trouble.whole && size > 0 {
            let mut last: [Tryte; 1] = [0];
            let end = fs::open(within(dir[..], "current")[..])?;
            io::seek_back(end.fd(), 1)?;
            io::read(end.fd(), inout last[..])?;
            if last[0] != '\n' {
                io::write_all(file.fd(), "\n")?;
                size += 1;
            }
        }
        Ok(Current { dir: dir, rules: job.rules, missing: 0, file: file, size: size })
    }

    // Say that `n` lines are missing here, if any are.
    fn gap(inout self, n: Word, inout trouble: Trouble, inout text: Vec[Tryte]) -> Result[(), Word] {
        if n == 0 {
            return Ok(());
        }
        // First in `text`, where `missing` is counted, and written with the
        // lines after it: alone it might fit on a full disk, each time.
        self.flush(inout trouble, inout text)?;
        self.missing = n - 1;
        let said = format("logd: {} lines dropped", n);
        let origin = shared::origin(process::id());
        self.line(Line { origin: origin, continues: false, text: said[..] }, inout trouble, inout text)
    }

    // Add a line, rotating first if it would take the file past its size.
    fn line(inout self, line: Line, inout trouble: Trouble, inout text: Vec[Tryte]) -> Result[(), Word] {
        let start = text.len();
        stamp::stamp(inout text, line);
        if rotate::due(self.size + start, text.len() - start, self.rules.size) {
            self.write(start, inout trouble, inout text)?;
            self.rotate()?;
        }
        if text.len() >= CHUNK { self.flush(inout trouble, inout text) } else { Ok(()) }
    }

    fn flush(inout self, inout trouble: Trouble, inout text: Vec[Tryte]) -> Result[(), Word] {
        self.write(text.len(), inout trouble, inout text)
    }

    // Write the first `n` trytes of `text`, and take what went in off it.
    // Each newline that did is a line no longer owed: a write ends at the end
    // of a block, and the next may fail.
    fn write(inout self, n: Word, inout trouble: Trouble, inout text: Vec[Tryte]) -> Result[(), Word] {
        let mut left = n;
        while left > 0 {
            let done = io::write_some(self.file.fd(), text[..left])?;
            for t in text[..done] {
                if t == '\n' {
                    trouble.owed -= 1 + self.missing;
                    self.missing = 0;
                }
            }
            self.size += done;
            room::drop_front(inout text, done);
            left -= done;
        }
        Ok(())
    }

    // `current` becomes `1`, every number before it one higher, and a new
    // `current` is begun.
    fn rotate(inout self) -> Result[(), Word] {
        let mut n = rotate::first_free(rotated(self.dir[..])?[..]);
        while n > 1 {
            fs::rename(numbered(self.dir[..], n - 1)[..], numbered(self.dir[..], n)[..])?;
            n -= 1;
        }
        fs::rename(within(self.dir[..], "current")[..], numbered(self.dir[..], 1)[..])?;
        sweep(self.dir[..], self.rules);
        let (file, size) = open_current(self.dir[..])?;
        self.file = file;
        self.size = size;
        Ok(())
    }
}

fn dir_of(name: [Tryte]) -> String { within("/var/log", name) }

fn within(dir: [Tryte], name: [Tryte]) -> String { format("{}/{}", dir, name) }

fn numbered(dir: [Tryte], n: Word) -> String { format("{}/{}", dir, n) }

// `current` in `dir`, open to append to, and its size. It and the directories
// are made if they are not there.
fn open_current(dir: [Tryte]) -> Result[(File, Word), Word] {
    let path = within(dir, "current");
    let file = match fs::append_as(path[..], FILE_MODE) {
        Err(E_NOENT) => {
            make_dir("/var")?;
            make_dir("/var/log")?;
            make_dir(dir)?;
            fs::append_as(path[..], FILE_MODE)?
        }
        other => other?,
    };
    let size = fs::stat(path[..])?.size;
    Ok((file, size))
}

// Make `dir`, if it is not there.
fn make_dir(dir: [Tryte]) -> Result[(), Word] {
    match fs::make_dir_as(dir, DIR_MODE) {
        Err(E_EXIST) => Ok(()),
        other => other,
    }
}

// The numbers of the rotated files in a log's directory.
fn rotated(dir: [Tryte]) -> Result[Vec[Word], Word] {
    let mut all: Vec[Word] = Vec::new();
    let mut names = Dir::open(dir)?;
    let mut name = String::new();
    while names.next(inout name)? {
        if let Some(n) = rotate::number_of(name[..]) {
            all.push(n);
        }
    }
    Ok(all)
}

// Delete the rotated files in `dir` that are past their count or their age.
// That one cannot be is no reason to keep the others, or to stop writing.
// Only the first is said: in logd's own log a line for each could fill
// `current`, and so bring on the next sweep.
fn sweep(dir: [Tryte], rules: Rules) {
    let now = time::now();
    let all = match rotated(dir) {
        Ok(all) => all,
        Err(E_NOENT) => return, // not written yet
        Err(e) => {
            shared::say(format("{}: {}", dir, why(e)[..])[..]);
            return;
        }
    };
    let mut said = false;
    for n in all[..] {
        let path = numbered(dir, n);
        if let Err(e) = delete_expired(path[..], n, now, rules) {
            if !said {
                shared::say(format("{}: {}", path[..], why(e)[..])[..]);
            }
            said = true;
        }
    }
}

// Delete the file `path`, number `n`, if it is time. One that someone reads
// (E_BUSY) stays until the next time, and what is no file is not logd's.
fn delete_expired(path: [Tryte], n: Word, now: Word, rules: Rules) -> Result[(), Word] {
    let about = fs::stat(path)?;
    if !about.is_file() || !rotate::expired(n, about.mtime.secs, now, rules.keep, rules.age) {
        return Ok(());
    }
    match fs::remove(path) {
        Err(E_BUSY) => Ok(()),
        other => other,
    }
}

// Delete by age in every log that has a limit.
fn sweep_all() {
    let mut i = 0;
    while let Some(log) = shared::nth(i) {
        let (name, rules) = log;
        if rules.age > 0 {
            sweep(dir_of(name[..])[..], rules);
        }
        i += 1;
    }
}
