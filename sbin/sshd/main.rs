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
//!   is none, sshd makes one when its first client connects (not at
//!   start, since it takes a while) and says its fingerprint, which clients
//!   remember (known_hosts) to know it is this machine they reach again.
//! - **Users** are those of /etc/passwd. A client signs in as one with
//!   public-key authentication (RFC 4252, 7), a key whose line is in
//!   the user's AUTHORIZED_KEYS, %h/.ssh/authorized_keys unless -a says
//!   (%h is the user's home, %u their name, as OpenSSH's
//!   AuthorizedKeysFile; root's home is /). The file must be the user's
//!   or root's and writable by no one else, as OpenSSH's StrictModes
//!   has it, or it counts for nothing.
//! - **Passwords** (RFC 4252, 8) are checked as login checks them,
//!   against /etc/shadow (trycrypto::password). As with `login -r`, a
//!   user with no password cannot sign in with one; and root signs in
//!   by key only (OpenSSH's PermitRootLogin prohibit-password). A name
//!   that is no user's costs as long a check as one that is, and both
//!   fail alike. Changing an expired password is not offered.
//! - **After signing in** the connection's process becomes the user for
//!   good (their groups, group id and user id, as login does), goes to
//!   their home and runs their shell from /etc/passwd with USER,
//!   LOGNAME, HOME and SHELL set: what the client sends from then on
//!   reaches nothing that runs as root.
//! - **A session** (RFC 4254) is a shell or one command, `SHELL -c COMMAND`,
//!   on a channel. With a terminal (ssh's pty-req, which it asks for when
//!   run on one) it behaves as telnetd: the shell echoes and edits the
//!   line itself, Enter comes as CR, Ctrl-C is SIGINT to what the shell
//!   runs, and newlines go out as CR LF. Without one, standard input,
//!   output and error are the channel's data and its standard error, as
//!   they are. The program's exit code goes back as its exit-status.
//!
//! The protocol is tryssh's (crates/tryssh): curve25519-sha256,
//! ssh-ed25519 and chacha20-poly1305@openssh.com, on the RustCrypto and
//! dalek crates (crates/trycrypto). One session channel a connection;
//! no port forwarding, agent, X11 or subsystems (sftp).
#![no_std]

extern crate alloc;

use alloc::string::String;
use alloc::sync::Arc;
use alloc::vec::Vec;
use trycrypto::password;
use trystd::fs::File;
use trynum::{B32, Word};
use trystd::net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::process::{Child, ChildStdin, Command, Stdio};
use trystd::users::{self, User};
use trystd::{os, sys};
use tryssh::channel::{self, Link, MAX_DATA, WINDOW};
use tryssh::keys::{self, SigningKey, VerifyingKey};
use tryssh::msg::*;
use tryssh::transport::{self, Receiver, Session};
use tryssh::wire::{Reader, Writer};

trystd::main!(run);

const PORT: Word = Word::new(22);
const HOST_KEY: &str = "/etc/ssh/ssh_host_ed25519_key";
/// Where a user's authorized keys are: %h their home, %u their name.
const AUTHORIZED_KEYS: &str = "%h/.ssh/authorized_keys";
/// A hash checked when there is no user's to check, so that a name
/// that is no one's takes as long to refuse as a wrong password: it is
/// one (ROUNDS rounds), which no password a client sends will match,
/// with a salt and key of zeros.
const NO_HASH: &str = "$pbkdf2-sha256$2000$AAAAAAAAAAAAAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
/// The methods a client may go on with.
const METHODS: &[u8] = b"publickey,password";
/// Mode bits that let someone besides a file's owner change it.
const WRITABLE_BY_OTHERS: B32 = B32::from_u32(0o022);
/// What a connection's thread needs: the curve arithmetic keeps tables of
/// points on the stack.
const STACK: usize = 177_147;
/// Tries at authentication before the connection is dropped.
const MAX_TRIES: usize = 6;
const CR: u8 = 13;
const LF: u8 = 10;
const CTRL_C: u8 = sys::CTRL_C as u8;

