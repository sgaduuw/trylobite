//! ssh [-p PORT] [-i IDENTITY] [-l USER] [-T] [USER@]HOST [COMMAND...]:
//! the SSH client. It signs in to HOST as USER (root unless -l or USER@
//! says) and gives a shell there, or runs COMMAND, as OpenSSH's ssh
//! does: on sbin/sshd on another machine, or on the host's own sshd
//! through `detrytus run --net user` (the host is 10.0.0.1 there).
//!
//! - **The server's key.** The first time, its key is remembered in
//!   ~/.ssh/known_hosts and its fingerprint said (OpenSSH's
//!   `StrictHostKeyChecking=accept-new`); after that a server with another
//!   key is refused, since it may not be the same machine.
//! - **Signing in.** With the Ed25519 key IDENTITY, ~/.ssh/id_ed25519
//!   unless -i says (bin/ssh-keygen makes one; its .pub line goes in the
//!   server's authorized_keys); then, if the server takes passwords and
//!   ssh runs on the console, with a password, asked for without echo.
//! - **A shell** on the console gets a terminal at the other end (pty-req),
//!   and every key goes there as typed, Ctrl-C too; Enter goes as CR.
//!   `~.` at the start of a line ends the connection. Without the console,
//!   or with -T, there is no terminal: standard input goes as it comes,
//!   and its end is the end of the session's input. A COMMAND has no
//!   terminal either.
//!
//! It exits with the remote program's exit code, or 255 when the
//! connection or the signing in fails. The protocol is tryssh's
//! (crates/tryssh), on the RustCrypto and dalek crates (trycrypto).
#![no_std]

extern crate alloc;

use alloc::sync::Arc;
use trynum::{B32, Word};
use trystd::net::{SocketAddrV4, TcpStream};
use trystd::prelude::*;
use trystd::{console, sys};
use tryssh::channel::{self, Link, MAX_DATA, WINDOW};
use tryssh::keys::{self, SigningKey, VerifyingKey};
use tryssh::msg::*;
use tryssh::transport::{self, Receiver, Sender, Session};
use tryssh::wire::{Reader, Writer, has_name};

trystd::main!(run);

const PORT: Word = Word::new(22);
const FAILED: Word = Word::new(255);
const STACK: usize = 177_147;
const CR: u8 = 13;
const LF: u8 = 10;
const BS: u8 = 8;
const DEL: u8 = 127;

struct Options {
    host: String,
    port: Word,
    user: String,
    identity: String,
    command: Option<String>,
    terminal: bool,
}

fn usage() -> Word {
    Line::new().str("usage: ssh [-p PORT] [-i IDENTITY] [-l USER] [-T] [USER@]HOST [COMMAND...]").eprint();
    FAILED
}

fn run() -> Word {
    thread::with_stack(STACK, main_stack)
}

fn main_stack() -> Word {
    // A pipe or connection whose other end has gone is an error to see,
    // not a signal that ends us.
    let _ = signal::signal_w(sys::word::SIGPIPE, signal::Handler::Catch(|_| {}));
    let Some(o) = options() else {
        return usage();
    };
    match connect(&o) {
        Ok(code) => code,
        Err(why) => {
            Line::new().str("ssh: ").str(&o.host).str(": ").str(why).eprint();
            FAILED
        }
    }
}

fn options() -> Option<Options> {
    let mut o = Options {
        host: String::new(),
        port: PORT,
        user: env::var("USER").unwrap_or_else(|_| String::from("root")),
        identity: tryssh::user_file("id_ed25519"),
        command: None,
        terminal: io::is_terminal(sys::STDIN),
    };
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg {
            "-p" => o.port = port(args.next()?)?,
            "-i" => o.identity = String::from(args.next()?),
            "-l" => o.user = String::from(args.next()?),
            "-T" => o.terminal = false,
            _ if arg.starts_with('-') => return None,
            _ => {
                match arg.split_once('@') {
                    Some((u, h)) => {
                        o.user = String::from(u);
                        o.host = String::from(h);
                    }
                    None => o.host = String::from(arg),
                }
                let rest: Vec<&str> = args.collect();
                if !rest.is_empty() {
                    o.command = Some(rest.join(" "));
                    o.terminal = false;
                }
                break;
            }
        }
    }
    (!o.host.is_empty()).then_some(o)
}

/// A port, 1 to 65,535, as `-p` takes it.
fn port(arg: &str) -> Option<Word> {
    let p = Word::from_usize(arg.parse().ok()?)?;
    (p > Word::ZERO && p <= Word::new(65_535)).then_some(p)
}

