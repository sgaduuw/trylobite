// Reading an archive: listing its members (-t) and taking them out (-x).

use header::CHKSUM;
use header::DIRECTORY;
use header::Header;
use header::MODE;
use header::MTIME;
use header::RECORD;
use header::REGULAR;
use header::SIZE;
use layout::MODE_MKDIR;
use layout::MODE_OPEN;
use layout::MODE_SETGID;
use layout::UMASK_MAX;
use report::Bad;
use report::Report;
use trystd::env::Args;
use trystd::fs;
use trystd::fs::File;
use trystd::io;
use trystd::io::Out;

// How much of a member's data to move at a time: whole records, as many as
// fit io::COPY_CHUNK.
pub const CHUNK: Word = 12 * RECORD;

// Fill `buf` from `fd`: how much there was, less only at the end.
pub fn fill(fd: Word, inout buf: [Tryte]) -> Result[Word, Word] {
    let mut n = 0;
    while n < buf.len() {
        let got = io::read(fd, inout buf[n..])?;
        if got == 0 {
            break;
        }
        n += got;
    }
    Ok(n)
}

// A member, as its header has it.
struct Member { header: Header, name: Vec[Tryte], size: Word, is_dir: bool }

// The next member of the archive: None at its end, or its first empty
// record.
fn next(input: Word) -> Result[Option[Member], Bad] {
    let mut h = Header::new();
    let n = fill(input, inout h.record[..]).map_err(fn(e) Bad::Call(e))?;
    if n > 0 && n < RECORD {
        return Err(Bad::InRecord);
    }
    if h.is_empty() {
        return Ok(None);
    }
    let size = h.get(SIZE).ok_or(Bad::NotTar)?;
    if h.get(CHKSUM).ok_or(Bad::NotTar)? != h.sum() {
        return Err(Bad::Checksum);
    }
    let name = h.name();
    let kind = h.kind();
    let is_dir = kind == DIRECTORY || kind != REGULAR && name.last() == Some('/');
    Ok(Some(Member { header: h, name: name, size: size, is_dir: is_dir }))
}

// Read a member's `size` of data and its padding, and write it to `file`,
// if there is one, until that fails: with what error.
fn data(input: Word, size: Word, file: Option[File]) -> Result[Option[Word], Bad] {
    let mut failed: Option[Word] = None;
    let mut left = size;
    let mut buf: [Tryte; CHUNK] = [0; CHUNK];
    while left > 0 {
        let some = left.min(CHUNK);
        let whole = (some + RECORD - 1) / RECORD * RECORD;
        let n = fill(input, inout buf[..whole]).map_err(fn(e) Bad::Call(e))?;
        if let Some(f) = file {
            if failed.is_none() {
                // Of an archive cut short, what there is.
                if let Err(e) = io::write_all(f.fd(), buf[..some.min(n)]) {
                    failed = Some(e);
                }
            }
        }
        if n < whole {
            return Err(if n % RECORD == 0 { Bad::InMember } else { Bad::InRecord });
        }
        left -= some;
    }
    Ok(failed)
}

fn skip(input: Word, size: Word) -> Result[(), Bad] {
    data(input, size, None)?;
    Ok(())
}

// Say each member's name, and with `verbose` its type and size.
pub fn list(input: Word, verbose: bool) -> Result[(), Bad] {
    let mut out = Out::to(io::STDOUT);
    let mut r: Result[(), Bad] = Ok(());
    loop {
        match next(input) {
            Ok(Some(m)) => {
                if verbose {
                    write(inout out, "{} {:>8} ", if m.is_dir { "d" } else { "-" }, m.size);
                }
                out.str(m.name[..]);
                out.put('\n');
                r = skip(input, m.size);
            }
            Ok(None) => break,
            Err(bad) => r = Err(bad),
        }
        if r.is_err() || out.failed() {
            break;
        }
    }
    // The names before what is wrong with the archive.
    let said = out.flush().map_err(fn(e) Bad::Call(e));
    if r.is_err() { r } else { said }
}

