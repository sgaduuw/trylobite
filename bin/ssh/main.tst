// ssh [-p PORT] [-i IDENTITY] [-l USER] [-T] [USER@]HOST [COMMAND...]:
// the SSH client. It signs in to HOST as USER (root unless -l or USER@
// says) and gives a shell there, or runs COMMAND, as OpenSSH's ssh
// does: on sbin/sshd on another machine, or on the host's own sshd
// through `detrytus run --net user` (the host is 10.0.0.1 there).
//
// - **The server's key.** The first time, its key is remembered in
//   ~/.ssh/known_hosts and its fingerprint said (OpenSSH's
//   `StrictHostKeyChecking=accept-new`); after that a server with another
//   key is refused, since it may not be the same machine.
// - **Signing in.** With the Ed25519 key IDENTITY, ~/.ssh/id_ed25519
//   unless -i says (bin/ssh-keygen makes one; its .pub line goes in the
//   server's authorized_keys); then, if the server takes passwords and
//   ssh runs on the console, with a password, asked for without echo.
// - **A shell** on the console gets a terminal at the other end (pty-req),
//   and every key goes there as typed, Ctrl-C too; Enter goes as CR.
//   `~.` at the start of a line ends the connection. Without the console,
//   or with -T, there is no terminal: standard input goes as it comes,
//   and its end is the end of the session's input. A COMMAND has no
//   terminal either.
//
// It exits with the remote program's exit code, or 255 when the
// connection or the signing in fails. The protocol is tryssh's
// (tryst/tryssh).
//
// Checking the server's key is in host.tst, signing in in auth.tst and the
// session in session.tst.

mod auth;
mod host;
mod options;
mod session;

use layout::SIGPIPE;
use options::FAILED;
use options::Options;
use trystd::env;
use trystd::io;
use trystd::names;
use trystd::names::Failure;
use trystd::net;
use trystd::signal;
use tryssh::channel::Link;
use tryssh::fault::Fault;
use tryssh::kex;
use tryssh::msg::DISCONNECT_HOST_KEY_NOT_VERIFIABLE;

// Set before there is a second thread, session.tst's, and for as long as
// ssh runs.
static mut LINK: Option[Link] = None;

pub fn thread(terminal: Word) -> Word {
    // SAFETY: LINK does not change any more but behind its locks.
    unsafe { session::type_in(LINK, terminal == 1) };
    0
}

pub fn run(argc: Word, argv: Word) -> Word {
    // A pipe or connection whose other end has gone is an error to see,
    // not a signal that ends us.
    let _ = signal::catch(SIGPIPE);
    let o = match options::parse(env::args(argc, argv)) {
        Some(o) => o,
        None => {
            io::eprint("usage: ssh [-p PORT] [-i IDENTITY] [-l USER] [-T] [USER@]HOST [COMMAND...]");
            return FAILED;
        }
    };
    let to = if host::is_name(o.host[..]) {
        names::address(o.host[..])
    } else {
        Err(Failure::NotAName)
    };
    let to = match to {
        Ok(to) => to,
        Err(why) => {
            names::complain("ssh", o.host[..], why);
            return FAILED;
        }
    };
    let done = match net::connect(to, o.port) {
        Ok(stream) => connected(o, stream.fd()),
        Err(e) => Err(Fault::Call(e)),
    };
    match done {
        Ok(code) => code,
        Err(why) => {
            io::eprint(format("ssh: {}: {}", o.host, why)[..]);
            FAILED
        }
    }
}

fn connected(o: Options, fd: Word) -> Result[Word, Fault] {
    let (session, key) = kex::client(fd)?;
    let id = session.id;
    let mut tx = session.tx;
    let mut rx = session.rx;
    if let Err(why) = host::check(o, key) {
        tx.disconnect(DISCONNECT_HOST_KEY_NOT_VERIFIABLE, "host key not verified");
        return Err(why);
    }
    auth::sign_in(o, inout tx, inout rx, id)?;
    // SAFETY: there is one thread, and once there are two LINK changes only
    // behind its locks.
    unsafe {
        LINK = Some(Link::new(tx));
        session::session(o, LINK, inout rx)
    }
}
