// vi [FILE]: a screen editor in the manner of Unix's vi, small. The
// file is read whole into memory as lines and written back whole with
// `:w`; a FILE that does not exist yet is made by the first write.
//
// Normal mode moves:
//
//   h j k l, arrows   left, down, up, right     0 ^ $   line start, text, end
//   w b e             words                     gg G    first, last line
//   f t F T + char    to (or till) a character on the line; ; again, , back
//   %                 to the matching bracket   + - Enter  next, previous line
//   / ? + text        search forward, back      n N     again, the other way
//   Ctrl-F Ctrl-B     a screen down, up         Ctrl-D Ctrl-U  half a screen
//
// A search is plain text, except that a leading `^` ties it to a line's
// start and a trailing `$` to its end; it goes round the end of the file.
//
// The operators d (delete), c (change: delete, then insert) and y (copy)
// take a move after them, or themselves for whole lines: `dw`, `c$`,
// `y2j`, `d/word`, `dd`, `cc`, `yy`. `cw` changes to the word's end.
// Other changes:
//
//   x X               delete under, before      D C     delete, change to end
//   s S               change a character, line  Y       copy the line
//   p P               put after, before         J       join with the next line
//   r                 replace a character       ~       swap case
//   i a I A o O       insert before, after, at line start, end, below, above
//   .                 repeat the last change
//   u Ctrl-R          undo, redo (the last 50 changes)
//   ZZ ZQ             write if changed and quit; quit
//   :                 a command: w [FILE], q, q!, wq, x, NUMBER, $
//
// A count before a move or change repeats it (`3dd`, `5j`, `d2w`). Insert
// mode takes text, Enter and Backspace (which joins lines at a line's
// start) and arrows; Escape goes back to normal mode. An insert is one
// change to undo, and `.` repeats it with the text typed.
//
// The screen is the console's size, asked before each screen so that a
// resized window is filled, or 24 by 80 when the console does not know
// it. The console gives each key as it is typed, without echo; the editor
// also takes its foreground away, so a Ctrl-C is a key, which cancels,
// instead of ending the editor with the file unsaved. When the input ends
// with changes not written, they are saved beside the file, as FILE.save
// (vi.save without one); SIGTERM, SIGHUP and the screen going away
// (SIGPIPE) end the input. Exit with 0, or with 1 when the input ended
// with changes not written, or for a file that cannot be read.

mod change;
mod editor;
mod ex;
mod files;
mod insert;
mod motion;
mod normal;
mod screen;
mod search;
mod text;

use editor::Editor;
use layout::SIGHUP;
use layout::SIGPIPE;
use layout::SIGTERM;
use screen::Screen;
use trystd::console;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::keys::Input;
use trystd::signal;

// What ends the editor from outside.
static ENDS: [Word; 3] = [SIGHUP, SIGPIPE, SIGTERM];

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut ed = Editor::new();
    if args.count() > 2 {
        io::eprint("usage: vi [FILE]");
        return 2;
    }
    if args.count() == 2 {
        if let Err(e) = ed.load(args.at(1)) {
            error::complain("vi", args.at(1), e);
            return 1;
        }
    }
    for i in 0..ENDS.len() {
        let _ = signal::end_input(ENDS[i]);
    }
    // Without a console server (input from a pipe) nobody has the
    // foreground.
    let _ = console::free_keys();
    // Escape and then `O` opens a line: no arrow, as nothing here asks the
    // terminal for its application mode.
    let mut input = Input::of(io::STDIN, false);
    let mut screen = Screen::new();
    screen.draw(inout ed);
    while !ed.quit {
        match input.key() {
            Some(key) => ed.key(key),
            None => break,
        }
        screen.draw(inout ed);
    }
    ed.end_insert();
    if ed.quit || !ed.changed {
        screen.end();
        return 0;
    }
    // Another of these must not close the file that is saved to, which may
    // have standard input's number.
    for i in 0..ENDS.len() {
        let _ = signal::catch(ENDS[i]);
    }
    let saved = ed.rescue();
    screen.end();
    match saved {
        Ok(name) => io::eprint(format("vi: input ended, changes saved in {}", name).as_str()),
        Err(e) => error::complain("vi", "input ended, changes not saved", e),
    }
    1
}
