// mandel: the Mandelbrot set in characters, on the whole screen, to look
// about in and closer at:
//
//   arrows h j k l     move the cursor
//   + = Space          three times closer to the point under the cursor,
//                      which comes to the middle
//   - Backspace        three times further away
//   Enter              the point under the cursor to the middle
//   ] [                three times as many steps, to sharpen the set's
//                      edge, and back
//   0 Home             where it began
//   q Q                quit
//   Ctrl-C Ctrl-Z      quit at once, in the middle of a picture too
//
// A point c is in the set, and shows as @, when z = z² + c, from 0, never
// leaves the circle of radius 2. One that leaves shows by how many steps
// that took, the shades coming round again every nine: so the bands stay
// apart however close the picture is. How many steps are tried before a
// point counts as in the set grows with each zoom, as its edge needs.
//
// The numbers are the machine's own ternary floats (detrytus isa.md 7.11),
// each operation one instruction. A third of a float is exact but for the
// smallest, which is why a zoom is by three.
//
// When standard input or output is not the console there is nobody to ask
// for keys: mandel writes the first picture, 80 by 24, and ends. Exit with
// 0, with 1 if output fails, or with 2 for an argument.

use layout::SIGINT;
use layout::SIGTERM;
use layout::SIGTSTP;
use trystd::env;
use trystd::io;
use trystd::keys::CR;
use trystd::keys::CTRL_C;
use trystd::keys::CTRL_H;
use trystd::keys::DOWN;
use trystd::keys::ESC;
use trystd::keys::HOME;
use trystd::keys::Input;
use trystd::keys::LEFT;
use trystd::keys::RIGHT;
use trystd::keys::UP;
use trystd::signal;

// The screen when the console does not know its size.
const ROWS: Word = 24;
const COLS: Word = 80;

// The closest: here neighbours are still about twelve floats apart near 1
// (a float has 21 trits), and closer they would run together.
const DEEPEST: Word = 15;
const MOST_DETAIL: Word = 2;

// Steps tried on the first picture, and more with each zoom.
const TRIES: Word = 27;

static SHADES: [Tryte; 9] = [' ', '.', ':', '-', '=', '+', '*', '%', '#'];

// What is looked at: the point in the middle, and how far apart two columns
// are. A row is as high as two columns are wide.
#[derive(Copy, Clone)]
struct View {
    re: Float,
    im: Float,
    step: Float,
    // How many times it was made three times closer, and the steps tripled.
    zoom: Word,
    detail: Word,
}

// The whole set, on a screen of 80 by 24.
static START: View = View { re: -0.75, im: 0.0, step: 0.05, zoom: 0, detail: 0 };

// How many steps c = cr + ci·i takes to leave the circle of radius 2, up
// to `most`.
fn escape(cr: Float, ci: Float, most: Word) -> Word {
    // Inside the set's two largest parts, the heart and the disc left of
    // it, no point ever leaves, and there the steps would all be taken. On
    // their edge a rounding may let one through that does, but only after
    // far more steps than are tried.
    let x = cr - 0.25;
    let ii = ci * ci;
    let q = x * x + ii;
    if q * (q + x) < 0.25 * ii || (cr + 1.0) * (cr + 1.0) + ii < 0.0625 {
        return most;
    }
    let mut zr = 0.0;
    let mut zi = 0.0;
    for n in 0..most {
        let rr = zr * zr;
        let ii = zi * zi;
        if rr + ii > 4.0 {
            return n;
        }
        zi = 2.0 * zr * zi + ci;
        zr = rr - ii + cr;
    }
    most
}

impl View {
    fn tries(self) -> Word {
        TRIES * (self.zoom + 1) << self.detail
    }

    // Add row `row` of a picture of `rows` by `cols` to `line`.
    fn row(self, inout line: Vec[Tryte], row: Word, rows: Word, cols: Word) {
        let most = self.tries();
        let ci = self.im + (rows / 2 - row) as Float * (2.0 * self.step);
        for col in 0..cols {
            let cr = self.re + (col - cols / 2) as Float * self.step;
            let n = escape(cr, ci, most);
            line.push(if n == most { '@' } else { SHADES[n % SHADES.len()] });
        }
    }
}

// What is to be done after a key.
enum Next { Draw, Point, Quit }

// The picture on the screen, `rows` by `cols`, and where the cursor is on it.
struct Screen { view: View, rows: Word, cols: Word, row: Word, col: Word }

