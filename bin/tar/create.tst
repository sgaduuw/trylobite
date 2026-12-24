// Making an archive (-c).

use header::DIRECTORY;
use header::GID;
use header::Header;
use header::MODE;
use header::MTIME;
use header::RECORD;
use header::REGULAR;
use header::SIZE;
use header::UID;
use members::CHUNK;
use members::fill;
use report::Bad;
use report::Report;
use trystd::env::Args;
use trystd::error;
use trystd::fs;
use trystd::fs::Dir;
use trystd::io;

// Write to `to` an archive of each PATH, the arguments from `first` on, and
// all a directory holds, a directory before its entries; not of the file
// `own`, which is the archive. The paths still to archive wait on a stack,
// not in a recursion, so a deep tree takes no descriptor for each level.
pub fn create(inout report: Report, to: Word, own: Option[Word], args: Args, first: Word) -> Result[(), Bad] {
    let mut todo: Vec[Vec[Tryte]] = Vec::new();
    for i in first..args.count() {
        todo.push(Vec::of(args.at(i)));
    }
    todo[..].reverse();
    while let Some(path) = todo.pop() {
        if add(inout report, to, own, path[..])? {
            let start = todo.len();
            if let Err(e) = entries(path[..], inout todo) {
                report.complain(path[..], e);
            }
            // The last first, so the first comes off first.
            todo[start..].reverse();
        }
    }
    let end: [Tryte; 2 * RECORD] = [0; 2 * RECORD];
    put(to, end[..])
}

// Add the path of each entry of directory `path` to `todo`.
fn entries(path: [Tryte], inout todo: Vec[Vec[Tryte]]) -> Result[(), Word] {
    let mut dir = Dir::open(path)?;
    let mut name = String::new();
    while dir.next(inout name)? {
        let mut child = Vec::of(path);
        if path[path.len() - 1] != '/' {
            child.push('/');
        }
        child.append(name[..]);
        todo.push(child);
    }
    Ok(())
}

fn put(to: Word, s: [Tryte]) -> Result[(), Bad] {
    io::write_all(to, s).map_err(fn(e) Bad::Call(e))
}

// Archive `path`: true if it is a directory, whose entries are next.
fn add(inout report: Report, to: Word, own: Option[Word], path: [Tryte]) -> Result[bool, Bad] {
    let what = match fs::stat(path) {
        Ok(s) => s,
        Err(e) => {
            report.complain(path, e);
            return Ok(false);
        }
    };
    if own == Some(what.ino) {
        // As GNU tar: a note, not a failure.
        error::because("tar", path, "is the archive; not dumped");
        return Ok(false);
    }
    // The name in the archive: no leading /, and a directory's ends with /.
    let mut name = Vec::of(path[path.position(fn(c) c != '/').unwrap_or(path.len())..]);
    if what.is_dir() && name.last() != Some('/') {
        name.push('/');
    }
    let mut h = Header::new();
    if !h.set_name(name[..]) {
        report.because(path, "name too long for the archive");
        return Ok(false);
    }
    report.name(name[..]);
    h.put(MODE, what.mode);
    h.put(UID, what.uid.max(0));
    h.put(GID, what.gid.max(0));
    h.put(SIZE, if what.is_dir() { 0 } else { what.size });
    h.put(MTIME, what.mtime.secs.max(0));
    h.finish(if what.is_dir() { DIRECTORY } else { REGULAR });
    if what.is_dir() {
        put(to, h.record[..])?;
        return Ok(true);
    }
    let file = match fs::open(path) {
        Ok(f) => f,
        Err(e) => {
            report.complain(path, e);
            return Ok(false);
        }
    };
    put(to, h.record[..])?;
    let mut left = what.size;
    let mut more = true;
    while left > 0 {
        let mut buf: [Tryte; CHUNK] = [0; CHUNK];
        let want = left.min(CHUNK);
        if more {
            // One shorter than it said is padded, so the archive stays whole.
            more = match fill(file.fd(), inout buf[..want]) {
                Ok(n) => n == want,
                Err(e) => {
                    report.complain(path, e);
                    false
                }
            };
        }
        put(to, buf[..(want + RECORD - 1) / RECORD * RECORD])?;
        left -= want;
    }
    Ok(false)
}
