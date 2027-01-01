// tstdev: calls of a device's server that no program of the disk makes, for
// tests/test_devices.py. Each says what it was answered, a number a line.
//
// tstdev PATH: reads of the device at PATH of 0, 1, 243, 244 and -1 trytes, one
// of 5 to where nothing is mapped, and a seek, which it has not; then the same
// in writes, of 0, 5, 243, 244 and -1.
// tstdev ask PID HANDLE: a call of process PID, by its number, of an
// operation no device has.
// tstdev pass PID: take one call, and pass it to PID as the file server
// passes an open; it says what the kernel answered, 0 if it was passed.

use layout::IO_LSEEK;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::SYS_CALL;
use layout::SYS_IOCALL;
use layout::SYS_PASS;
use trystd::env;
use trystd::fs;
use trystd::io;
use trystd::ipc;
use trystd::ipc::Received;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

const NOWHERE: Word = 3000000000000;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let number = fn(i: Word) env::number(args.at(i), 10, 10).unwrap_or(0);
    if args.at(1).same("ask") {
        // SAFETY: the servers asked take these words as numbers alone.
        say(unsafe { tst_sys(SYS_CALL, number(2), 1, number(3), 0, 0) });
        return 0;
    }
    if args.at(1).same("pass") {
        loop {
            if let Received::Call(who, _, _) = ipc::receive() {
                // SAFETY: the call names no memory.
                say(unsafe { tst_sys(SYS_PASS, who, number(2), 0, 0, 0) });
                return 0;
            }
        }
    }
    if args.at(1).same("drawn") {
        drawn(args.at(2));
        return 0;
    }
    if args.at(1).same("zeros") {
        zeros(args.at(2));
        return 0;
    }
    let mut buf: [Tryte; 300] = [7; 300];
    // SAFETY: taking an address reads nothing.
    let at = unsafe { builtin::addr_mut(buf[0]) as Word };
    for op in [IO_READ, IO_WRITE][..] {
        let file = if op == IO_READ { fs::open(args.at(1)) } else { fs::open_to_write(args.at(1)) };
        let file = file.unwrap();
        // SAFETY: no size here is past buf's.
        let ask = fn(op: Word, at: Word, n: Word) say(unsafe { tst_sys(SYS_IOCALL, file.fd(), op, at, n, 0) });
        let sizes = if op == IO_READ { [0, 1, 243, 244, -1] } else { [0, 5, 243, 244, -1] };
        for n in sizes[..] {
            ask(op, at, n);
        }
        ask(op, NOWHERE, 5);
        ask(IO_LSEEK, 0, 0);
    }
    0
}

// Read 243 trytes, and say how many came and how many are not 0.
fn zeros(path: [Tryte]) {
    let file = fs::open(path).unwrap();
    let mut buf: [Tryte; 243] = [7; 243];
    say(io::read(file.fd(), inout buf[..]).unwrap());
    let mut other = 0;
    for t in buf[..] {
        if t != 0 {
            other += 1;
        }
    }
    say(other);
}

// Read 64 trytes, and say how many came and how many fours of them are
// one value over.
fn drawn(path: [Tryte]) {
    let file = fs::open(path).unwrap();
    let mut buf: [Tryte; 64] = [7; 64];
    say(io::read(file.fd(), inout buf[..]).unwrap());
    let mut alike = 0;
    for i in 0..16 {
        let four = buf[4 * i..4 * i + 4];
        if four[0] == four[1] && four[1] == four[2] && four[2] == four[3] {
            alike += 1;
        }
    }
    say(alike);
}

fn say(n: Word) { println("{}", n); }
