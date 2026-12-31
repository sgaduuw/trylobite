// The session once signed in (RFC 4254): one channel with a shell or the
// command, until it closes. The first thread prints what comes, the other
// sends what is typed.

use options::FAILED;
use options::Options;
use trystd::console;
use trystd::env;
use trystd::io;
use trystd::io::STDERR;
use trystd::io::STDIN;
use trystd::io::STDOUT;
use trystd::process;
use trystd::thread;
use tryssh::channel;
use tryssh::channel::Link;
use tryssh::fault::Fault;
use tryssh::msg::CHANNEL_CLOSE;
use tryssh::msg::CHANNEL_DATA;
use tryssh::msg::CHANNEL_EOF;
use tryssh::msg::CHANNEL_EXTENDED_DATA;
use tryssh::msg::CHANNEL_FAILURE;
use tryssh::msg::CHANNEL_OPEN;
use tryssh::msg::CHANNEL_OPEN_CONFIRMATION;
use tryssh::msg::CHANNEL_REQUEST;
use tryssh::msg::CHANNEL_SUCCESS;
use tryssh::msg::EXT_INFO;
use tryssh::msg::USERAUTH_BANNER;
use tryssh::transport::Receiver;
use tryssh::wire;
use tryssh::wire::Message;
use tryssh::wire::Reader;

const RETURN: Tryte = 13;

// Words of the typing thread's stack.
const STACK: Word = 2187;
static mut TYPING: [Word; STACK] = [0; STACK];

// `link` is to be the static that the program's `thread` gives type_in.
pub fn session(o: Options, link: Option[Link], inout rx: Receiver) -> Result[Word, Fault] {
    match link {
        Some(link) => {
            open(o, link, inout rx)?;
            if o.terminal {
                // Ctrl-C is a key for the other end now.
                let _ = console::free_keys();
            }
            let code = carry(link, inout rx, o.terminal);
            if o.terminal {
                let _ = console::set_foreground(process::id());
            }
            code
        }
        None => Ok(FAILED),
    }
}

fn carry(link: Link, inout rx: Receiver, terminal: bool) -> Result[Word, Fault] {
    // SAFETY: TYPING is that thread's alone, which there is one of.
    let tid = unsafe {
        thread::tst_thread(if terminal { 1 } else { 0 }, builtin::addr(TYPING[STACK - 1]) as Word + 3)
    };
    if tid < 0 {
        return Err(Fault::Call(tid));
    }
    read_out(link, inout rx, terminal)
}

// Open the channel and have the shell or the command started.
fn open(o: Options, link: Link, inout rx: Receiver) -> Result[(), Fault] {
    let mut m = Message::of(CHANNEL_OPEN);
    m.string("session");
    m.u32(0);
    m.u32(channel::WINDOW);
    m.u32(channel::MAX_DATA);
    link.send(m.octets[..])?;
    if reply(link, inout rx)? != CHANNEL_OPEN_CONFIRMATION {
        return Err(Fault::because("server refused a session"));
    }
    let mut r = Reader::new(rx.message(), 1);
    let _ours = r.u32()?;
    link.opened(r.u32()?, r.u32()?, r.u32()?);
    if o.terminal {
        link.request("pty-req", true, terminal()[..])?;
        if reply(link, inout rx)? != CHANNEL_SUCCESS {
            io::eprint("PTY allocation request failed");
        }
    }
    match o.command {
        Some(command) => {
            let mut m = Message::new();
            m.string(wire::as_octets(command[..])[..]);
            link.request("exec", true, m.octets[..])?;
        }
        None => link.request("shell", true, "")?,
    }
    match reply(link, inout rx)? {
        CHANNEL_SUCCESS => Ok(()),
        CHANNEL_FAILURE => Err(Fault::because("server refused to start the program")),
        _ => Err(Fault::because("server sent something before saying the program started")),
    }
}

