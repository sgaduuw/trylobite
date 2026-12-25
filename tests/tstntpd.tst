// tstntpd FILE: in ntpd's place, answers NTP_STATUS with what FILE has, for
// sbin/ntpctl to show: each `@N` in it is the time of day N seconds ago.

use layout::NTP_PROTOCOL;
use trystd::env;
use trystd::fs;
use trystd::io;
use trystd::ipc;
use trystd::ipc::Received;
use trystd::time;

pub fn run(argc: Word, argv: Word) -> Word {
    let mut text: Vec[Tryte] = Vec::new();
    let file = fs::open(env::args(argc, argv).at(1)).unwrap();
    io::read_to_end(file.fd(), inout text).unwrap();
    ipc::register("ntp\0", NTP_PROTOCOL).unwrap();
    loop {
        if let Received::Call(who, words) = ipc::receive() {
            let mut out = String::new();
            let mut at = 0;
            while at < text.len() {
                if text[at] == '@' {
                    let rest = text[at + 1..];
                    let n = rest.position(fn(t) t < '0' || t > '9').unwrap();
                    write(inout out, "{}", time::now() - env::number(rest[..n], 10, 9).unwrap());
                    at += n + 1;
                } else {
                    out.write(text[at..at + 1]);
                    at += 1;
                }
            }
            ipc::reply_text(who, out[..], words[1], words[2]);
        }
    }
}
