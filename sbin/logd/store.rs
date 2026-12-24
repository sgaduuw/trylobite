//! The writer thread: queued lines into /var/log/NAME/current, and the
//! only code that makes, renames or deletes a file there.

use crate::shared::{Shared, Trouble, Work, origin};
use trylog::{LINE_MAX, Line as Waiting, Moment, Queue, Rules};
use trynum::Word;
use trystd::fs::{DirBuilder, File, OpenOptions};
use trystd::prelude::*;
use trystd::process;
use trystd::signal::{self, Handler, SigSet};
use trystd::sys::word::SIGTERM;
use trystd::time::{SystemTime, Utc};

const ROOT: &str = "/var/log";

/// Trytes of stamped lines put together before they are written.
const CHUNK: usize = 2187;

/// What a line's stamp and newline take at most.
const STAMP_MAX: usize = 64;

/// Write what `shared` has, for ever.
pub fn run(shared: &Shared) {
    let mut batch = Queue::default();
    // Taken once, for the most it holds: a chunk not yet full and a line.
    let mut text: Vec<u8> = Vec::with_capacity(CHUNK + LINE_MAX + STAMP_MAX);
    loop {
        match shared.next(&mut batch) {
            Work::Sweep => sweep_all(shared),
            Work::Stop => end(),
            Work::Lines { log, name, rules, mut trouble } => {
                if rules.console {
                    to_console(&batch, &mut text);
                }
                store(shared, &mut trouble, &name, &rules, &batch, &mut text);
                shared.wrote(log, trouble);
                batch.clear();
            }
        }
    }
}

/// End logd by the signal that asked for it: init starts a program again
/// that was killed, and not one that exited. Let in here, since the other
/// thread blocks it while it is in the handler.
fn end() -> ! {
    let _ = signal::signal(SIGTERM, Handler::Default);
    let _ = signal::unblock(SigSet::empty().with(SIGTERM));
    let _ = signal::raise(SIGTERM);
    process::exit(Word::ONE) // not reached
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
    let written = Current::open(shared, name, rules, trouble, text).and_then(|mut current| {
        current.gap(owed)?;
        for line in batch.lines() {
            current.line(&line)?;
        }
        current.gap(batch.dropped())?;
        current.flush()
    });
    trouble.whole = written.is_ok();
    if let Err(e) = written
        && owed == 0
    {
        shared.say(&[name, ": ", e.description(), ": its lines are dropped until it can be written"]);
    }
}

/// A log's `current`, open, and the lines on their way into it.
struct Current<'a> {
    shared: &'a Shared,
    name: &'a str,
    dir: String,
    rules: &'a Rules,
    trouble: &'a mut Trouble,
    text: &'a mut Vec<u8>,
    /// Lines the first line of `text` stands for besides itself: it says
    /// how many are missing.
    missing: usize,
    file: File,
    size: Word,
}

impl<'a> Current<'a> {
    fn open(
        shared: &'a Shared,
        name: &'a str,
        rules: &'a Rules,
        trouble: &'a mut Trouble,
        text: &'a mut Vec<u8>,
    ) -> io::Result<Current<'a>> {
        let dir = [ROOT, "/", name].concat();
        let (mut file, mut size) = open_current(&dir)?;
        if !trouble.whole && size > Word::ZERO {
            let mut last = [0u8];
            let mut end = File::open([&dir, "/current"].concat())?;
            end.seek(io::SeekFrom::End(-1))?;
            end.read_exact(&mut last)?;
            if last != *b"\n" {
                file.write_all(b"\n")?;
                size += Word::ONE;
            }
        }
        Ok(Current { shared, name, dir, rules, trouble, text, missing: 0, file, size })
    }

    fn path(&self, file: &str) -> String {
        [&self.dir, "/", file].concat()
    }

    /// Say that `n` lines are missing here, if any are.
    fn gap(&mut self, n: usize) -> io::Result<()> {
        if n == 0 {
            return Ok(());
        }
        let mut said = Line::new();
        say!(said; "logd: ", n, " lines dropped");
        // First in `text`, where `missing` is counted, and written with the
        // lines after it: alone it might fit on a full disk, each time.
        self.flush()?;
        self.missing = n - 1;
        self.line(&Waiting { origin: origin(process::id()), continues: false, text: said.as_bytes() })
    }

    /// Add a line, rotating first if it would take the file past its size.
    fn line(&mut self, line: &Waiting) -> io::Result<()> {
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
            self.write(start)?;
            self.rotate()?;
        }
        if self.text.len() >= CHUNK { self.flush() } else { Ok(()) }
    }

    fn flush(&mut self) -> io::Result<()> {
        self.write(self.text.len())
    }

    /// Write the first `n` bytes of `text`, and take them off it. Each
    /// newline that goes in is a line no longer owed: a write ends at the
    /// end of a block, and the next may fail.
    fn write(&mut self, mut n: usize) -> io::Result<()> {
        while n > 0 {
            let done = self.file.write(&self.text[..n])?;
            if done == 0 {
                return Err(io::ErrorKind::WriteZero.into());
            }
            let lines = self.text[..done].iter().filter(|&&b| b == b'\n').count();
            if lines > 0 {
                self.trouble.owed -= lines + core::mem::take(&mut self.missing);
            }
            self.size += trystd::sys::len(done);
            self.text.drain(..done);
            n -= done;
        }
        Ok(())
    }

    /// `current` becomes `1`, every number before it one higher, and a new
    /// `current` is begun.
    fn rotate(&mut self) -> io::Result<()> {
        for n in trylog::to_shift(&rotated(&self.dir)?) {
            fs::rename(self.path(&decimal(n)), self.path(&decimal(n + Word::ONE)))?;
        }
        fs::rename(self.path("current"), self.path("1"))?;
        sweep(self.shared, self.name, self.rules);
        (self.file, self.size) = open_current(&self.dir)?;
        Ok(())
    }
}

