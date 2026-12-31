// sshd [-p PORT] [-n COUNT] [-h HOSTKEY] [-a AUTHORIZED_KEYS]: the SSH
// server. It takes connections on port 22, or PORT, and gives each
// client that proves it holds an authorized key a shell, /bin/sh, or
// runs the command it asks for, as OpenSSH's sshd does: OpenSSH's ssh,
// on the host through `detrytus run --net user --forward 2222:22`
// (`ssh -p 2222 root@localhost`), or bin/ssh from another machine.
//
// With -n it serves COUNT connections and exits once they have ended;
// without, it serves for ever.
//
// - **The host key** is HOSTKEY, /etc/ssh/ssh_host_ed25519_key unless -h
//   says, an Ed25519 key in OpenSSH's format (bin/ssh-keygen). When there
//   is none, sshd makes one when its first client connects (not at
//   start, since it takes a while) and says its fingerprint, which clients
//   remember (known_hosts) to know it is this machine they reach again.
// - **Users** are those of /etc/passwd, who sign in with a key or a
//   password (auth.tst). AUTHORIZED_KEYS is where a user's keys are,
//   with what each may be used for (allowed.tst),
//   %h/.ssh/authorized_keys unless -a says: %h is the user's home, %u
//   their name, as in OpenSSH's AuthorizedKeysFile; root's home is /.
// - **After signing in** the connection's process becomes the user for
//   good (their groups, group id and user id, as login does), goes to
//   their home and runs their shell from /etc/passwd with USER,
//   LOGNAME, HOME and SHELL set: what the client sends from then on
//   reaches nothing that runs as root.
// - **A client that does not sign in** is dropped after SIGN_IN_LIMIT, as
//   by OpenSSH's LoginGraceTime: the port holds few connections, and those
//   that say nothing would keep everyone else out.
// - **A session** (RFC 4254, session.tst) is a shell or one command,
//   `SHELL -c COMMAND`, on a channel.
//
// The protocol is tryssh's (tryst/tryssh): curve25519-sha256,
// ssh-ed25519 and chacha20-poly1305@openssh.com. One session channel a
// connection; no port forwarding, agent, X11 or subsystems (sftp).
//
// Each connection is a process of its own, `sshd -i FD -r ADDRESS -h HOSTKEY
// -a AUTHORIZED_KEYS` with the connection from ADDRESS as descriptor FD,
// which a key may be only for some of (allowed.tst): a session needs
// several more, of a process's NDESC, and becomes another user.

mod allowed;
mod auth;
mod hostkey;
mod program;
mod session;

use layout::SIGPIPE;
use layout::ST_ZOMBIE;
use trystd::env;
use trystd::env::Args;
use trystd::error;
use trystd::fd;
use trystd::fs;
use trystd::io;
use trystd::io::STDERR;
use trystd::net;
use trystd::net::Address;
use trystd::os;
use trystd::process;
use trystd::signal;
use trystd::thread;
use trystd::time;
use trystd::users;
use trystd::users::Row;
use trystd::users::Table;
use tryssh::channel::Link;
use tryssh::fault::Fault;
use tryssh::kex;
use tryssh::keys::Key;
use tryssh::msg::DISCONNECT_BY_APPLICATION;

// How long a client may take to sign in, in nanoseconds: ten minutes of
// real time, not of ticks, which a busy machine counts many times faster.
const SIGN_IN_LIMIT: DWord = 600000000000;

// Words of the stack of the thread that holds clients to it, which uses
// half: `eprint` 89 of them, for its line.
const STACK: Word = 243;
static mut WATCHING: [Word; STACK] = [0; STACK];
static SIGNED_IN: AtomicWord = AtomicWord::new(0);

// What `thread` is started with for that; program.tst has CARRY_OUTPUT.
const WATCH_SIGN_IN: Word = 1;

struct Options {
    port: Word,
    count: Option[Word], // how many connections to serve
    fd: Option[Word],    // the one connection to serve, for the listening sshd
    peer: Option[Address], // where that one is from
    host_key: String,
    authorized: String,
}

// Set before program.tst's thread starts, and for as long as sshd runs.
static mut LINK: Option[Link] = None;

pub fn thread(arg: Word) -> Word {
    if arg == WATCH_SIGN_IN {
        time::sleep_nanos(SIGN_IN_LIMIT);
        // Ending the process closes the connection, wherever the client keeps
        // the first thread waiting. The IP server gives one whose client
        // makes no room for what is to be sent five minutes more.
        if SIGNED_IN.load(Order::Acquire) == 0 {
            io::eprint("sshd: a client did not sign in in time");
            process::exit(1);
        }
        return 0;
    }
    // SAFETY: LINK does not change any more but behind its locks.
    unsafe { program::carry_output(LINK) };
    0
}

pub fn run(argc: Word, argv: Word) -> Word {
    // A pipe or connection whose other end has gone is an error to see,
    // not a signal that ends us.
    let _ = signal::catch(SIGPIPE);
    let args = env::args(argc, argv);
    let o = match options(args) {
        Some(o) => o,
        None => {
            io::eprint("usage: sshd [-p PORT] [-n COUNT] [-h HOSTKEY] [-a AUTHORIZED_KEYS]");
            return 2;
        }
    };
    match o.fd {
        Some(fd) => connection(fd, o),
        None => match listen(args.at(0), o) {
            Ok(_) => 0,
            Err(e) => {
                error::failed("sshd", e);
                1
            }
        },
    }
}

