//! substgrab: as whoever runs it, look in / and /tmp for the file the
//! shell keeps a command substitution's output in (`.sh<pid>.<n>`), and
//! try to open it for writing. Once it holds one and the command has
//! written, it replaces the output and says `substgrab: held`; when /done
//! appears without that, `substgrab: refused`. How tests/test_permissions.py
//! checks that $(...)'s file is never one another user may write.
#![no_std]

use trynum::Word;
use trystd::fs::{self, OpenOptions};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    loop {
        for dir in ["/", "/tmp/"] {
            let Ok(entries) = fs::read_dir(dir) else { continue };
            for entry in entries.flatten() {
                if !entry.file_name().starts_with(".sh") {
                    continue;
                }
                let path = entry.path();
                if let Ok(mut f) = OpenOptions::new().write(true).open(path) {
                    // Held: wait for the command's output, then replace it
                    // before the shell reads it back.
                    while fs::metadata(path).is_ok_and(|m| m.len_w() == Word::ZERO) {}
                    let _ = f.write_all(b"evil\n");
                    sayln!("substgrab: held");
                    return Word::ZERO;
                }
            }
        }
        if fs::metadata("/done").is_ok() {
            sayln!("substgrab: refused");
            return Word::ZERO;
        }
    }
}