fn usage() -> Word {
    Line::new().str("usage: sshd [-p PORT] [-n COUNT] [-h HOSTKEY] [-a AUTHORIZED_KEYS]").eprint();
    Word::new(2)
}

fn run() -> Word {
    thread::with_stack(STACK, serve_all)
}

fn serve_all() -> Word {
    // A pipe or connection whose other end has gone is an error to see,
    // not a signal that ends us.
    let _ = signal::signal_w(sys::word::SIGPIPE, signal::Handler::Catch(|_| {}));
    let (mut port, mut count, mut inetd) = (PORT, None, false);
    let (mut host_key, mut authorized) = (String::from(HOST_KEY), String::from(AUTHORIZED_KEYS));
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == "-i" {
            inetd = true;
            continue;
        }
        let Some(value) = args.next() else {
            return usage();
        };
        // 1 to 65,535, as when they were u16s.
        let number = value.parse().ok().and_then(Word::from_usize).filter(|&v| v > Word::ZERO && v <= Word::new(65_535));
        match (arg, number) {
            ("-p", Some(p)) => port = p,
            ("-n", Some(n)) => count = Some(n),
            ("-h", _) => host_key = String::from(value),
            ("-a", _) => authorized = String::from(value),
            _ => return usage(),
        }
    }
    if inetd {
        let Some(key) = load_host_key(&host_key) else {
            return Word::ONE;
        };
        // One connection, standard input, from the listening sshd.
        let stream = TcpStream::from_fd(trystd::fs::OwnedFd::from_raw_w(sys::word::STDIN));
        let _ = stream.as_fd().set_inherit(false);
        connection(Arc::new(stream), &key, &authorized);
        return Word::ZERO;
    }
    let Some(at) = SocketAddrV4::new_w(Ipv4Addr::UNSPECIFIED, port) else {
        return usage();
    };
    let listener = match TcpListener::bind(at) {
        Ok(l) => l,
        Err(e) => {
            Line::new().str("sshd: port ").emit(port).str(": ").error(&e).eprint();
            return Word::ONE;
        }
    };
    let me = String::from(env::args().next().unwrap_or("sshd"));
    let mut sessions = Vec::new();
    let mut served = Word::ZERO;
    while count.is_none_or(|n| served < n) {
        let (stream, _) = match listener.accept() {
            Ok(c) => c,
            Err(e) => {
                Line::new().str("sshd: ").error(&e).eprint();
                return Word::ONE;
            }
        };
        served += Word::ONE;
        // The host key is made for the first client, not at boot: making
        // one is some 60 million steps, which would hold up the rest of a
        // new machine's boot. It is made here, before any `sshd -i`, so
        // that two first clients cannot make two. Reading one that is
        // there is left to `sshd -i`, which does it anyway.
        if served == Word::ONE && fs::read(&host_key).is_err() && load_host_key(&host_key).is_none() {
            return Word::ONE;
        }
        // Each connection is a process of its own, `sshd -i` with the
        // connection as its standard input; a session needs six
        // descriptors for its pipes, of a process's NDESC.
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
    Word::ZERO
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
    let user = match authenticate(&mut tx, &mut rx, &id, authorized) {
        Ok(user) => user,
        Err((code, why)) => {
            transport::disconnect(&mut tx, code, why);
            return;
        }
    };
    let Some(login) = become_user(&user) else {
        transport::disconnect(&mut tx, DISCONNECT_BY_APPLICATION, "cannot become the user");
        return;
    };
    let link = Arc::new(Link::new(tx));
    if let Err(e) = session(&link, &mut rx, &login) {
        if e.kind() != io::ErrorKind::UnexpectedEof {
            Line::new().str("sshd: ").error(&e).eprint();
        }
    }
}

