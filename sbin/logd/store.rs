//! The writer thread: queued lines into /var/log/NAME/current, and the
//! only code that makes, renames or deletes a file there.

use crate::shared::{Shared, Work, origin};
use trylog::{LINE_MAX, Line as Waiting, Moment, Queue, Rules};
use trynum::Word;
use trystd::fs::{DirBuilder, File, OpenOptions};
use trystd::prelude::*;
use trystd::process;
use trystd::time::{SystemTime, Utc};

const ROOT: &str = "/var/log";

/// Trytes of stamped lines put together before they are written.
const CHUNK: usize = 2187;

/// What a line's stamp and newline take at most.
const STAMP_MAX: usize = 64;

/// How writing a log has gone.
#[derive(Clone, Default)]
struct Trouble {
    /// The last try failed, and that has been said.
    failing: bool,
    /// Lines not written, and not yet said in the log.
    owed: usize,
    /// Whether `current` is known to end with a whole line. Not when logd
    /// starts, nor after a failure: a write stops at the end of a block, so
    /// a full disk or the power going can leave part of a line.
    whole: bool,
}

/// Write what `shared` has, for ever.
pub fn run(shared: &Shared) {
    let mut batch = Queue::new();
    let mut troubles: Vec<Trouble> = Vec::new();
    // Taken once: writing a line needs no more of the heap for its text.
    let mut text: Vec<u8> = Vec::with_capacity(CHUNK + LINE_MAX + STAMP_MAX);
    loop {
        match shared.next(&mut batch) {
            Work::Sweep => sweep_all(shared),
            Work::Lines { log, name, rules } => {
                if troubles.len() <= log {
                    troubles.resize(log + 1, Trouble::default());
                }
                if rules.console {
                    to_console(&batch, &mut text);
                }
                store(shared, &mut troubles[log], &name, &rules, &batch, &mut text);
                batch.clear();
            }
        }
    }
}

/// The lines as they were written, with no stamp.
fn to_console(batch: &Queue, text: &mut Vec<u8>) {
    let mut out = io::stderr();
    for line in batch.lines() {
        text.clear();
        text.extend_from_slice(line.text);
        text.push(b'\n');
        let _ = out.write_all(text);
    }
}

/// Write a batch to its log. What could not be written is owed: a line
/// says how many, before the first that is written again.
fn store(shared: &Shared, trouble: &mut Trouble, name: &str, rules: &Rules, batch: &Queue, text: &mut Vec<u8>) {
    text.clear();
    let owed = trouble.owed;
    trouble.owed += batch.len() + batch.dropped();
    let written = Current::open(name, rules, trouble, text).and_then(|mut current| {
        current.gap(owed)?;
        for line in batch.lines() {
            current.line(&line, 1)?;
        }
        current.gap(batch.dropped())?;
        current.flush()
    });
    match written {
        Ok(()) => *trouble = Trouble { whole: true, ..Trouble::default() },
        Err(e) => {
            if !trouble.failing {
                shared.say(&[name, ": ", e.description(), ": its lines are dropped until it can be written"]);
            }
            trouble.failing = true;
            trouble.whole = false;
        }
    }
}

/// A log's `current`, open, and the lines on their way into it.
struct Current<'a> {
    dir: String,
    rules: &'a Rules,
    trouble: &'a mut Trouble,
    text: &'a mut Vec<u8>,
    /// Lines `text` stands for: those it holds, and those a gap counts.
    lines: usize,
    file: Option<File>,
    size: Word,
}

