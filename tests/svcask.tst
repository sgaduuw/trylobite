// svcask OP [WORD]: (OP one digit) call svcd's `svc` with operation OP
// and say what it replied (a negative one is an error number), then, for
// status, the buffer's text, for tests/test_svctl.py: svctl only asks
// what a well-behaved caller would, with a name it has checked, and
// says only the names of the status.
//
// With no WORD the call has no arguments. With one, the call names a
// buffer: for status (OP 0) a buffer of 4,096 trytes for svcd to fill,
// for every other operation WORD itself, its trytes, as a service's
// name. `unmapped` is the exception, a status buffer at USER_TOP, the
// first tryte past this process's memory, where svcd's copy must fail,
// `unmapped-name` a name of 10 trytes there (a length svcd reads, so that
// the copy fails and not the length check), and `long` a name of 300 `a`s,
// more than a shell line of 240 can type and more than svcd reads.

use layout::LOOKUP_NOW;
use layout::SVC_STATUS;
use layout::SYS_CALL;
use layout::SYS_LOOKUP;
use layout::USER_TOP;
use trystd::env;
use trystd::io;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

const SIZE: Word = 4096;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let op = env::number(args.at(1), 10, 1).unwrap();
    let word = args.at(if argc > 2 { 2 } else { 0 });
    let mut buf = Vec::of(word);
    if word.same("long") {
        buf.truncate(0);
        for _ in 0..300 {
            buf.push('a');
        }
    }
    let name = buf.len();
    while buf.len() < SIZE {
        buf.push(0);
    }
    // SAFETY: only the address is taken.
    let own = unsafe { builtin::addr_mut(buf[0]) as Word };
    let (at, size) = if argc <= 2 {
        (0, 0)
    } else if word.same("unmapped") {
        (USER_TOP, SIZE)
    } else if word.same("unmapped-name") {
        (USER_TOP, 10)
    } else {
        (own, if op == SVC_STATUS { SIZE } else { name })
    };
    let svc = "svc\0";
    // SAFETY: the name is a string ended by a 0, and svcd reads or writes only
    // the trytes named, which are buf's or none of this process's.
    let reply = unsafe {
        let svcd = tst_sys(SYS_LOOKUP, builtin::addr(svc[0]) as Word, LOOKUP_NOW, 0, 0, 0);
        tst_sys(SYS_CALL, svcd, op, at, size, 0)
    };
    println("svcask reply={}", reply);
    if op == SVC_STATUS && at == own && reply > 0 {
        io::write_all(io::STDOUT, buf[..reply.min(SIZE)]).unwrap();
    }
    0
}
