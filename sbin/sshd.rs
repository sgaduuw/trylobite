//! sshd [-p PORT] [-n COUNT] [-h HOSTKEY] [-a AUTHORIZED_KEYS]: the SSH
//! server. It takes connections on port 22, or PORT, and gives each
//! client that proves it holds an authorized key a shell, /bin/sh, or
//! runs the command it asks for, as OpenSSH's sshd does: OpenSSH's ssh,
//! on the host through `detrytus run --net user --forward 2222:22`
//! (`ssh -p 2222 root@localhost`), or bin/ssh from another machine.
//!
//! With -n it serves COUNT connections and exits once they have ended;
//! without, it serves for ever.
//!
//! - **The host key** is HOSTKEY, /etc/ssh/ssh_host_ed25519_key unless -h
//!   says, an Ed25519 key in OpenSSH's format (bin/ssh-keygen). When there
//!   is none, sshd makes one and says its fingerprint, which clients
//!   remember (known_hosts) to know it is this machine they reach again.
//! - **Users.** There is one user, root, until the machine has more:
//!   other names are refused. A client signs in with public-key
//!   authentication (RFC 4252, 7), a key whose line is in
//!   AUTHORIZED_KEYS, ~/.ssh/authorized_keys unless -a says (root's home
//!   is /). There are no passwords yet.
//! - **A session** (RFC 4254) is a shell or one command, `sh -c COMMAND`,
//!   on a channel. With a terminal (ssh's pty-req, which it asks for when
//!   run on one) it behaves as telnetd: the shell echoes and edits the
//!   line itself, Enter comes as CR, Ctrl-C is SIGINT to what the shell
//!   runs, and newlines go out as CR LF. Without one, standard input,
//!   output and error are the channel's data and its standard error, as
//!   they are. The program's exit code goes back as its exit-status.
//!
//! The protocol is tryssh's (lib/rust/tryssh): curve25519-sha256,
//! ssh-ed25519 and chacha20-poly1305@openssh.com, on the RustCrypto and
//! dalek crates (lib/rust/trycrypto). One session channel a connection;
//! no port forwarding, agent, X11 or subsystems (sftp).
#![no_std]

extern crate alloc;

use alloc::sync::Arc;
use alloc::vec::Vec;
use trystd::fs::File;
use trystd::net::{Ipv4Addr, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::process::{ChildStdin, Command, Stdio};
use trystd::{os, sys};
use tryssh::channel::{self, Link, MAX_DATA, WINDOW};
use tryssh::keys::{self, SigningKey, VerifyingKey};
use tryssh::msg::*;
use tryssh::transport::{self, Receiver, Session};
use tryssh::wire::{Reader, Writer};

trystd::main!(run);

const PORT: u16 = 22;
const HOST_KEY: &str = "/etc/ssh/ssh_host_ed25519_key";
/// What a connection's thread needs: the curve arithmetic keeps tables of
/// points on the stack.
const STACK: usize = 177_147;
/// Tries at authentication before the connection is dropped.
const MAX_TRIES: u32 = 6;
const CR: u8 = 13;
const LF: u8 = 10;
const CTRL_C: u8 = sys::CTRL_C as u8;

fn usage() -> i32 {
    Line::new().str("usage: sshd [-p PORT] [-n COUNT] [-h HOSTKEY] [-a AUTHORIZED_KEYS]").eprint();
    2
}

fn run() -> i32 {
    thread::with_stack(STACK, serve_all)
}

fn serve_all() -> i32 {
    // A pipe or connection whose other end has gone is an error to see,
    // not a signal that ends us.
    let _ = signal::signal(signal::SIGPIPE, signal::Handler::Catch(|_| {}));
    let (mut port, mut count, mut inetd) = (PORT, None, false);
    let (mut host_key, mut authorized) = (String::from(HOST_KEY), tryssh::user_file("authorized_keys"));
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == "-i" {
            inetd = true;
            continue;
        }
        let Some(value) = args.next() else {
            return usage();
        };
        let number = value.parse::<u16>().ok().filter(|&v| v > 0);
        match (arg, number) {
            ("-p", Some(p)) => port = p,
            ("-n", Some(n)) => count = Some(n),
            ("-h", _) => host_key = String::from(value),
            ("-a", _) => authorized = String::from(value),
            _ => return usage(),
        }
    }
    let Some(key) = load_host_key(&host_key) else {
        return 1;
    };
    if inetd {
        // One connection, standard input, from the listening sshd.
        let stream = TcpStream::from_fd(trystd::fs::OwnedFd::from_raw(sys::STDIN));
        let _ = stream.as_fd().set_inherit(false);
        connection(Arc::new(stream), &key, &authorized);
        return 0;
    }
    drop(key);
    let listener = match TcpListener::bind((Ipv4Addr::UNSPECIFIED, port)) {
        Ok(l) => l,
        Err(e) => {
            Line::new().str("sshd: port ").num(port as i64).str(": ").error(&e).eprint();
            return 1;
        }
    };
    let me = String::from(env::args().next().unwrap_or("sshd"));
    let mut sessions = Vec::new();
    let mut served = 0;
    while count.is_none_or(|n| served < n) {
        let (stream, _) = match listener.accept() {
            Ok(c) => c,
            Err(e) => {
                Line::new().str("sshd: ").error(&e).eprint();
                return 1;
            }
        };
        served += 1;
        // Each connection is a process of its own, `sshd -i` with the
        // connection as its standard input: a process has NDESC (9)
        // descriptors, and a session needs six for its pipes.
        // The IP server gives a connection marked not to be inherited.
        let _ = stream.as_fd().set_inherit(true);
        let child = Command::new(&me)
            .args(["-i", "-h", &host_key, "-a", &authorized])
            .stdin(Stdio::from(stream.into_fd()))
            .spawn();
        match child {
            Ok(mut c) => {
                // Waited for, so that its slot goes back when it ends.
                let waiter = thread::spawn(move || {
                    let _ = c.wait();
                });
                if count.is_some() {
                    sessions.push(waiter);
                }
            }
            Err(e) => {
                Line::new().str("sshd: ").str(&me).str(": ").error(&e).eprint();
            }
        }
    }
    drop(listener);
    for session in sessions {
        let _ = session.join();
    }
    0
}

