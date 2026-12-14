//! uptime: say how long the machine has run, and how busy it is, on
//! standard output, as Unix's uptime does: the time since it started by
//! the monotonic clock, [D days, ]HH:MM:SS, which setting the time of
//! day does not change, then the ticks its clock has counted, one per
//! step of the machine (detrytus docs/platform.md, Time). Exit with 0,
//! or with 1 if output fails.
#![no_std]

use trynum::Word;
use trystd::os;
use trystd::io::form::Pad0;
use trystd::prelude::*;
use trystd::time;

trystd::main!(run);

fn run() -> Word {
    let info = os::info();
    let harts = info.harts_w();
    // Seconds fit a usize for 136 years. The Duration is PR 6's (#223).
    let up = Word::from_usize(time::uptime().as_secs() as usize).unwrap_or(Word::ZERO);
    let mut line = Line::new();
    line.str("up ");
    let (day, sixty) = (Word::new(86_400), Word::new(60));
    let days = up / day;
    if days > Word::ZERO {
        line.emit(days).str(if days == Word::ONE { " day, " } else { " days, " });
    }
    let rest = up % day;
    line.emit(Pad0(rest / Word::new(3600), 2)).byte(b':');
    line.emit(Pad0(rest / sixty % sixty, 2)).byte(b':').emit(Pad0(rest % sixty, 2));
    line.str(", ").emit(info.time_w()).str(" ticks, ").emit(info.processes_w());
    line.str(" processes, ").emit(harts);
    line.str(if harts == Word::ONE { " hart" } else { " harts" });
    Word::from(u8::from(line.print().is_err()))
}
