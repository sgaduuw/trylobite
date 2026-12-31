// ssh-keygen [-f FILE] [-C COMMENT] | ssh-keygen -l|-y -f FILE: make an
// Ed25519 key pair for ssh and sshd, or show one, as OpenSSH's
// ssh-keygen does (its `-t ed25519`, with no passphrase).
//
// Without -l or -y it makes a new key from the machine's entropy
// source: the private key at FILE (~/.ssh/id_ed25519 unless -f says),
// readable by its owner alone, in OpenSSH's own format, and its public
// key line at FILE.pub, to put in a server's authorized_keys. It will
// not replace a key that is there. The comment is COMMENT, or
// root@trylobite.
//
// -l prints a key's fingerprint, its size and type around it; -y the
// public key line of a private key. FILE may be either half for -l.

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::io::STDOUT;
use tryssh::fault::Fault;
use tryssh::files;
use tryssh::keys;
use tryssh::keys::Key;
use tryssh::private;

enum Mode { New, Fingerprint, Public }

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut file: Option[Word] = None; // which argument
    let mut comment: Option[Word] = None;
    let mut mode = Mode::New;
    let mut i = 1;
    while i < args.count() {
        let option = args.at(i);
        if option.same("-l") {
            mode = Mode::Fingerprint;
        } else if option.same("-y") {
            mode = Mode::Public;
        } else {
            i += 1;
            if i == args.count() {
                return usage();
            }
            if option.same("-f") {
                file = Some(i);
            } else if option.same("-C") {
                comment = Some(i);
            } else if !option.same("-t") || !args.at(i).same("ed25519") {
                return usage();
            }
        }
        i += 1;
    }
    let file = match file {
        Some(i) => String::of(args.at(i)),
        None => files::user_file("id_ed25519"),
    };
    let comment = match comment {
        Some(i) => String::of(args.at(i)),
        None => String::of("root@trylobite"),
    };
    match mode {
        Mode::New => make(file[..], comment[..]),
        Mode::Fingerprint => show(file[..], true),
        Mode::Public => show(file[..], false),
    }
}

fn usage() -> Word {
    io::eprint("usage: ssh-keygen [-f FILE] [-C COMMENT] | ssh-keygen -l|-y -f FILE");
    2
}

fn make(file: [Tryte], comment: [Tryte]) -> Word {
    if files::is_there(file).unwrap_or(false) {
        io::eprint(format("ssh-keygen: {} already exists", file)[..]);
        return 1;
    }
    let key = Key::generate();
    if let Err(e) = files::save_key(file, key, comment) {
        error::complain("ssh-keygen", file, e);
        return 1;
    }
    println("Your identification has been saved in {}", file);
    println("Your public key has been saved in {}.pub", file);
    println("The key fingerprint is:");
    println("{} {}", keys::fingerprint(key.public()), comment);
    0
}

fn show(file: [Tryte], fingerprint: bool) -> Word {
    let text = match fs::read(file) {
        Ok(text) => text,
        Err(e) => {
            error::complain("ssh-keygen", file, e);
            return 1;
        }
    };
    let line = match public_of(text[..], fingerprint) {
        Ok(line) => line,
        Err(why) => {
            error::because("ssh-keygen", file, format("{}", why)[..]);
            return 1;
        }
    };
    if io::write_all(STDOUT, line[..]).is_err() { 1 } else { 0 }
}

// What to print of the key in a file's `text`: its fingerprint, for which it
// may be a public key's, or its public line.
fn public_of(text: [Tryte], fingerprint: bool) -> Result[String, Fault] {
    let (public, comment) = match private::read(text) {
        Ok((key, comment)) => (key.public(), comment),
        Err(why) => {
            if !fingerprint {
                return Err(why);
            }
            let mut at = 0;
            let line = keys::next_line(text, inout at)
                .ok_or(Fault::because("not an ssh-ed25519 key"))?;
            (line.public, Vec::of(line.comment.of(text)))
        }
    };
    let mut line = if fingerprint {
        format("256 {} {} (ED25519)", keys::fingerprint(public), comment[..])
    } else {
        keys::public_line(public, comment[..])
    };
    line.append("\n");
    Ok(line)
}