/// `current` in `dir`, open to append to, and its size. It and the
/// directories are made if they are not there.
fn open_current(dir: &str) -> io::Result<(File, Word)> {
    let path = [dir, "/current"].concat();
    let mut how = OpenOptions::new();
    how.append(true).create(true).mode(Word::new(0o640));
    let file = match how.open(&path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            for dir in ["/var", ROOT, dir] {
                match DirBuilder::new().mode(Word::new(0o755)).create(dir) {
                    Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e),
                    _ => {}
                }
            }
            how.open(&path)?
        }
        other => other?,
    };
    Ok((file, fs::metadata(&path)?.len()))
}

fn decimal(n: Word) -> String {
    let mut s = String::new();
    n.write_decimal(&mut |p: &[u8]| s.push_str(core::str::from_utf8(p).unwrap_or_default()));
    s
}

/// The numbers of the rotated files in a log's directory.
fn rotated(dir: &str) -> io::Result<Vec<Word>> {
    let mut all = Vec::new();
    for entry in fs::read_dir(dir)? {
        all.extend(trylog::number_of(entry?.file_name()));
    }
    Ok(all)
}

/// Delete the rotated files of a log that are past their count or their
/// age. That one cannot be is no reason to keep the others, or to stop
/// writing. Only the first is said: in logd's own log a line for each
/// could fill `current`, and so bring on the next sweep.
fn sweep(shared: &Shared, name: &str, rules: &Rules) {
    let dir = [ROOT, "/", name].concat();
    let now = SystemTime::now().unix_seconds();
    let mut said = false;
    let mut say = |path: &str, e: io::Error| {
        if !said {
            shared.say(&[path, ": ", e.description()]);
        }
        said = true;
    };
    let all = match rotated(&dir) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => return, // not written yet
        Err(e) => return say(&dir, e),
        Ok(all) => all,
    };
    for n in all {
        let path = [&dir, "/", &decimal(n)].concat();
        if let Err(e) = delete_expired(&path, n, now, rules) {
            say(&path, e);
        }
    }
}

/// Delete the file `path`, number `n`, if it is time. One that someone
/// reads (E_BUSY) stays until the next time, and what is no file is not
/// logd's.
fn delete_expired(path: &str, n: Word, now: Word, rules: &Rules) -> io::Result<()> {
    let about = fs::metadata(path)?;
    if !about.is_file() || !trylog::expired(n, about.modified()?.unix_seconds(), now, rules.keep, rules.age) {
        return Ok(());
    }
    match fs::remove_file(path) {
        Err(e) if e.kind() == io::ErrorKind::ResourceBusy => Ok(()),
        other => other,
    }
}

/// Delete by age in every log that has a limit.
fn sweep_all(shared: &Shared) {
    let mut i = 0;
    while let Some((name, rules)) = shared.nth(i) {
        if rules.age > Word::ZERO {
            sweep(shared, &name, &rules);
        }
        i += 1;
    }
}