/// The host key at `path`, made there if there is none.
fn load_host_key(path: &str) -> Option<SigningKey> {
    match fs::read(path) {
        Ok(text) => match keys::read_private(&text) {
            Ok((key, _)) => Some(key),
            Err(e) => {
                Line::new().str("sshd: ").str(path).str(": ").error(&e).eprint();
                None
            }
        },
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            let key = keys::generate();
            if let Err(e) = tryssh::save_key(path, &key, "root@trylobite") {
                Line::new().str("sshd: ").str(path).str(": ").error(&e).eprint();
                return None;
            }
            let mut line = Line::new();
            line.str("sshd: made host key ").str(&keys::fingerprint(&key.verifying_key()));
            line.eprint();
            Some(key)
        }
        Err(e) => {
            Line::new().str("sshd: ").str(path).str(": ").error(&e).eprint();
            None
        }
    }
}

/// One client, from the key exchange to the end of its session.
fn connection(stream: Arc<TcpStream>, key: &SigningKey, authorized: &str) {
    let Session { mut tx, mut rx, id } = match transport::server(stream, key) {
        Ok(s) => s,
        Err(e) => {
            Line::new().str("sshd: key exchange: ").error(&e).eprint();
            return;
        }
    };
    if let Err((code, why)) = authenticate(&mut tx, &mut rx, &id, authorized) {
        transport::disconnect(&mut tx, code, why);
        return;
    }
    let link = Arc::new(Link::new(tx));
    if let Err(e) = session(&link, &mut rx) {
        if e.kind() != io::ErrorKind::UnexpectedEof {
            Line::new().str("sshd: ").error(&e).eprint();
        }
    }
}