// Make each member here that a PATH, one of the arguments from `first` on,
// names or holds; with no PATH all of them.
pub fn extract(inout report: Report, input: Word, args: Args, first: Word) -> Result[(), Bad] {
    while let Some(m) = next(input)? {
        let start = m.name[..].position(fn(c) c != '/').unwrap_or(m.name.len());
        let end = m.name[..].rposition(fn(c) c != '/').unwrap_or(-1) + 1;
        let name = m.name[start..];
        // Without the / a directory's ends with.
        let path = m.name[start..end.max(start)];
        let kind = m.header.kind();
        if !wanted(args, first, path) {
            skip(input, m.size)?;
        } else if climbs(path) {
            report.because(name, "member name contains '..'");
            skip(input, m.size)?;
        } else {
            report.name(name);
            if path.len() == 0 {
                skip(input, m.size)?;
            } else if m.is_dir {
                make_parents(path);
                make_dir(inout report, path, m.header.get(MODE).unwrap_or(MODE_MKDIR));
                skip(input, m.size)?;
                restore(m.header, path);
            } else if kind == REGULAR || kind == 0 {
                make_parents(path);
                let mode = m.header.get(MODE).unwrap_or(MODE_OPEN);
                // Made with the header's permissions (less setuid and the
                // rest, which `restore` gives after the data is in) so that a
                // private member is never readable or writable by others
                // while it is written; a file that is there already keeps its
                // mode until `restore`.
                let file = match fs::create_as(path, mode % (UMASK_MAX + 1)) {
                    Ok(f) => Some(f),
                    Err(e) => {
                        report.complain(path, e);
                        None
                    }
                };
                if let Some(e) = data(input, m.size, file)? {
                    report.complain(path, e);
                }
                restore(m.header, path);
            } else {
                report.because(path, "not a file or directory; skipped");
                skip(input, m.size)?;
            }
        }
    }
    Ok(())
}

fn wanted(args: Args, first: Word, path: [Tryte]) -> bool {
    for i in first..args.count() {
        let p = args.at(i);
        let n = p.rposition(fn(c) c != '/').unwrap_or(-1) + 1;
        if path.len() >= n && path[..n].same(p[..n]) && (path.len() == n || path[n] == '/') {
            return true;
        }
    }
    first == args.count()
}

// Whether one of the parts of `path` is `..`.
fn climbs(path: [Tryte]) -> bool {
    let mut at = 0;
    while at <= path.len() {
        let end = at + path[at..].position(fn(c) c == '/').unwrap_or(path.len() - at);
        if path[at..end].same("..") {
            return true;
        }
        at = end + 1;
    }
    false
}

// Make the directories `path` lies in, at the default mode, as GNU tar does
// for parents the archive does not name. What cannot be made shows when
// `path` itself is.
fn make_parents(path: [Tryte]) {
    for i in 1..path.len() {
        if path[i] == '/' {
            let _ = fs::make_dir(path[..i]);
        }
    }
}

// Make directory `path` with `mode`'s permission bits: made wider and
// chmodded after, another user could put a file in it, and keep a
// descriptor, before the members meant to be private arrive. `restore`
// gives the whole mode right after. One there already is fine.
fn make_dir(inout report: Report, path: [Tryte], mode: Word) {
    if let Err(e) = fs::make_dir_as(path, mode % (UMASK_MAX + 1)) {
        if !fs::is_dir(path) {
            report.complain(path, e);
        }
    }
}

// Give what was taken out the header's mode and modification time, as far
// as the filesystem allows.
fn restore(h: Header, path: [Tryte]) {
    if let Some(mode) = h.get(MODE) {
        // As GNU tar does: a directory keeps the setgid bit it inherited
        // from a setgid parent, so what goes in it takes that group too.
        let kept = match fs::stat(path) {
            Ok(s) => s.is_dir() && has_setgid(s.mode) && !has_setgid(mode),
            Err(_) => false,
        };
        let _ = fs::chmod(path, if kept { mode + MODE_SETGID } else { mode });
    }
    if let Some(secs) = h.get(MTIME) {
        let _ = fs::set_modified(path, secs);
    }
}

fn has_setgid(mode: Word) -> bool { mode / MODE_SETGID % 2 == 1 }
