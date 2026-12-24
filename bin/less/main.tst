// less [FILE]: show a file, or standard input when none is named, a
// screen at a time, as Unix's less does, small. Long lines wrap; a tab
// goes to the next multiple of 8, and another control character shows
// as ^ and a letter. The last row says where you are: the file's name
// at its start, `:` in its middle, `(END)` once the last line shows.
//
//   Space f Ctrl-F PageDown   a screen down       b Ctrl-B PageUp  a screen up
//   j Enter e Ctrl-N Down     a row down          k y Ctrl-P Up    a row up
//   d Ctrl-D                  half a screen down  u Ctrl-U         half a screen up
//   g < Home                  the first line      G > End          the last
//   /TEXT Enter               the next line holding TEXT, which every
//   ?TEXT Enter               match on the screen shows in reverse;
//   n N                       ? looks back; n again, N the other way
//   r Ctrl-L                  draw the screen again
//   q Q                       quit
//
// A number before a move repeats it, and before g or G goes to that
// line. The search is plain text, as grep's. The screen is the
// console's size, asked before each screen, or 24 by 80 when the console
// does not know it.
//
// The input is read whole into memory first, so `cmd | less` shows all
// cmd said. Keys come from the console: standard input when it is the
// console, else a descriptor of the console's own (console::open), as
// Unix's less opens /dev/tty. The pager takes the console's foreground,
// as vi does, so Ctrl-C is a key, which cancels a search being typed.
// When standard output is not the console, less copies its input there
// and ends, as Unix's does. Exit with 0, or with 1 if the file cannot be
// read (said on standard error).

mod pager;

use pager::Pager;
use trystd::console;
use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::keys::Input;

fn read_file(name: [Tryte], inout text: Vec[Tryte]) -> Result[(), Word] {
    let file = fs::open(name)?;
    io::read_to_end(file.fd(), inout text)
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    match args.count() {
        0 | 1 => show("-"),
        2 => show(args.at(1)),
        _ => usage(),
    }
}

fn usage() -> Word {
    io::eprint("usage: less [FILE]");
    1
}

// Show the file `name`, or standard input for `-`: the exit code.
fn show(name: [Tryte]) -> Word {
    let piped = name.same("-");
    if !piped && name.len() > 0 && name[0] == '-' {
        return usage();
    }
    let typed = io::is_terminal(io::STDIN);
    if piped && typed {
        io::eprint("less: missing filename");
        return 1;
    }
    let mut text: Vec[Tryte] = Vec::new();
    let read = if piped {
        io::read_to_end(io::STDIN, inout text)
    } else {
        read_file(name, inout text)
    };
    if let Err(e) = read {
        error::complain("less", name, e);
        return 1;
    }
    if !io::is_terminal(io::STDOUT) {
        return if io::write_all(io::STDOUT, text[..]).is_ok() { 0 } else { 1 };
    }
    let mut fd = io::STDIN;
    if !typed {
        match console::open() {
            Ok(n) => fd = n,
            Err(e) => {
                error::complain("less", "the console", e);
                return 1;
            }
        }
    }

    // The keys are the pager's, Ctrl-C too.
    let _ = console::free_keys();
    let mut input = Input::of(fd, true);
    let mut pager = Pager::of(text, if piped { "" } else { name });
    pager.begin();
    while let Some(key) = input.key() {
        if !pager.key(key) {
            break;
        }
        pager.draw();
    }
    pager.end();
    0
}