type Refusal = (u32, &'static str);

fn proto(_: io::Error) -> Refusal {
    (DISCONNECT_PROTOCOL_ERROR, "protocol error")
}

/// The user authentication service (RFC 4252): Ok once the client has
/// signed with an authorized key.
fn authenticate(tx: &mut transport::Sender, rx: &mut Receiver, id: &[u8; 32], authorized: &str) -> Result<(), Refusal> {
    let p = rx.next().map_err(proto)?;
    let mut r = Reader::new(&p[1..]);
    if p[0] != SERVICE_REQUEST || r.string().map_err(proto)? != b"ssh-userauth" {
        return Err((DISCONNECT_SERVICE_NOT_AVAILABLE, "only ssh-userauth"));
    }
    let mut w = Writer::msg(SERVICE_ACCEPT);
    w.string(b"ssh-userauth");
    tx.send(&w.0).map_err(proto)?;
    let mut tries = 0;
    loop {
        let p = rx.next().map_err(proto)?;
        if p[0] != USERAUTH_REQUEST {
            return Err((DISCONNECT_PROTOCOL_ERROR, "expected an authentication request"));
        }
        let mut r = Reader::new(&p[1..]);
        let user = r.string().map_err(proto)?;
        let service = r.string().map_err(proto)?;
        let method = r.string().map_err(proto)?;
        if service != b"ssh-connection" {
            return Err((DISCONNECT_SERVICE_NOT_AVAILABLE, "only ssh-connection"));
        }
        let ok = match method {
            b"publickey" if user == b"root" => publickey(tx, &mut r, id, user, authorized).map_err(proto)?,
            _ => Some(false),
        };
        match ok {
            Some(true) => {
                tx.send(&[USERAUTH_SUCCESS]).map_err(proto)?;
                return Ok(());
            }
            // Answered already (PK_OK): not a try.
            None => continue,
            Some(false) => {}
        }
        if method != b"none" {
            tries += 1;
        }
        if tries >= MAX_TRIES {
            return Err((DISCONNECT_NO_MORE_AUTH_METHODS, "too many authentication failures"));
        }
        let mut w = Writer::msg(USERAUTH_FAILURE);
        w.string(b"publickey").bool(false);
        tx.send(&w.0).map_err(proto)?;
    }
}

/// A publickey request: Some(true) when signed by an authorized key,
/// None when it only asked whether the key would do and it would (PK_OK
/// sent), Some(false) otherwise.
fn publickey(
    tx: &mut transport::Sender,
    r: &mut Reader,
    id: &[u8; 32],
    user: &[u8],
    authorized: &str,
) -> io::Result<Option<bool>> {
    let signed = r.bool()?;
    let alg = r.string()?;
    let blob = r.string()?;
    if alg != keys::ED25519 {
        return Ok(Some(false));
    }
    let Ok(key) = keys::parse_public_blob(blob) else {
        return Ok(Some(false));
    };
    if !is_authorized(&key, authorized) {
        return Ok(Some(false));
    }
    if !signed {
        let mut w = Writer::msg(USERAUTH_PK_OK);
        w.string(alg).string(blob);
        tx.send(&w.0)?;
        return Ok(None);
    }
    let sig = r.string()?;
    let mut message = Writer::new();
    message.string(id).byte(USERAUTH_REQUEST).string(user).string(b"ssh-connection");
    message.string(b"publickey").bool(true).string(alg).string(blob);
    Ok(Some(keys::verify(&key, &message.0, sig)))
}

fn is_authorized(key: &VerifyingKey, path: &str) -> bool {
    let Ok(text) = fs::read(path) else {
        return false;
    };
    keys::public_keys(&text).iter().any(|(_, k)| k == key)
}

/// What the session runs, once the client has said.
struct Program {
    pid: u32,
    input: Option<ChildStdin>,
    pty: bool,
}

/// The connection protocol (RFC 4254) for one session channel.
fn session(link: &Arc<Link>, rx: &mut Receiver) -> io::Result<()> {
    let mut pty = false;
    let mut program: Option<Program> = None;
    let mut open = false;
    let mut output = None;
    loop {
        let p = rx.next()?;
        let mut r = Reader::new(&p[1..]);
        match p[0] {
            GLOBAL_REQUEST => {
                let _name = r.string()?;
                if r.bool()? {
                    link.send(&[REQUEST_FAILURE])?;
                }
            }
            CHANNEL_OPEN => {
                let kind = r.string()?;
                let (theirs, window, max) = (r.u32()?, r.u32()?, r.u32()?);
                if kind != b"session" || open {
                    let mut w = Writer::msg(CHANNEL_OPEN_FAILURE);
                    let why = if open { OPEN_ADMINISTRATIVELY_PROHIBITED } else { OPEN_UNKNOWN_CHANNEL_TYPE };
                    w.u32(theirs).u32(why).string(b"one session a connection").string(b"");
                    link.send(&w.0)?;
                    continue;
                }
                open = true;
                link.opened(theirs, window, max);
                let mut w = Writer::msg(CHANNEL_OPEN_CONFIRMATION);
                w.u32(theirs).u32(0).u32(WINDOW).u32(MAX_DATA);
                link.send(&w.0)?;
            }
            CHANNEL_REQUEST => {
                let _ours = r.u32()?;
                let kind = r.string()?;
                let want_reply = r.bool()?;
                let ok = match kind {
                    b"pty-req" if program.is_none() => {
                        pty = true;
                        true
                    }
                    b"shell" | b"exec" if program.is_none() => {
                        let command = if kind == b"exec" { Some(r.string()?.to_vec()) } else { None };
                        match start(link, command.as_deref(), pty) {
                            Ok((p, out)) => {
                                program = Some(p);
                                output = Some(out);
                                true
                            }
                            Err(e) => {
                                Line::new().str("sshd: cannot start /bin/sh: ").error(&e).eprint();
                                false
                            }
                        }
                    }
                    // A terminal's new size: nothing here follows it yet.
                    b"window-change" => true,
                    _ => false,
                };
                if want_reply {
                    let mut w = Writer::msg(if ok { CHANNEL_SUCCESS } else { CHANNEL_FAILURE });
                    w.u32(link.remote());
                    link.send(&w.0)?;
                }
            }
            CHANNEL_DATA | CHANNEL_EXTENDED_DATA => {
                let (_, _, data) = channel::parse_data(&p)?;
                link.consumed(data.len())?;
                if let Some(prog) = &mut program {
                    type_in(prog, &data);
                }
            }
            CHANNEL_WINDOW_ADJUST => {
                let _ours = r.u32()?;
                link.adjust(r.u32()?);
            }
            CHANNEL_EOF => {
                if let Some(prog) = &mut program {
                    prog.input = None;
                }
            }
            CHANNEL_CLOSE => {
                link.close();
                if let Some(prog) = &program {
                    // It may still run: the client is gone.
                    let _ = signal::kill(prog.pid as i32, signal::SIGHUP);
                }
                if let Some(out) = output.take() {
                    let _ = out.join();
                }
                return Ok(());
            }
            CHANNEL_SUCCESS | CHANNEL_FAILURE | REQUEST_SUCCESS | REQUEST_FAILURE => {}
            other => {
                let mut w = Writer::msg(UNIMPLEMENTED);
                w.u32(other as u32);
                link.send(&w.0)?;
            }
        }
    }
}

/// Start the shell, or `sh -c command`, and a thread carrying its output
/// to the channel until it ends.
fn start(link: &Arc<Link>, command: Option<&[u8]>, pty: bool) -> io::Result<(Program, thread::JoinHandle<()>)> {
    // Standard output and error are one pipe, as a terminal would be:
    // a process has NDESC (9) descriptors, and a second pipe, with the
    // spares spawn keeps, would take more.
    let (out_read, out_write) = process::pipe()?;
    let _ = out_read.set_inherit(false);
    let err_write = out_write.try_clone()?;
    let mut cmd = Command::new("sh");
    if let Some(c) = command {
        cmd.arg("-c").arg(core::str::from_utf8(c).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "command is not UTF-8"))?);
    }
    let mut child = cmd.stdin(Stdio::piped()).stdout(Stdio::from(out_write)).stderr(Stdio::from(err_write)).spawn()?;
    let program = Program { pid: child.id(), input: child.stdin.take(), pty };
    let link = link.clone();
    let out = File::from_fd(out_read);
    let handle = thread::Builder::new()
        .stack_size(thread::DEFAULT_STACK)
        .spawn(move || {
            carry(&link, &out, pty);
            let code = match child.wait() {
                Ok(s) => s.code().unwrap_or(255),
                Err(_) => 255,
            };
            let mut status = Writer::new();
            status.u32(code as u32);
            let _ = link.request(b"exit-status", false, &status.0);
            let _ = link.simple(CHANNEL_EOF);
            let _ = link.simple(CHANNEL_CLOSE);
        })
        ?;
    Ok((program, handle))
}

