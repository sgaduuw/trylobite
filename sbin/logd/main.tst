// logd: the log server, /dev/log (#333,
// docs/superpowers/specs/2026-12-18-log-server-design.md). A program opens
// the device, names a log (IO_LOGNAME) and writes lines to it; logd stamps
// each with the time and the writer's process, and keeps them in
// /var/log/NAME/current, which it rotates and deletes by the log's rules
// (IO_LOGSET), or by /etc/logd's where none are given.
//
// A slow or full disk never stalls a writer. The first thread (serve) only
// receives calls and queues lines, and makes no call of the file or console
// server; a second one (store) writes them. What they share is in `shared`.
// init starts logd from /etc/init's `device log /sbin/logd`, with the grant
// for the name.
//
// SIGTERM has it write every line it holds, then ends it.

mod lines;
mod queue;
mod room;
mod rotate;
mod rules;
mod serve;
mod shared;
mod stamp;
mod store;

use layout::E_NOENT;
use layout::SIGTERM;
use trystd::device;
use trystd::error;
use trystd::fs;
use trystd::signal;
use trystd::thread;

// Root's alone, 0o600: whoever opens the device may write into any log.
const MODE: Word = 384;

// Words of the writer's stack: 358 is the most that tests/test_logd.py had it
// take, 2026-12-26.
const STACK: Word = 972;
static mut WRITER: [Word; STACK] = [0; STACK];

// The writer: the one thread `start` makes.
pub fn thread(_arg: Word) -> Word {
    store::run();
    0
}

pub fn run(_argc: Word, _argv: Word) -> Word {
    if let Err(e) = start() {
        error::failed("logd", e);
    }
    1
}

// Serve for ever, or the error that kept it from starting.
fn start() -> Result[(), Word] {
    let mut bad: Vec[Vec[Tryte]] = Vec::new();
    let defaults = match fs::read("/etc/logd") {
        Ok(text) => rules::read_defaults(text[..], fn(line) bad.push(Vec::of(line))),
        Err(e) => {
            if e != E_NOENT {
                let mut why = String::new();
                error::say(inout why, e);
                bad.push(Vec::of(why[..]));
            }
            rules::standard()
        }
    };
    // Have the spare memory before anything can want it.
    let mut none: Vec[Tryte] = Vec::new();
    room::grow(inout none, 1);
    shared::start(defaults);
    for line in bad[..] {
        shared::say(format("/etc/logd: {}: left out", line[..])[..]);
    }
    let fs = device::register(MODE)?;
    // Taken in this thread alone, whose alarm it sets: the writer starts with
    // it blocked, and it is let in here once it is caught.
    signal::block(SIGTERM);
    // SAFETY: WRITER is a static, and that thread's alone, which never ends
    // but with logd.
    let tid = unsafe { thread::tst_thread(0, builtin::addr(WRITER[STACK - 1]) as Word + 3) };
    if tid < 0 {
        return Err(tid);
    }
    signal::notice(SIGTERM, serve::ENDING)?;
    signal::unblock(SIGTERM);
    serve::run(fs);
    Ok(())
}
