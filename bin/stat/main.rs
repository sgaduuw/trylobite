//! stat PATH...: what the file server knows of each PATH, as Unix's
//! stat prints it: size, blocks, type, inode, links, permissions,
//! owner, group, and the times it was last read, written and changed,
//! and made (UTC). Exit with 0, or with 1 if a PATH is not there (said
//! on standard error).
#![no_std]

use trynum::Word;
use trystd::fs;
use trystd::io::form::Pad0;
use trystd::prelude::*;
use trystd::time::{SystemTime, Utc};

trystd::main!(run);

fn run() -> Word {
    let paths = env::args().skip(1);
    if paths.len() == 0 {
        Line::new().str("usage: stat PATH...").eprint();
        return Word::new(2);
    }
    let mut status = Word::ZERO;
    for path in paths {
        let m = match fs::metadata(path) {
            Ok(m) => m,
            Err(e) => {
                Line::new().str("stat: ").str(path).str(": ").error(&e).eprint();
                status = Word::ONE;
                continue;
            }
        };
        Line::new().str("  File: ").str(path).print().ok();
        Line::new()
            .str("  Size: ")
            .emit(m.len_w())
            .str("  Blocks: ")
            .emit(m.blocks_w())
            .str("  ")
            .str(if m.is_dir() {
                "directory"
            } else if m.file_type().is_char_device() {
                "character special file"
            } else {
                "regular file"
            })
            .print()
            .ok();
        Line::new().str(" Inode: ").emit(m.ino_w()).str("  Links: ").emit(m.nlink_w()).print().ok();
        let mut line = Line::new();
        line.str("Access: (0");
        let mode = m.mode_w().to_usize().unwrap_or(0);
        for shift in [6, 3, 0] {
            line.byte(b'0' + ((mode >> shift) & 7) as u8);
        }
        line.str(")  Uid: ").emit(m.uid_w()).str("  Gid: ").emit(m.gid_w());
        line.print().ok();
        time("Access: ", m.accessed().ok());
        time("Modify: ", m.modified().ok());
        time("Change: ", Some(m.changed()));
        time(" Birth: ", m.created().ok());
    }
    status
}

fn time(what: &str, t: Option<SystemTime>) {
    let Some(t) = t else { return };
    let u = Utc::from_system_time(t);
    let mut line = Line::new();
    line.str(what).emit(u.year_w()).str("-");
    line.emit(Pad0(u.month_w(), 2)).str("-");
    line.emit(Pad0(u.day_w(), 2)).str(" ");
    line.emit(Pad0(u.hour_w(), 2)).str(":");
    line.emit(Pad0(u.minute_w(), 2)).str(":");
    line.emit(Pad0(u.second_w(), 2)).str(".");
    line.emit(Pad0(t.subsec_nanos_w(), 9));
    line.str(" +0000").print().ok();
}
