// uptime: say how long the machine has run, and how busy it is, on
// standard output, as Unix's uptime does: the time since it started by
// the monotonic clock, [D days, ]HH:MM:SS, which setting the time of
// day does not change, then the ticks its clock has counted, one per
// step of the machine (detrytus docs/platform.md, Time). Exit with 0,
// or with 1 if output fails.

use trystd::io;
use trystd::io::Out;
use trystd::os;
use trystd::time;

pub fn run(argc: Word, argv: Word) -> Word {
    let info = os::info();
    let up = time::uptime();
    let days = up / 86400;
    let mut out = Out::to(io::STDOUT);
    out.str("up ");
    if days > 0 {
        write(inout out, "{}{}", days, if days == 1 { " day, " } else { " days, " });
    }
    write(inout out, "{:02}:{:02}:{:02}", up / 3600 % 24, up / 60 % 60, up % 60);
    write(inout out, ", {} ticks, {} processes, ", info.time(), info.processes());
    write(inout out, "{}{}", info.harts(), if info.harts() == 1 { " hart" } else { " harts" });
    if out.line().is_ok() { 0 } else { 1 }
}