/// Carry what the program writes on `from` to the channel, newlines as
/// CR LF for a terminal, until it ends.
fn carry(link: &Link, from: &File, crlf: bool) {
    let mut buf = [0u8; 2048];
    let mut out = Vec::with_capacity(4096);
    let mut from = from;
    loop {
        let n = match from.read(&mut buf) {
            Ok(0) | Err(_) => return,
            Ok(n) => n,
        };
        out.clear();
        for &b in &buf[..n] {
            if crlf && b == LF {
                out.push(CR);
            }
            out.push(b);
        }
        if link.data(&out, false).is_err() {
            return;
        }
    }
}

/// Pass what the client types to the program: on a terminal, Ctrl-C is
/// SIGINT to what the shell runs (or the key, at the prompt), and CR LF
/// is one Enter.
fn type_in(prog: &mut Program, data: &[u8]) {
    let Some(input) = &mut prog.input else {
        return;
    };
    if !prog.pty {
        let _ = input.write_all(data);
        return;
    }
    let mut keys = Vec::with_capacity(data.len());
    let mut last = 0;
    for &b in data {
        match b {
            LF if last == CR => {}
            CTRL_C => {
                if !interrupt(prog.pid) {
                    keys.push(b);
                }
            }
            _ => keys.push(b),
        }
        last = b;
    }
    let _ = input.write_all(&keys);
}

/// Send SIGINT to what shell `pid` runs: false if it runs nothing.
fn interrupt(pid: u32) -> bool {
    let mut any = false;
    for (child, p) in os::processes() {
        if p.parent == Some(pid) {
            let _ = signal::kill(child as i32, sys::SIGINT);
            any = true;
        }
    }
    any
}