fn connect(o: &Options) -> Result<Word, &'static str> {
    let addr = net::host_address(&o.host).map_err(|e| e.description())?;
    let to = SocketAddrV4::new_w(addr, o.port).ok_or("bad port")?;
    let stream = TcpStream::connect(to).map_err(|e| e.description())?;
    let (Session { mut tx, mut rx, id }, host_key) = transport::client(Arc::new(stream)).map_err(|e| e.description())?;
    if let Err(why) = check_host(o, &host_key) {
        transport::disconnect(&mut tx, DISCONNECT_HOST_KEY_NOT_VERIFIABLE, "host key not verified");
        return Err(why);
    }
    authenticate(o, &mut tx, &mut rx, &id)?;
    let link = Arc::new(Link::new(tx));
    session(o, &link, &mut rx).map_err(|e| e.description())
}

/// The name a host's key is kept under: HOST, or [HOST]:PORT off port 22,
/// as OpenSSH's known_hosts has them.
fn host_name(o: &Options) -> String {
    if o.port == PORT {
        return o.host.clone();
    }
    let mut name = String::from("[");
    name.push_str(&o.host);
    name.push_str("]:");
    let mut digits = Line::new();
    digits.emit(o.port);
    name.push_str(core::str::from_utf8(digits.as_bytes()).unwrap_or(""));
    name
}

/// Check the server's key against known_hosts, adding it the first time.
fn check_host(o: &Options, key: &VerifyingKey) -> Result<(), &'static str> {
    let path = tryssh::user_file("known_hosts");
    let name = host_name(o);
    let text = fs::read(&path).unwrap_or_default();
    let mut known = false;
    for (hosts, k) in keys::public_keys(&text) {
        if hosts.split(|&b| b == b',').any(|h| h == name.as_bytes()) {
            if &k == key {
                return Ok(());
            }
            known = true;
        }
    }
    if known {
        let mut l = Line::new();
        l.str("ssh: the key of ").str(&name).str(" has changed, to ").str(&keys::fingerprint(key));
        l.eprint();
        Line::new().str("ssh: someone may be pretending to be it; the old key is in ").str(&path).eprint();
        return Err("host key changed");
    }
    let mut line = name.clone();
    line.push(' ');
    line.push_str(&keys::public_line(key, ""));
    line.push('\n');
    let saved = tryssh::make_parent(&path).and_then(|()| {
        // 644 at most, as OpenSSH: anyone may read it, but one who could
        // write it could vouch for any host's key.
        let mut f = fs::File::options().append(true).create(true).mode_w(Word::new(0o644)).open(&path)?;
        f.write_all(line.as_bytes())
    });
    let mut l = Line::new();
    match saved {
        Ok(()) => l.str("Warning: Permanently added '").str(&name).str("' (ED25519) to the list of known hosts."),
        Err(_) => l.str("Warning: could not remember '").str(&name).str("' in ").str(&path),
    };
    l.eprint();
    Line::new().str("Its key fingerprint is ").str(&keys::fingerprint(key)).str(".").eprint();
    Ok(())
}

/// Sign in (RFC 4252): the key, then passwords on the console.
fn authenticate(o: &Options, tx: &mut Sender, rx: &mut Receiver, id: &[u8; 32]) -> Result<(), &'static str> {
    let err = |e: io::Error| e.description();
    let mut w = Writer::msg(SERVICE_REQUEST);
    w.string(b"ssh-userauth");
    tx.send(&w.0).map_err(err)?;
    if rx.next().map_err(err)?[0] != SERVICE_ACCEPT {
        return Err("server refused user authentication");
    }
    let key = match fs::read(&o.identity) {
        Ok(text) => match keys::read_private(&text) {
            Ok((k, _)) => Some(k),
            Err(e) => {
                Line::new().str("ssh: ").str(&o.identity).str(": ").error(&e).eprint();
                None
            }
        },
        Err(_) => None,
    };
    let mut methods = Vec::from(&b"publickey,password"[..]);
    if let Some(key) = &key {
        tx.send(&signed_request(o, key, id)).map_err(err)?;
        match reply(rx).map_err(err)? {
            None => return Ok(()),
            Some(m) => methods = m,
        }
    }
    if o.terminal && has_name(&methods, b"password") {
        for _ in 0..3 {
            let Some(password) = ask_password(o) else {
                break;
            };
            let mut w = Writer::msg(USERAUTH_REQUEST);
            w.string(o.user.as_bytes()).string(b"ssh-connection").string(b"password").bool(false);
            w.string(password.as_bytes());
            tx.send(&w.0).map_err(err)?;
            w.0.fill(0);
            match reply(rx).map_err(err)? {
                None => return Ok(()),
                Some(m) if has_name(&m, b"password") => {
                    Line::new().str("Permission denied, please try again.").eprint();
                }
                Some(_) => break,
            }
        }
    }
    transport::disconnect(tx, DISCONNECT_BY_APPLICATION, "no more authentication methods");
    Err("permission denied")
}

