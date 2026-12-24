//! logd: the log server, /dev/log (#333,
//! docs/superpowers/specs/2026-12-18-log-server-design.md). A program
//! opens the device, names a log (IO_LOGNAME) and writes lines to it;
//! logd stamps each with the time and the writer's process, and keeps
//! them in /var/log/NAME/current, which it rotates and deletes by the
//! log's rules (IO_LOGSET), or by /etc/logd's where none are given.
//!
//! A slow or full disk never stalls a writer. The first thread (serve)
//! only receives calls and queues lines, and makes no call of the file
//! or console server; a second one (store) writes them. What they share
//! is in `shared`. init starts logd from /etc/init's `device log
//! /sbin/logd`, with the grant for the name.
//!
//! SIGTERM has it write every line it holds, then ends it.
#![no_std]

mod serve;
mod shared;
mod store;

use shared::Shared;
use trynum::Word;
use trystd::prelude::*;
use trystd::sys::index;
use trystd::signal::{self, Handler, SigSet};
use trystd::{device, thread};

trystd::main!(run);

/// One number for the device's protocol and for the names trylog takes.
const _: () = assert!(trylog::NAME_MAX == index::LOG_NAME_MAX);

fn run() -> io::Result<()> {
    let mut bad: Vec<String> = Vec::new();
    let defaults = match fs::read_to_string("/etc/logd") {
        Ok(text) => trylog::read_defaults(&text, |line| bad.push(String::from(line))),
        Err(e) => {
            if e.kind() != io::ErrorKind::NotFound {
                bad.push(String::from(e.description()));
            }
            trylog::DEFAULTS
        }
    };
    // Have the spare memory before anything can want it.
    trylog::grow(&mut Vec::<u8>::new(), 1);
    // For both threads, for as long as the program runs.
    let shared: &'static Shared = Box::leak(Box::new(Shared::new(defaults)));
    for line in &bad {
        shared.say(&["/etc/logd: ", line, ": left out"]);
    }
    // Root's alone: whoever opens it may write into any log.
    let fs = device::register(Word::new(0o600))?;
    // Taken in this thread alone, whose alarm it sets: the writer starts
    // with it blocked, and it is let in here once it is caught.
    let before = signal::block(SigSet::empty().with(trystd::sys::word::SIGTERM))?;
    drop(thread::Builder::new().spawn(|| store::run(shared))?);
    signal::signal(trystd::sys::word::SIGTERM, Handler::Catch(serve::stop))?;
    signal::set_mask(before)?;
    serve::run(shared, fs)
}
