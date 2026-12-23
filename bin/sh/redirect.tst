// Redirections: < > >> and N>&M, on a command or after a compound one.
//
// They change the shell's own descriptors while the command starts or
// runs, then the shell puts them back: what each held waits in a spare
// descriptor, kept out of children, on a stack (`saves`). A process has
// NDESC (81) descriptors, so redirections nest only so deep.

use expand::expand;
use layout::NDESC;
use lex::Kind;
use parse::Redirect;
use shell::FAILED;
use shell::Save;
use shell::Shell;
use shell::complaint;
use shell::fail;
use shell::say;
use trystd::fd;
use trystd::fs;
use trystd::io::STDERR;

// Do each of a command's redirections, or say why not: Err of the status
// that leaves.
pub fn redirect_all(inout sh: Shell, src: [Tryte], redirs: [Redirect]) -> Result[(), Word] {
    for r in redirs {
        redirect(inout sh, src, r)?;
    }
    Ok(())
}

// Point the descriptor where `r` says, keeping what it held.
fn redirect(inout sh: Shell, src: [Tryte], r: Redirect) -> Result[(), Word] {
    let to = r.how.fd;
    if to > STDERR {
        say("only descriptors 0 to 2 can be redirected");
        return Err(FAILED);
    }
    if r.how.kind == Kind::Dup {
        let given = (r.target.text(src)[0] - '0') as Word;
        if given == to {
            return Ok(());
        }
        if given > STDERR || !fd::is_open(given) {
            let mut o = complaint();
            write(inout o, "{}: not an open descriptor", given);
            let _ = o.line();
            return Err(FAILED);
        }
        save_fd(inout sh, to)?;
        let _ = fd::copy(given, to);
        return Ok(());
    }
    let mut paths: Vec[Vec[Tryte]] = Vec::new();
    expand(inout sh, r.target.text(src), inout paths);
    if paths.len() != 1 {
        say("which file?");
        return Err(FAILED);
    }
    let path = paths[0][..];
    save_fd(inout sh, to)?;
    let opened = match r.how.kind {
        Kind::In => fs::open(path),
        Kind::Out => fs::create(path),
        _ => fs::append(path),
    };
    match opened {
        Ok(file) => {
            if file.fd() == to {
                file.into_fd(); // it came there itself: keep it open
            } else {
                let _ = fd::copy(file.fd(), to);
            }
            Ok(())
        }
        Err(e) => Err(fail(path, e)),
    }
}

// Keep what descriptor `fd` holds in a spare one, out of children, to put
// back with `restore_to`.
pub fn save_fd(inout sh: Shell, fd: Word) -> Result[(), Word] {
    let copy = if fd::is_open(fd) { Some(park(fd)?) } else { None };
    sh.saves.push(Save { fd: fd, copy: copy });
    Ok(())
}

// Copy descriptor `fd` to the highest that holds nothing, kept out of
// children: which one, or Err, having said so, if there is none.
pub fn park(fd: Word) -> Result[Word, Word] {
    let mut to = NDESC - 1;
    while to > STDERR && fd::is_open(to) {
        to -= 1;
    }
    if to == STDERR {
        say("no descriptor left to redirect with");
        return Err(FAILED);
    }
    if fd::copy(fd, to).is_ok() {
        let _ = fd::keep(to);
    }
    Ok(to)
}

// Put back every descriptor saved since there were `mark`, last first.
pub fn restore_to(inout sh: Shell, mark: Word) {
    while sh.saves.len() > mark {
        if let Some(save) = sh.saves.pop() {
            put(save.copy, save.fd);
            if let Some(copy) = save.copy {
                fd::close(copy);
            }
        }
    }
}

// Point descriptor `fd` at what `copy` holds, or close it for none.
pub fn put(copy: Option[Word], fd: Word) {
    match copy {
        Some(copy) => {
            let _ = fd::copy(copy, fd);
        }
        None => fd::close(fd),
    }
}

// Close whatever a pipeline that stopped partway left open, so that its
// programs see their pipes end: every descriptor past 2 that holds nothing
// saved.
pub fn close_strays(sh: Shell) {
    for fd in STDERR + 1..NDESC {
        if !sh.saves[..].any(fn(s) s.copy == Some(fd)) {
            fd::close(fd);
        }
    }
}