/// A publickey request with its signature (RFC 4252, 7).
fn signed_request(o: &Options, key: &SigningKey, id: &[u8; 32]) -> Vec<u8> {
    let blob = keys::public_blob(&key.verifying_key());
    let mut body = Writer::new();
    body.string(o.user.as_bytes()).string(b"ssh-connection").string(b"publickey").bool(true);
    body.string(keys::ED25519).string(&blob);
    let mut signed = Writer::new();
    signed.string(id).byte(USERAUTH_REQUEST).raw(&body.0);
    let mut w = Writer::msg(USERAUTH_REQUEST);
    w.raw(&body.0).string(&keys::sign(key, &signed.0));
    w.0
}

/// The answer to an authentication request: None for success, or the
/// methods that may go on.
fn reply(rx: &mut Receiver) -> io::Result<Option<Vec<u8>>> {
    loop {
        let p = rx.next()?;
        match p[0] {
            USERAUTH_SUCCESS => return Ok(None),
            USERAUTH_FAILURE => return Ok(Some(Reader::new(&p[1..]).string()?.to_vec())),
            USERAUTH_BANNER => {
                let _ = io::stderr().write_all(Reader::new(&p[1..]).string()?);
            }
            EXT_INFO => {}
            _ => return Err(transport::error("unexpected message during authentication")),
        }
    }
}

/// A password read from the console without echo.
fn ask_password(o: &Options) -> Option<String> {
    let mut prompt = Line::new();
    prompt.str(&o.user).byte(b'@').str(&o.host).str("'s password: ");
    let _ = io::stderr().write_all(prompt.as_bytes());
    let mut password = Vec::new();
    let mut key = [0u8; 1];
    loop {
        match io::stdin().read(&mut key) {
            Ok(1) => {}
            _ => return None,
        }
        match key[0] {
            CR | LF => break,
            BS | DEL => {
                password.pop();
            }
            b => password.push(b),
        }
    }
    let _ = io::stderr().write_all(b"\n");
    String::from_utf8(password).ok()
}

/// One session channel: a shell or the command, until it closes.
fn session(o: &Options, link: &Arc<Link>, rx: &mut Receiver) -> io::Result<Word> {
    let mut w = Writer::msg(CHANNEL_OPEN);
    w.string(b"session").u32(B32::default()).count(WINDOW).count(MAX_DATA);
    link.send(&w.0)?;
    let p = expect_channel(link, rx)?;
    let mut r = Reader::new(&p[1..]);
    if p[0] != CHANNEL_OPEN_CONFIRMATION {
        return Err(transport::error("server refused a session"));
    }
    let (_ours, theirs, window, max) = (r.u32()?, r.u32()?, r.u32()?, r.u32()?);
    link.opened(theirs, window, max);
    if o.terminal {
        let (rows, cols) = io::terminal_size().unwrap_or((24, 80));
        let term = env::var("TERM").unwrap_or_else(|_| String::from("vt100"));
        let mut pty = Writer::new();
        pty.string(term.as_bytes()).count(cols).count(rows).count(0).count(0).string(&[0]);
        link.request(b"pty-req", true, &pty.0)?;
        if expect_channel(link, rx)?[0] != CHANNEL_SUCCESS {
            Line::new().str("PTY allocation request failed").eprint();
        }
    }
    match &o.command {
        Some(c) => {
            let mut cmd = Writer::new();
            cmd.string(c.as_bytes());
            link.request(b"exec", true, &cmd.0)?;
        }
        None => link.request(b"shell", true, &[])?,
    }
    match expect_channel(link, rx)?[0] {
        CHANNEL_SUCCESS => {}
        CHANNEL_FAILURE => return Err(transport::error("server refused to start the program")),
        _ => return Err(transport::error("server sent something before saying the program started")),
    }
    if o.terminal {
        // Ctrl-C is a key for the other end now.
        let _ = console::set_foreground_w(None);
    }
    let keys = link.clone();
    let terminal = o.terminal;
    let _typing = thread::spawn(move || type_in(&keys, terminal));
    let code = read_out(link, rx, o.terminal);
    if o.terminal {
        let _ = console::set_foreground_w(Some(process::id_w()));
    }
    code
}

