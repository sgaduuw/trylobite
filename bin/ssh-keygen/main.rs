//! ssh-keygen [-f FILE] [-C COMMENT] | ssh-keygen -l|-y -f FILE: make an
//! Ed25519 key pair for ssh and sshd, or show one, as OpenSSH's
//! ssh-keygen does (its `-t ed25519`, with no passphrase).
//!
//! Without -l or -y it makes a new key from the machine's entropy
//! source: the private key at FILE (~/.ssh/id_ed25519 unless -f says),
//! readable by its owner alone, in OpenSSH's own format, and its public
//! key line at FILE.pub, to put in a server's authorized_keys. It will
//! not replace a key that is there. The comment is COMMENT, or
//! root@trylobite.
//!
//! -l prints a key's fingerprint, its size and type around it; -y the
//! public key line of a private key. FILE may be either half for -l.
//!
//! The keys and their files are tryssh's; the arithmetic ed25519-dalek's.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use tryssh::keys;

trystd::main!(run);

fn usage() -> Word {
    Line::new().str("usage: ssh-keygen [-f FILE] [-C COMMENT] | ssh-keygen -l|-y -f FILE").eprint();
    Word::new(2)
}

fn run() -> Word {
    // The curve arithmetic keeps tables of points on the stack, more than
    // the half page below a program's image.
    thread::with_stack(177_147, keygen)
}

fn keygen() -> Word {
    let (mut file, mut comment, mut mode) = (None, String::from("root@trylobite"), b'n');
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg {
            "-f" => match args.next() {
                Some(f) => file = Some(String::from(f)),
                None => return usage(),
            },
            "-C" => match args.next() {
                Some(c) => comment = String::from(c),
                None => return usage(),
            },
            "-l" => mode = b'l',
            "-y" => mode = b'y',
            "-t" if args.next() == Some("ed25519") => {}
            _ => return usage(),
        }
    }
    let file = file.unwrap_or_else(|| tryssh::user_file("id_ed25519"));
    match mode {
        b'n' => make(&file, &comment),
        _ => show(&file, mode == b'l'),
    }
}

fn make(file: &str, comment: &str) -> Word {
    if fs::exists(file).unwrap_or(false) {
        Line::new().str("ssh-keygen: ").str(file).str(" already exists").eprint();
        return Word::ONE;
    }
    let key = keys::generate();
    if let Err(e) = tryssh::save_key(file, &key, comment) {
        Line::new().str("ssh-keygen: ").str(file).str(": ").error(&e).eprint();
        return Word::ONE;
    }
    let mut out = Line::new();
    out.str("Your identification has been saved in ").str(file).print().ok();
    out = Line::new();
    out.str("Your public key has been saved in ").str(file).str(".pub").print().ok();
    out = Line::new();
    out.str("The key fingerprint is:").print().ok();
    out = Line::new();
    out.str(&keys::fingerprint(&key.verifying_key())).byte(b' ').str(comment).print().ok();
    Word::ZERO
}

fn show(file: &str, fingerprint: bool) -> Word {
    let text = match fs::read(file) {
        Ok(t) => t,
        Err(e) => {
            Line::new().str("ssh-keygen: ").str(file).str(": ").error(&e).eprint();
            return Word::ONE;
        }
    };
    let (key, comment) = match keys::read_private(&text) {
        Ok((k, c)) => (k.verifying_key(), c),
        Err(e) if !fingerprint => {
            Line::new().str("ssh-keygen: ").str(file).str(": ").error(&e).eprint();
            return Word::ONE;
        }
        Err(_) => match public_of(&text) {
            Some(kc) => kc,
            None => {
                Line::new().str("ssh-keygen: ").str(file).str(": not an ssh-ed25519 key").eprint();
                return Word::ONE;
            }
        },
    };
    let mut out = Line::new();
    if fingerprint {
        out.str("256 ").str(&keys::fingerprint(&key)).byte(b' ').str(&comment).str(" (ED25519)");
    } else {
        out.str(&keys::public_line(&key, &comment));
    }
    if out.print().is_err() { Word::ONE } else { Word::ZERO }
}

/// The first key of a public key file and the comment after it.
fn public_of(text: &[u8]) -> Option<(tryssh::keys::VerifyingKey, String)> {
    let (_, key) = keys::public_keys(text).into_iter().next()?;
    let line = text.split(|&b| b == b'\n').find(|l| l.starts_with(keys::ED25519))?;
    let comment = line.splitn(3, |&b| b == b' ').nth(2).unwrap_or(b"");
    Some((key, String::from_utf8_lossy(comment).into_owned()))
}
