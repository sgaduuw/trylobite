// substgrab: as whoever runs it, look in / and /tmp for the file the
// shell keeps a command substitution's output in (`.sh<pid>.<n>`), and
// try to open it for writing. Once it holds one and the command has
// written, it replaces the output and says `substgrab: held`; when /done
// appears without that, `substgrab: refused`. How tests/test_permissions.py
// checks that $(...)'s file is never one another user may write.

use trystd::fs;
use trystd::fs::Dir;
use trystd::io;

// Whether a file of the shell's in `dir`, which ends in a slash, was had.
fn held(dir: [Tryte]) -> bool {
    let mut entries = match Dir::open(dir) {
        Ok(entries) => entries,
        Err(_) => return false,
    };
    let mut name = String::new();
    while entries.next(inout name) == Ok(true) {
        if !starts_with(name[..], ".sh") {
            continue;
        }
        let path = format("{}{}", dir, name);
        if let Ok(file) = fs::open_to_write(path[..]) {
            // Held: wait for the command's output, then replace it
            // before the shell reads it back.
            while fs::stat(path[..]).map(fn(s) s.size == 0).unwrap_or(false) {}
            let _ = io::write_all(file.fd(), "evil\n");
            return true;
        }
    }
    false
}

pub fn run(_argc: Word, _argv: Word) -> Word {
    loop {
        if held("/") || held("/tmp/") {
            println("substgrab: held");
            return 0;
        }
        if fs::stat("/done").is_ok() {
            println("substgrab: refused");
            return 0;
        }
    }
}
