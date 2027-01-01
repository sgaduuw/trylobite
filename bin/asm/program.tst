// The file the file server runs a program from (docs/filesystem.md, Program
// files), as tools/fs.py's program_file makes it: EXEC_MAGIC, the image's
// size, then the image from the tryte before V_USER on, with 0 wherever
// nothing was assembled.

use asm::emit::Image;
use layout::EXEC_HEAD;
use layout::EXEC_MAGIC;
use layout::USER_TOP;
use layout::V_USER;

const LOW: Word = V_USER - 1;

// The program `image` is, or why it is none.
pub fn file(image: Image) -> Result[Vec[Tryte], String] {
    // Runs side by side are one range to a reader of the error.
    let mut start = LOW;
    let mut end = LOW; // after the last: the assembler uses no word's last address
    for r in image.runs[..] {
        if r.at != end {
            within(start, end)?;
            start = r.at;
        }
        end = r.at + r.len;
    }
    within(start, end)?;
    let mut all: Vec[Tryte] = Vec::new();
    if !all.try_reserve(EXEC_HEAD + end - LOW) {
        return Err(String::of("out of memory"));
    }
    word(inout all, EXEC_MAGIC);
    word(inout all, end - LOW);
    for r in image.runs[..] {
        while all.len() < EXEC_HEAD + r.at - LOW {
            all.push(0);
        }
        all.append(image.data[r.start..r.start + r.len]);
    }
    Ok(all)
}

fn within(start: Word, end: Word) -> Result[(), String] {
    if start >= LOW && end <= USER_TOP {
        return Ok(());
    }
    Err(format(
        "a program loads and runs from V_USER ({}) up to USER_TOP ({}), but fills {} to {}",
        V_USER, USER_TOP, start, end - 1,
    ))
}

// A word's three trytes, low first.
fn word(inout all: Vec[Tryte], w: Word) {
    let mut w = w;
    for _ in 0..3 {
        let rest = w >> 9; // by 3^9, to the nearest
        all.push((w - (rest << 9)) as Tryte);
        w = rest;
    }
}