/// The next reply about the channel, other traffic dealt with: OpenSSH's
/// sshd gives a session its window only once the program starts, before
/// it says so.
fn expect_channel(link: &Link, rx: &mut Receiver) -> io::Result<Vec<u8>> {
    loop {
        let p = rx.next()?;
        let mut r = Reader::new(&p[1..]);
        match p[0] {
            CHANNEL_WINDOW_ADJUST => {
                let _ours = r.u32()?;
                link.adjust(r.u32()?);
            }
            GLOBAL_REQUEST => {
                let _name = r.string()?;
                if r.bool()? {
                    link.send(&[REQUEST_FAILURE])?;
                }
            }
            EXT_INFO | USERAUTH_BANNER => {}
            _ => return Ok(p),
        }
    }
}

/// Print what the session sends, until the channel closes: its exit code.
fn read_out(link: &Link, rx: &mut Receiver, terminal: bool) -> io::Result<Word> {
    let mut out = Vec::new();
    // The remote program's exit code, once it says.
    let mut status = FAILED;
    loop {
        let p = rx.next()?;
        let mut r = Reader::new(&p[1..]);
        match p[0] {
            CHANNEL_DATA | CHANNEL_EXTENDED_DATA => {
                let (_, stderr, data) = channel::parse_data(&p)?;
                link.consumed(data.len())?;
                out.clear();
                for (i, &b) in data.iter().enumerate() {
                    // A terminal's CR LF is a newline here.
                    if !(terminal && b == CR && data.get(i + 1) == Some(&LF)) {
                        out.push(b);
                    }
                }
                let ok = if stderr {
                    io::stderr().write_all(&out).is_ok()
                } else {
                    let mut o = io::stdout();
                    o.write_all(&out).and_then(|()| o.flush()).is_ok()
                };
                if !ok {
                    return Ok(FAILED);
                }
            }
            CHANNEL_WINDOW_ADJUST => {
                let _ours = r.u32()?;
                link.adjust(r.u32()?);
            }
            CHANNEL_REQUEST => {
                let _ours = r.u32()?;
                let kind = r.string()?;
                let want_reply = r.bool()?;
                if kind == b"exit-status" {
                    status = channel::code_of(r.u32()?);
                }
                if want_reply {
                    link.simple(CHANNEL_FAILURE)?;
                }
            }
            GLOBAL_REQUEST => {
                let _name = r.string()?;
                if r.bool()? {
                    link.send(&[REQUEST_FAILURE])?;
                }
            }
            CHANNEL_EOF => {}
            CHANNEL_CLOSE => {
                link.close();
                let _ = link.simple(CHANNEL_CLOSE);
                return Ok(status);
            }
            _ => {}
        }
    }
}

/// Send what is typed: on a terminal key by key, Enter as CR, and `~.`
/// at the start of a line ends ssh; otherwise as it comes, then EOF.
fn type_in(link: &Link, terminal: bool) {
    let mut keys = [0u8; 1024];
    let mut send = Vec::with_capacity(1024);
    // At the start of a line, and having seen ~ there.
    let (mut fresh, mut tilde) = (true, false);
    loop {
        let n = match io::stdin().read(&mut keys) {
            Ok(0) | Err(_) => break,
            Ok(n) => n,
        };
        if !terminal {
            if link.data(&keys[..n], false).is_err() {
                return;
            }
            continue;
        }
        send.clear();
        for &b in &keys[..n] {
            let b = if b == LF { CR } else { b };
            if tilde {
                tilde = false;
                if b == b'.' {
                    let _ = console::set_foreground_w(Some(process::id_w()));
                    let _ = io::stderr().write_all(b"\nConnection closed.\n");
                    process::exit_w(FAILED);
                }
                if b != b'~' {
                    send.push(b'~');
                }
            } else if fresh && b == b'~' {
                tilde = true;
                fresh = false;
                continue;
            }
            send.push(b);
            fresh = b == CR;
        }
        if !send.is_empty() && link.data(&send, false).is_err() {
            return;
        }
    }
    let _ = link.simple(CHANNEL_EOF);
}
