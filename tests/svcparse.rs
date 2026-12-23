//! svcparse FILE: read a service file with trysvc, for tests/test_svcd.py,
//! and say `user=<name or ->`, `disabled=<0|1>`, `log=KEY:VALUE` for each
//! `log.` key it gives and `own=KEY:VALUE` for each of its own keys, or
//! `error=<message>`, on one line.
#![no_std]

use trynum::Word;
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let Some(path) = env::args().nth(1) else { return Word::ONE };
    let Ok(text) = fs::read_to_string(path) else { return Word::ONE };
    let mut line = Line::new();
    line.str("svcparse");
    match trysvc::parse(&text) {
        Ok(f) => {
            line.str(" user=").str(f.user.unwrap_or("-"));
            line.str(" disabled=").str(if f.disabled { "1" } else { "0" });
            let flag = |on: bool| if on { "1" } else { "0" };
            let log = [
                ("size", f.log.size),
                ("keep", f.log.keep),
                ("age", f.log.age),
                ("console", f.log.console.map(flag)),
                ("disabled", f.log.disabled.then_some("1")),
            ];
            for (k, v) in log {
                if let Some(v) = v {
                    line.str(" log=").str(k).byte(b':').str(v);
                }
            }
            for (k, v) in f.own {
                line.str(" own=").str(k).byte(b':').str(v);
            }
        }
        Err(why) => {
            line.str(" error=").str(why);
        }
    }
    Word::from(line.print().is_err())
}