impl Screen {
    fn key(inout self, key: Tryte) -> Next {
        match key {
            LEFT | 'h' => return self.go(0, -1),
            RIGHT | 'l' => return self.go(0, 1),
            UP | 'k' => return self.go(-1, 0),
            DOWN | 'j' => return self.go(1, 0),
            CR => self.centre(),
            '+' | '=' | ' ' => {
                self.centre();
                if self.view.zoom < DEEPEST {
                    self.view.zoom += 1;
                    self.view.step /= 3.0;
                }
            }
            '-' | CTRL_H => if self.view.zoom > 0 {
                self.view.zoom -= 1;
                self.view.step *= 3.0;
                self.to_middle();
            },
            ']' => self.view.detail = (self.view.detail + 1).min(MOST_DETAIL),
            '[' => self.view.detail = (self.view.detail - 1).max(0),
            '0' | HOME => {
                self.view = START;
                self.to_middle();
            }
            // Ctrl-C is a key when the console has no foreground.
            'q' | 'Q' | CTRL_C => return Next::Quit,
            _ => return Next::Point,
        }
        Next::Draw
    }

    // The cursor so many rows down and columns right, on the picture.
    fn go(inout self, down: Word, right: Word) -> Next {
        self.row = (self.row + down).max(0).min(self.rows - 1);
        self.col = (self.col + right).max(0).min(self.cols - 1);
        Next::Point
    }

    fn to_middle(inout self) {
        self.row = self.rows / 2;
        self.col = self.cols / 2;
    }

    // The point under the cursor to the middle, and the cursor with it.
    fn centre(inout self) {
        self.view.re += (self.col - self.cols / 2) as Float * self.view.step;
        self.view.im += (self.rows / 2 - self.row) as Float * (2.0 * self.view.step);
        self.to_middle();
    }

    // Draw the picture at the size the console has now, a row at a time as
    // each is worked out, unless a signal has closed the input.
    fn draw(inout self) -> Result[(), Word] {
        let (rows, cols) = io::terminal_size(io::STDOUT).unwrap_or((ROWS, COLS));
        let rows = (rows - 1).max(1); // the last row is the status
        if rows != self.rows || cols != self.cols {
            self.rows = rows;
            self.cols = cols;
            self.to_middle();
        }
        let mut line: Vec[Tryte] = Vec::new();
        out(inout line, "[H");
        for row in 0..self.rows {
            self.view.row(inout line, row, self.rows, cols);
            line.push(CR);
            line.push('\n');
            io::write_all(io::STDOUT, line[..])?;
            line.truncate(0);
            if !io::is_terminal(io::STDIN) {
                return Ok(());
            }
        }
        let mut said = String::new();
        write(inout said, "zoom 3^{}, {} steps  ", self.view.zoom, self.view.tries());
        said.append("arrows move  + - zoom  [ ] steps  0 start  q quit");
        // One column short, so that the terminal does not scroll.
        line.append(said[..said.len().min(cols - 1)]);
        out(inout line, "[K");
        io::write_all(io::STDOUT, line[..])?;
        self.point()
    }

    // Put the terminal's cursor where the cursor is.
    fn point(self) -> Result[(), Word] {
        let mut o = String::new();
        o.push(ESC as Word);
        write(inout o, "[{};{}H", self.row + 1, self.col + 1);
        io::write_all(io::STDOUT, o[..])
    }
}

// Add an escape and `sequence`.
fn out(inout line: Vec[Tryte], sequence: [Tryte]) {
    line.push(ESC);
    line.append(sequence);
}

// The first picture, as lines of text.
fn print() -> Result[(), Word] {
    let mut text: Vec[Tryte] = Vec::new();
    for row in 0..ROWS {
        START.row(inout text, row, ROWS, COLS);
        text.push('\n');
    }
    io::write_all(io::STDOUT, text[..])
}

// Do what the keys say until one quits, or there are no more.
fn follow_keys() -> Result[(), Word] {
    let mut input = Input::of(io::STDIN, true);
    let mut screen = Screen { view: START, rows: 0, cols: 0, row: 0, col: 0 };
    screen.draw()?;
    while let Some(key) = input.key() {
        match screen.key(key) {
            Next::Draw => screen.draw()?,
            Next::Point => screen.point()?,
            Next::Quit => break,
        }
    }
    Ok(())
}

// Take the terminal's other page, let the user look about on it, and bring
// back what was there before. A picture can take seconds and keys are read
// only between two, so Ctrl-C stays a signal, which ends the input and with
// it the picture being drawn.
fn explore() -> Result[(), Word] {
    let _ = signal::end_input(SIGINT);
    let _ = signal::end_input(SIGTSTP);
    let _ = signal::end_input(SIGTERM);
    let mut page: Vec[Tryte] = Vec::new();
    out(inout page, "[?1049h");
    out(inout page, "[2J");
    io::write_all(io::STDOUT, page[..])?;
    let done = follow_keys();
    page.truncate(0);
    out(inout page, "[2J");
    out(inout page, "[H");
    out(inout page, "[?1049l");
    io::write_all(io::STDOUT, page[..])?;
    done
}

pub fn run(argc: Word, argv: Word) -> Word {
    if env::args(argc, argv).count() > 1 {
        io::eprint("usage: mandel");
        return 2;
    }
    let asked = io::is_terminal(io::STDIN) && io::is_terminal(io::STDOUT);
    let done = if asked { explore() } else { print() };
    if done.is_ok() { 0 } else { 1 }
}