impl<'a> Current<'a> {
    fn open(name: &str, rules: &'a Rules, trouble: &'a mut Trouble, text: &'a mut Vec<u8>) -> io::Result<Current<'a>> {
        let dir = [ROOT, "/", name].concat();
        let mut current = Current { dir, rules, trouble, text, lines: 0, file: None, size: Word::ZERO };
        current.reopen()?;
        if !current.trouble.whole && current.size > Word::ZERO {
            let mut last = [0u8];
            let mut file = File::open(current.path("current"))?;
            file.seek(io::SeekFrom::End(-1))?;
            file.read_exact(&mut last)?;
            if last != *b"\n" {
                current.text.push(b'\n');
            }
        }
        Ok(current)
    }

    fn path(&self, file: &str) -> String {
        [&self.dir, "/", file].concat()
    }

    fn reopen(&mut self) -> io::Result<()> {
        let path = self.path("current");
        let mut how = OpenOptions::new();
        how.append(true).create(true).mode(Word::new(0o640));
        let file = match how.open(&path) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                for dir in ["/var", ROOT, &self.dir] {
                    match DirBuilder::new().mode(Word::new(0o755)).create(dir) {
                        Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e),
                        _ => {}
                    }
                }
                how.open(&path)?
            }
            other => other?,
        };
        self.file = Some(file);
        self.size = fs::metadata(&path)?.len();
        Ok(())
    }

    /// Say that `n` lines are missing here, if any are.
    fn gap(&mut self, n: usize) -> io::Result<()> {
        if n == 0 {
            return Ok(());
        }
        let mut said = Line::new();
        say!(said; "logd: ", n, " lines dropped");
        self.line(&Waiting { origin: origin(process::id()), continues: false, text: said.as_bytes() }, n)
    }

    /// Add a line, which stands for `worth` of those owed, rotating first
    /// if it would take the file past its size.
    fn line(&mut self, line: &Waiting, worth: usize) -> io::Result<()> {
        let start = self.text.len();
        let when = Utc::from_unix(line.origin.seconds);
        let at = Moment {
            year: when.year(),
            month: when.month(),
            day: when.day(),
            hour: when.hour(),
            minute: when.minute(),
            second: when.second(),
            millis: line.origin.millis,
        };
        let text = &mut *self.text;
        trylog::write_stamped(&at, line.origin.process, line.continues, line.text, &mut |p: &[u8]| text.extend_from_slice(p));
        let more = trystd::sys::len(self.text.len() - start);
        if trylog::due(self.size + trystd::sys::len(start), more, self.rules.size) {
            let line = self.text.split_off(start);
            self.flush()?;
            self.rotate()?;
            self.text.extend_from_slice(&line);
        }
        self.lines += worth;
        if self.text.len() >= CHUNK { self.flush() } else { Ok(()) }
    }

    fn flush(&mut self) -> io::Result<()> {
        if let Some(file) = &mut self.file {
            file.write_all(self.text)?;
        }
        self.size = self.size + trystd::sys::len(self.text.len());
        self.trouble.owed -= self.lines;
        self.lines = 0;
        self.text.clear();
        Ok(())
    }

    /// `current` becomes `1`, every number before it one higher, and a new
    /// `current` is begun.
    fn rotate(&mut self) -> io::Result<()> {
        self.file = None;
        let have: Vec<Word> = rotated(&self.dir)?.iter().map(|f| f.0).collect();
        for n in trylog::to_shift(&have) {
            fs::rename(self.path(&decimal(n)), self.path(&decimal(n + Word::ONE)))?;
        }
        fs::rename(self.path("current"), self.path("1"))?;
        sweep(&self.dir, self.rules)?;
        self.reopen()
    }
}

fn decimal(n: Word) -> String {
    let mut s = String::new();
    n.write_decimal(&mut |p: &[u8]| s.push_str(core::str::from_utf8(p).unwrap_or_default()));
    s
}

/// The rotated files of a log's directory: each one's number and path.
fn rotated(dir: &str) -> io::Result<Vec<(Word, Vec<u8>)>> {
    let mut all = Vec::new();
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        if let Some(n) = trylog::number_of(entry.file_name()) {
            all.push((n, Vec::from(entry.path())));
        }
    }
    Ok(all)
}

/// Delete the rotated files that are past their count or their age. One
/// that someone reads (E_BUSY) stays until the next time.
fn sweep(dir: &str, rules: &Rules) -> io::Result<()> {
    let now = SystemTime::now().unix_seconds();
    for (n, path) in rotated(dir)? {
        let modified = fs::metadata(&path)?.modified()?.unix_seconds();
        if trylog::expired(n, modified, now, rules.keep, rules.age) {
            match fs::remove_file(&path) {
                Err(e) if e.kind() != io::ErrorKind::ResourceBusy => return Err(e),
                _ => {}
            }
        }
    }
    Ok(())
}

/// Delete by age in every log that has a limit.
fn sweep_all(shared: &Shared) {
    for (name, rules) in shared.all() {
        if rules.age == Word::ZERO {
            continue;
        }
        match sweep(&[ROOT, "/", &name].concat(), &rules) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => shared.say(&[&name, ": ", e.description()]),
            _ => {}
        }
    }
}
