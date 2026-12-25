// svcparse FILE: read a service file with trystd::service, for
// tests/test_svcd.py, and say `user=<name or ->`, `disabled=<0|1>`,
// `log=KEY:VALUE` for each `log.` key it gives (a flag only if it is 1) and
// `own=KEY:VALUE` for each of its own keys, or `error=<message>`, on one line.

use trystd::env;
use trystd::fs;
use trystd::io;
use trystd::io::Out;
use trystd::service;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let text = fs::read(args.at(1)).unwrap();
    let mut out = Out::to(io::STDOUT);
    out.str("svcparse");
    match service::check(text[..]) {
        Ok(_) => said(inout out, text[..]),
        Err(why) => write(inout out, " error={}", why),
    }
    if out.line().is_ok() { 0 } else { 1 }
}

fn said(inout out: Out, text: [Tryte]) {
    match service::value(text, "svc.user") {
        Some(v) => write(inout out, " user={}", v.of(text)),
        None => out.str(" user=-"),
    }
    out.str(if service::is_set(text, "svc.disabled") { " disabled=1" } else { " disabled=0" });
    log(inout out, text, "log.size", false);
    log(inout out, text, "log.keep", false);
    log(inout out, text, "log.age", false);
    log(inout out, text, "log.console", true);
    log(inout out, text, "log.disabled", true);
    let mut at = 0;
    while let Some(p) = service::next(text, inout at) {
        if service::is_own(p.key.of(text)) {
            write(inout out, " own={}:{}", p.key.of(text), p.value.of(text));
        }
    }
}

fn log(inout out: Out, text: [Tryte], key: [Tryte], flag: bool) {
    if let Some(v) = service::value(text, key) {
        if !flag || v.of(text).same("1") {
            write(inout out, " log={}:{}", key[4..], v.of(text));
        }
    }
}