// What a pty-req says of our terminal: its type, its size in characters and
// in pixels, which it has none of, and no modes.
fn terminal() -> Vec[Tryte] {
    let vars = env::vars();
    let (rows, cols) = io::terminal_size(STDIN).unwrap_or((24, 80));
    let mut m = Message::new();
    match vars.find("TERM") {
        Some(i) => m.string(wire::as_octets(env::value(vars.at(i)))[..]),
        None => m.string("vt100"),
    }
    m.u32(cols);
    m.u32(rows);
    m.u32(0);
    m.u32(0);
    m.string("\0");
    m.octets
}

// Wait for the next reply about the channel, other traffic dealt with:
// OpenSSH's sshd gives a session its window only once the program starts,
// before it says so.
fn reply(link: Link, inout rx: Receiver) -> Result[Tryte, Fault] {
    loop {
        let kind = rx.next()?;
        if !link.passed(rx.message())? && kind != EXT_INFO && kind != USERAUTH_BANNER {
            return Ok(kind);
        }
    }
}

// Print what the session sends, until the channel closes: its exit code.
fn read_out(link: Link, inout rx: Receiver, terminal: bool) -> Result[Word, Fault] {
    // The remote program's exit code, once it says.
    let mut status = FAILED;
    loop {
        let kind = rx.next()?;
        if link.passed(rx.message())? {
            continue;
        }
        match kind {
            CHANNEL_DATA | CHANNEL_EXTENDED_DATA => {
                let data = channel::data_of(rx.message())?;
                link.consumed(data.end - data.start)?;
                let fd = if kind == CHANNEL_DATA { STDOUT } else { STDERR };
                if print_out(fd, data.of(rx.message()), terminal).is_err() {
                    return Ok(FAILED);
                }
            }
            CHANNEL_REQUEST => {
                let mut r = Reader::new(rx.message(), 1);
                let _ours = r.u32()?;
                let ended = r.is_string("exit-status")?;
                let want_reply = r.flag()?;
                if ended {
                    status = channel::code_of(r.u32()?);
                }
                if want_reply {
                    link.simple(CHANNEL_FAILURE)?;
                }
            }
            CHANNEL_CLOSE => {
                link.close();
                let _ = link.simple(CHANNEL_CLOSE);
                return Ok(status);
            }
            _ => {}
        }
    }
}

// Write `data`, a terminal's CR LF as the newline it is here.
fn print_out(fd: Word, data: [Tryte], terminal: bool) -> Result[(), Word] {
    if !terminal {
        return io::write_all(fd, data);
    }
    let mut out: Vec[Tryte] = Vec::new();
    for i in data.indices() {
        if data[i] != RETURN || i + 1 == data.len() || data[i + 1] != '\n' {
            out.push(data[i]);
        }
    }
    io::write_all(fd, out[..])
}

// The typing thread: send what is typed, on a terminal key by key, Enter as
// CR, and `~.` at the start of a line ends ssh; otherwise as it comes, then
// EOF.
pub fn type_in(link: Option[Link], terminal: bool) {
    if let Some(link) = link {
        let mut typed: [Tryte; 1024] = [0; 1024];
        let mut line = Line { fresh: true, tilde: false };
        loop {
            let n = io::read(STDIN, inout typed[..]).unwrap_or(0);
            if n == 0 {
                break;
            }
            let sent = if terminal {
                link.data(line.keys(typed[..n])[..])
            } else {
                link.data(typed[..n])
            };
            if sent.is_err() {
                return;
            }
        }
        let _ = link.simple(CHANNEL_EOF);
    }
}

// Where typing is: at the start of a line, and having seen ~ there.
struct Line { fresh: bool, tilde: bool }

impl Line {
    // What to send for `typed`.
    fn keys(inout self, typed: [Tryte]) -> Vec[Tryte] {
        let mut send: Vec[Tryte] = Vec::new();
        for key in typed {
            let key = if key == '\n' { RETURN } else { key };
            if self.tilde {
                self.tilde = false;
                if key == '.' {
                    let _ = console::set_foreground(process::id());
                    io::eprint("\nConnection closed.");
                    process::exit(FAILED);
                }
                if key != '~' {
                    send.push('~');
                }
            } else if self.fresh && key == '~' {
                self.tilde = true;
                self.fresh = false;
                continue;
            }
            send.push(key);
            self.fresh = key == RETURN;
        }
        send
    }
}
