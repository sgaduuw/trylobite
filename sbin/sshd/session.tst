// The connection protocol (RFC 4254) for one session channel: a shell or
// a command, which program.tst runs. With a terminal (ssh's pty-req, which
// it asks for when run on one) the shell echoes and edits the line itself,
// Enter comes as CR, Ctrl-C is SIGINT to what the shell runs, and newlines
// go out as CR LF. Without one, standard input, output and error are the
// channel's data as they are. The program's exit code goes back as its
// exit-status.

use layout::SIGHUP;
use allowed::Allowed;
use program;
use program::Program;
use trystd::error;
use trystd::fd;
use trystd::signal;
use trystd::thread;
use trystd::users;
use trystd::users::Row;
use trystd::users::Table;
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
use tryssh::msg::CHANNEL_OPEN_FAILURE;
use tryssh::msg::CHANNEL_REQUEST;
use tryssh::msg::CHANNEL_SUCCESS;
use tryssh::msg::OPEN_ADMINISTRATIVELY_PROHIBITED;
use tryssh::msg::OPEN_UNKNOWN_CHANNEL_TYPE;
use tryssh::msg::REQUEST_FAILURE;
use tryssh::msg::REQUEST_SUCCESS;
use tryssh::msg::UNIMPLEMENTED;
use tryssh::transport::Receiver;
use tryssh::wire::Message;
use tryssh::wire::Reader;

// Serve the session of `user`, a line of `known`, whom this process runs
// as and who may do what `allowed` says. `link` is to be the static that the
// program's `thread` gives program::carry_output.
pub fn session(
    link: Option[Link],
    inout rx: Receiver,
    known: Table,
    user: Row,
    allowed: Allowed,
) -> Result[(), Fault] {
    match link {
        Some(link) => serve(link, inout rx, known, user, allowed),
        None => Ok(()),
    }
}

fn serve(
    link: Link,
    inout rx: Receiver,
    known: Table,
    user: Row,
    allowed: Allowed,
) -> Result[(), Fault] {
    let mut open = false;
    let mut terminal = false;
    let mut program: Option[Program] = None;
    let mut input: Option[Word] = None; // the pipe to it, until its EOF
    let mut output: Option[Word] = None; // the thread
    loop {
        let kind = rx.next()?;
        if link.passed(rx.message())? {
            continue;
        }
        let m = rx.message();
        let mut r = Reader::new(m, 1);
        match kind {
            CHANNEL_OPEN => {
                let session = r.is_string("session")?;
                let (theirs, window, most) = (r.u32()?, r.u32()?, r.u32()?);
                if !session || open {
                    link.send(refused(theirs, open)[..])?;
                    continue;
                }
                open = true;
                link.opened(theirs, window, most);
                let mut m = Message::of(CHANNEL_OPEN_CONFIRMATION);
                m.u32(theirs);
                m.u32(0);
                m.u32(channel::WINDOW);
                m.u32(channel::MAX_DATA);
                link.send(m.octets[..])?;
            }
            CHANNEL_REQUEST => {
                let _ours = r.u32()?;
                let asked = r.string()?.of(m);
                let want_reply = r.flag()?;
                let mut started: Option[Program] = None;
                let ok = if asked.same("window-change") {
                    true // a terminal's new size: nothing here follows it yet
                } else if !open || program.is_some() {
                    false
                } else if asked.same("pty-req") {
                    terminal = allowed.terminal;
                    terminal
                } else if asked.same("shell") || asked.same("exec") {
                    let command = if asked.same("exec") { Some(r.string()?) } else { None };
                    match program::start(known, user, command, m, allowed.command, terminal) {
                        Ok((p, pipe)) => {
                            started = Some(p);
                            program = Some(p);
                            input = Some(pipe);
                        }
                        Err(e) => error::because(
                            "sshd",
                            format("cannot start {}", known.field(user, users::SHELL))[..],
                            error::words(e)[..],
                        ),
                    }
                    started.is_some()
                } else {
                    false
                };
                if want_reply {
                    link.simple(if ok { CHANNEL_SUCCESS } else { CHANNEL_FAILURE })?;
                }
                // Only now, as the client takes anything else before
                // CHANNEL_SUCCESS as a refusal.
                if let Some(p) = started {
                    output = Some(program::start_carrying(p).map_err(fn(e) Fault::Call(e))?);
                }
            }
            CHANNEL_DATA | CHANNEL_EXTENDED_DATA => {
                let data = channel::data_of(m)?;
                link.consumed(data.end - data.start)?;
                if let (Some(p), Some(pipe)) = (program, input) {
                    p.type_in(pipe, data.of(m));
                }
            }
            CHANNEL_EOF => {
                if let Some(pipe) = input.take() {
                    fd::close(pipe);
                }
            }
            CHANNEL_CLOSE => {
                link.close();
                if let Some(p) = program {
                    // It may still run: the client is gone.
                    let _ = signal::kill(p.pid, SIGHUP);
                }
                if let Some(tid) = output {
                    let _ = thread::join(tid);
                }
                return Ok(());
            }
            CHANNEL_SUCCESS | CHANNEL_FAILURE | REQUEST_SUCCESS | REQUEST_FAILURE => {}
            _ => {
                // RFC 4253 11.4: the refused packet's sequence number.
                let mut m = Message::of(UNIMPLEMENTED);
                m.u32(rx.last_seq());
                link.send(m.octets[..])?;
            }
        }
    }
}

// The answer to a channel there is not to be: a second one, or none of a
// session.
fn refused(theirs: Word, second: bool) -> Vec[Tryte] {
    let mut m = Message::of(CHANNEL_OPEN_FAILURE);
    m.u32(theirs);
    m.u32(if second { OPEN_ADMINISTRATIVELY_PROHIBITED } else { OPEN_UNKNOWN_CHANNEL_TYPE });
    m.string("one session a connection");
    m.string("");
    m.octets
}