type Refusal = (B32, &'static str);

fn proto(_: io::Error) -> Refusal {
    (DISCONNECT_PROTOCOL_ERROR, "protocol error")
}

/// The user authentication service (RFC 4252): the user, once the
/// client has signed with one of their authorized keys or given their
/// password.
fn authenticate(tx: &mut transport::Sender, rx: &mut Receiver, id: &[u8; 32], authorized: &str) -> Result<User, Refusal> {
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
        // Each request names its user, who may not be the last's.
        let account = core::str::from_utf8(user).ok().and_then(users::user_by_name);
        let ok = match (method, &account) {
            (b"publickey", Some(a)) => publickey(tx, &mut r, id, a, &keys_file(authorized, a)).map_err(proto)?,
            (b"password", _) => Some(by_password(&mut r, account.as_ref()).map_err(proto)?),
            _ => Some(false),
        };
        match (ok, account) {
            (Some(true), Some(account)) => {
                tx.send(&[USERAUTH_SUCCESS]).map_err(proto)?;
                return Ok(account);
            }
            // Answered already (PK_OK): not a try.
            (None, _) => continue,
            _ => {}
        }
        if method != b"none" {
            tries += 1;
        }
        if tries >= MAX_TRIES {
            return Err((DISCONNECT_NO_MORE_AUTH_METHODS, "too many authentication failures"));
        }
        let mut w = Writer::msg(USERAUTH_FAILURE);
        w.string(METHODS).bool(false);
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
    user: &User,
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
    if !is_authorized(&key, authorized, user) {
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
    message.string(id).byte(USERAUTH_REQUEST).string(user.name.as_bytes()).string(b"ssh-connection");
    message.string(b"publickey").bool(true).string(alg).string(blob);
    Ok(Some(keys::verify(&key, &message.0, sig)))
}

/// A password request: true if it is `account`'s password. Root, a
/// user with no password and a name that is no one's are never let in,
/// but are made to wait as long as a wrong password would.
fn by_password(r: &mut Reader, account: Option<&User>) -> io::Result<bool> {
    let change = r.bool()?;
    let typed = r.string()?;
    let hash = account
        .filter(|a| a.uid != users::ROOT_W)
        .and_then(|a| users::shadow_hash(&a.name))
        .filter(|h| !h.is_empty());
    let good = password::verify(typed, hash.as_deref().unwrap_or(NO_HASH));
    // A new password with the old one is a change, which is not offered.
    Ok(good && hash.is_some() && !change)
}

/// The authorized keys file of `user`: `pattern` with %h their home
/// (/ as nothing, so that root's are /.ssh/...) and %u their name.
fn keys_file(pattern: &str, user: &User) -> String {
    let home = user.home.trim_end_matches('/');
    pattern.replace("%h", home).replace("%u", &user.name)
}

/// A mode, 0 to 0o7777, as the bits it is.
fn mode_bits(mode: Word) -> B32 {
    mode.to_usize().and_then(B32::from_usize).unwrap_or(WRITABLE_BY_OTHERS)
}

/// Whether `key` is among those in `path`, a file `user` or root owns
/// that no one else may write to.
fn is_authorized(key: &VerifyingKey, path: &str, user: &User) -> bool {
    let Ok(meta) = fs::metadata(path) else {
        return false;
    };
    let owner = meta.uid_w();
    if (owner != user.uid && owner != users::ROOT_W) || mode_bits(meta.mode_w()) & WRITABLE_BY_OTHERS != B32::default() {
        Line::new().str("sshd: ").str(path).str(": not trusted: must be ").str(&user.name).str("'s or root's and writable by no one else").eprint();
        return false;
    }
    let Ok(text) = fs::read(path) else {
        return false;
    };
    keys::public_keys(&text).iter().any(|(_, k)| k == key)
}

/// What a signed-in user's session runs as.
struct Login {
    shell: String,
    home: String,
    name: String,
}

/// Become `user` for good, in their home: what their session runs,
/// None if this process cannot become them.
fn become_user(user: &User) -> Option<Login> {
    if users::geteuid_w() != user.uid {
        if let Err(e) = users::become_user(user) {
            Line::new().str("sshd: cannot become ").str(&user.name).str(": ").error(&e).eprint();
            return None;
        }
    }
    let home = if user.home.is_empty() { "/" } else { user.home.as_str() };
    if env::set_current_dir(home).is_err() {
        let _ = env::set_current_dir("/");
    }
    let shell = if user.shell.is_empty() { "/bin/sh" } else { user.shell.as_str() };
    Some(Login { shell: String::from(shell), home: String::from(home), name: user.name.clone() })
}

/// What the session runs, once the client has said.
struct Program {
    pid: Word,
    input: Option<ChildStdin>,
    pty: bool,
}

/// The connection protocol (RFC 4254) for one session channel.
fn session(link: &Arc<Link>, rx: &mut Receiver, login: &Login) -> io::Result<()> {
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
                w.u32(theirs).u32(B32::default()).count(WINDOW).count(MAX_DATA);
                link.send(&w.0)?;
            }
            CHANNEL_REQUEST => {
                let _ours = r.u32()?;
                let kind = r.string()?;
                let want_reply = r.bool()?;
                // The shell's output waits for the reply: the client takes
                // anything else before CHANNEL_SUCCESS as a refusal.
                let mut started = None;
                let ok = match kind {
                    b"pty-req" if program.is_none() => {
                        pty = true;
                        true
                    }
                    b"shell" | b"exec" if program.is_none() => {
                        let command = if kind == b"exec" { Some(r.string()?.to_vec()) } else { None };
                        match start(login, command.as_deref(), pty) {
                            Ok((p, child, out)) => {
                                program = Some(p);
                                started = Some((child, out));
                                true
                            }
                            Err(e) => {
                                Line::new().str("sshd: cannot start ").str(&login.shell).str(": ").error(&e).eprint();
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
                if let Some((child, out)) = started {
                    output = Some(carry_output(link, child, out, pty)?);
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
                    let _ = signal::kill_w(prog.pid, sys::word::SIGHUP);
                }
                if let Some(out) = output.take() {
                    let _ = out.join();
                }
                return Ok(());
            }
            CHANNEL_SUCCESS | CHANNEL_FAILURE | REQUEST_SUCCESS | REQUEST_FAILURE => {}
            _ => {
                // RFC 4253 11.4: the refused packet's sequence number.
                let mut w = Writer::msg(UNIMPLEMENTED);
                w.u32(rx.last_seq());
                link.send(&w.0)?;
            }
        }
    }
}

/// Start the user's shell, or `SHELL -c command`: the program, the child
/// to wait for and the end of the pipe its output comes out of. Nothing
/// reads the pipe yet, see `carry_output`.
fn start(login: &Login, command: Option<&[u8]>, pty: bool) -> io::Result<(Program, Child, File)> {
    // Standard output and error are one pipe, as a terminal would be.
    let (out_read, out_write) = process::pipe()?;
    let _ = out_read.set_inherit(false);
    let err_write = out_write.try_clone()?;
    let mut cmd = Command::new(&login.shell);
    cmd.env("USER", &login.name).env("LOGNAME", &login.name).env("HOME", &login.home).env("SHELL", &login.shell);
    if let Some(c) = command {
        cmd.arg("-c").arg(core::str::from_utf8(c).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "command is not UTF-8"))?);
    }
    let mut child = cmd.stdin(Stdio::piped()).stdout(Stdio::from(out_write)).stderr(Stdio::from(err_write)).spawn()?;
    let program = Program { pid: child.id_w(), input: child.stdin.take(), pty };
    Ok((program, child, File::from_fd(out_read)))
}

/// A thread carrying the child's output to the channel until it ends,
/// then its exit status and the close.
fn carry_output(link: &Arc<Link>, mut child: Child, out: File, pty: bool) -> io::Result<thread::JoinHandle<()>> {
    let link = link.clone();
    thread::Builder::new().stack_size(thread::DEFAULT_STACK).spawn(move || {
        carry(&link, &out, pty);
        let code = match child.wait() {
            Ok(s) => s.code_w().unwrap_or(Word::new(255)),
            Err(_) => Word::new(255),
        };
        let mut status = Writer::new();
        status.u32(channel::status_of(code));
        let _ = link.request(b"exit-status", false, &status.0);
        let _ = link.simple(CHANNEL_EOF);
        let _ = link.simple(CHANNEL_CLOSE);
    })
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
fn interrupt(pid: Word) -> bool {
    let mut any = false;
    for (child, p) in os::processes_w() {
        if p.parent_w() == Some(pid) {
            let _ = signal::kill_w(child, sys::word::SIGINT);
            any = true;
        }
    }
    any
}
