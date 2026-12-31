// The command line of ssh.

use trystd::env;
use trystd::env::Args;
use trystd::io;
use trystd::io::STDIN;
use trystd::net;
use tryssh::files;

pub const PORT: Word = 22; // unless -p says
// What it exits with when it is ssh that failed.
pub const FAILED: Word = 255;

pub struct Options {
    pub host: String,
    pub port: Word,
    pub user: String,
    pub identity: String,
    pub command: Option[String],
    pub terminal: bool,
}

// None for one that is wrong.
pub fn parse(args: Args) -> Option[Options] {
    let vars = env::vars();
    let mut o = Options {
        host: String::new(),
        port: PORT,
        user: match vars.find("USER") {
            Some(i) => String::of(env::value(vars.at(i))),
            None => String::of("root"),
        },
        identity: files::user_file("id_ed25519"),
        command: None,
        terminal: io::is_terminal(STDIN),
    };
    let mut i = 1;
    while i < args.count() {
        let arg = args.at(i);
        i += 1;
        if arg.same("-T") {
            o.terminal = false;
            continue;
        }
        if arg.len() == 0 || arg[0] != '-' {
            let at = arg.position(fn(t) t == '@');
            if let Some(n) = at {
                o.user = String::of(arg[..n]);
            }
            o.host = String::of(arg[at.map(fn(n) n + 1).unwrap_or(0)..]);
            break;
        }
        if i == args.count() {
            return None;
        }
        let value = args.at(i);
        i += 1;
        if arg.same("-p") {
            o.port = net::port(value)?;
        } else if arg.same("-i") {
            o.identity = String::of(value);
        } else if arg.same("-l") {
            o.user = String::of(value);
        } else {
            return None;
        }
    }
    if i < args.count() {
        let mut command = String::of(args.at(i));
        for k in i + 1..args.count() {
            command.append(" ");
            command.append(args.at(k));
        }
        o.command = Some(command);
        o.terminal = false;
    }
    if o.host.len() == 0 { None } else { Some(o) }
}
