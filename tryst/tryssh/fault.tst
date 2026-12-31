// What ends a connection, or keeps a key from being read.

use trystd::error;

pub enum Fault {
    // The other end closed the connection: no fault where it may.
    Closed,
    Call(Word), // a system call's error
    Protocol(String),
}

impl Fault {
    pub fn because(why: [Tryte]) -> Fault { Fault::Protocol(String::of(why)) }

    pub fn malformed() -> Fault { Fault::because("malformed message") }
}

impl Show for Fault {
    fn show[W: Writer](self, inout w: W) {
        match self {
            Fault::Closed => w.write("connection closed"),
            Fault::Call(code) => error::say(inout w, code),
            Fault::Protocol(why) => w.write(why[..]),
        }
    }
}