fn options(args: Args) -> Option[Options] {
    let mut o = Options {
        port: 22,
        count: None,
        fd: None,
        peer: None,
        host_key: String::of("/etc/ssh/ssh_host_ed25519_key"),
        authorized: String::of("%h/.ssh/authorized_keys"),
    };
    let mut i = 1;
    while i < args.count() {
        if i + 1 == args.count() {
            return None;
        }
        let option = args.at(i);
        let value = args.at(i + 1);
        if option.same("-p") {
            o.port = net::port(value)?;
        } else if option.same("-n") {
            o.count = Some(parse_word(value).filter(fn(n) n > 0)?);
        } else if option.same("-h") {
            o.host_key = String::of(value);
        } else if option.same("-a") {
            o.authorized = String::of(value);
        } else if option.same("-i") {
            o.fd = Some(parse_word(value)?);
        } else if option.same("-r") {
            o.peer = Some(Address::parse(value)?);
        } else {
            return None;
        }
        i += 2;
    }
    Some(o)
}

// Give each connection to an sshd of its own, `me`.
fn listen(me: [Tryte], o: Options) -> Result[(), Word] {
    if let Err(e) = net::listen(o.port, 0) {
        error::complain("sshd", format("port {}", o.port)[..], e);
        process::exit(1);
    }
    let mut sessions: Vec[Word] = Vec::new();
    let mut served = 0;
    while o.count.is_none_or(fn(n) served < n) {
        let (stream, client) = net::accept()?;
        // Those that have ended give their place in the process table back
        // now. There are never more of them than connections the port may
        // hold, LISTEN_DEFAULT, so nothing has to wait for them meanwhile.
        sessions.retain(fn(pid) !has_ended(pid));
        served += 1;
        // The host key is made for the first client, not at boot, where it
        // would hold up the rest of a new machine's. It is made here,
        // before any `sshd -i`, so that two first clients cannot make two.
        // Reading one that is there is left to `sshd -i`, which does it
        // anyway.
        if served == 1 && fs::stat(o.host_key[..]).is_err() && hostkey::load(o.host_key[..]).is_none() {
            process::exit(1);
        }
        match start(me, stream.fd(), client.address, o) {
            Ok(pid) => sessions.push(pid),
            Err(e) => error::complain("sshd", me, e),
        }
    }
    net::listen(0, 0)?;
    for pid in sessions[..] {
        let _ = process::wait(pid, false);
    }
    Ok(())
}

// Whether child `pid` has ended, and if so it is waited for.
fn has_ended(pid: Word) -> bool {
    os::process(pid).is_none_or(fn(p) p.state() == ST_ZOMBIE) && process::wait(pid, false).is_ok()
}

fn start(me: [Tryte], fd: Word, peer: Address, o: Options) -> Result[Word, Word] {
    // The IP server gives a connection marked not to be inherited.
    fd::lend(fd)?;
    let mut args = format("{}\0-i\0{}\0-r\0{}\0", me, fd, peer);
    write(inout args, "-h\0{}\0-a\0{}\0", o.host_key, o.authorized);
    process::start(args[..])
}

// One client on descriptor `given`, from the key exchange to the end of its
// session.
fn connection(given: Word, o: Options) -> Word {
    let key = match hostkey::load(o.host_key[..]) {
        Some(key) => key,
        None => return 1,
    };
    // Out of the way of the standard descriptors, which the program gets.
    // `given` may be one, as svcd starts sshd without a standard input: it
    // stays open then, so that no pipe of program.tst's gets its number.
    let fd = match fd::park(given) {
        Ok(fd) => fd,
        Err(e) => {
            error::failed("sshd", e);
            return 1;
        }
    };
    if given > STDERR {
        fd::close(given);
    }
    match serve(fd, key, o) {
        Ok(_) | Err(Fault::Closed) => {}
        Err(why) => io::eprint(format("sshd: {}", why)[..]),
    }
    0
}

fn serve(fd: Word, key: Key, o: Options) -> Result[(), Fault] {
    // SAFETY: WATCHING is that thread's alone.
    let tid = unsafe {
        thread::tst_thread(WATCH_SIGN_IN, builtin::addr(WATCHING[STACK - 1]) as Word + 3)
    };
    if tid < 0 {
        return Err(Fault::Call(tid));
    }
    let session = kex::server(fd, key)
        .map_err(fn(why) Fault::Protocol(format("key exchange: {}", why)))?;
    let id = session.id;
    let mut tx = session.tx;
    let mut rx = session.rx;
    let known = users::users();
    let signed_in = auth::sign_in(inout tx, inout rx, id, known, o.authorized[..], o.peer);
    let (user, allowed) = match signed_in {
        Ok(got) => got,
        Err(refusal) => {
            tx.disconnect(refusal.code, refusal.why[..]);
            return Ok(());
        }
    };
    SIGNED_IN.store(1, Order::Release);
    if !become(known, user) {
        tx.disconnect(DISCONNECT_BY_APPLICATION, "cannot become the user");
        return Ok(());
    }
    // SAFETY: no other thread looks at LINK yet, and once program.tst's does
    // it changes only behind its locks.
    unsafe {
        LINK = Some(Link::new(tx));
        session::session(LINK, inout rx, known, user, allowed)
    }
}

// Become `user` for good, in their home: false if this process cannot.
fn become(known: Table, user: Row) -> bool {
    if users::own().euid() != known.number(user, users::ID) {
        if let Err(e) = trystd::session::become(known, user) {
            let name = known.field(user, users::NAME);
            error::because("sshd", format("cannot become {}", name)[..], error::words(e)[..]);
            return false;
        }
    }
    // A user with no home goes to /, as one whose home is not there.
    if fs::change_dir(known.field(user, users::HOME)).is_err() {
        let _ = fs::change_dir("/");
    }
    true
}
