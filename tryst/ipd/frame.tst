// Frames: octets, one per tryte, as the network server's are, from the
// Ethernet header on. Fields of more than one octet are big-endian, read
// and written through tryst/octets.
//
// The server keeps its frames each in a block window of its own, from
// the window's first tryte, which starts a word: window 0 holds the frame
// being sent (`Frame::send()`), window 1 the one received
// (`Frame::recv()`) and window 2 the datagrams UDP keeps
// (`Frame::kept()`); windows 3 on are the send ring's slots
// (`Frame::slot`, tx.tst), where TCP's frames wait for the sender thread.
// ipd_main makes every window, and ends if it cannot, before it serves;
// nothing touches a frame before that. A window
// is a page, and every access here stays inside one: what comes off the
// wire is looked at only at offsets its length has been checked to hold,
// so the checks are never what stops a read, but they keep each access
// inside its window whatever its caller passes. An offset below 0, which
// the Rust's usize could not be, panics in Tryst's indexing rather than
// read outside it.
//
// The octets the server copies are in a frame or in a connection's rings
// (`Ring`), and a `Piece` of either is made only here, inside it, so a
// copy between pieces (`copy`) is sound for any pieces.
//
// The Rust's constants of a struct type (Frame::SEND, Mac::NONE) are
// functions: a Tryst const holds a number, never a struct. TBUF is
// here, not in tcp.tst, so that this module's tests need nothing of TCP.

use layout::BLOCK_T0;
use layout::FRAME_MAX;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::NET_FD;
use layout::PAGE;
use layout::SYS_IOCALL;
use layout::V_BLOCK;
use heap::Heap;
use octets::u32::U32;

// Where things are in a frame: the Ethernet header, then what it carries.
pub const DST: Word = 0;
pub const SRC: Word = 6;
pub const TYPE: Word = 12;
pub const HDR: Word = 14;

// Ethernet types, as get_n(TYPE, 2) reads them: ARP and IPv4.
pub const T_ARP: Word = 0x0806;
pub const T_IP: Word = 0x0800;

// The octets of each of a connection's two rings: four pages.
pub const TBUF: Word = 4 * PAGE;

// Block window 0's first tryte: window k's is PAGE * k on.
const T0: Word = V_BLOCK + BLOCK_T0;

// A length or a count as a field. Every one the server has is below 2^32,
// as the Rust's usize was; a field of fewer octets takes the low ones, as
// `put_n` writes them. The Rust's ZERO and ONE are field(0), no address,
// no port, a checksum not yet summed, and field(1), what a sequence number
// or the identification counts on by: `zero` is a register's name, which
// nothing in Tryst may have.
pub fn field(n: Word) -> U32 {
    U32::wrap(n)
}

// An Ethernet address, as two halves of 24 bits, high first, as NT_ADDRESS
// gives the interface's.
#[derive(Copy, Clone, Eq)]
pub struct Mac {
    pub hi: U32,
    pub lo: U32,
}

impl Mac {
    // Nobody yet: what an ARP request says of the address it asks for.
    pub fn none() -> Mac {
        Mac { hi: field(0), lo: field(0) }
    }

    // ff:ff:ff:ff:ff:ff, every host on the wire.
    pub fn broadcast() -> Mac {
        Mac { hi: U32::wrap(16777215), lo: U32::wrap(16777215) }
    }
}

// A frame in one of the server's windows, by its first octet's address.
// Its field is private, so a frame is one of the windows below and nothing
// else.
#[derive(Copy, Clone)]
pub struct Frame {
    at: Word,
}

// Whether the `n` octets at `at` are inside a window.
fn holds(at: Word, n: Word) -> bool {
    at <= PAGE && n <= PAGE - at
}

impl Frame {
    // The frame being sent, in window 0.
    pub fn send() -> Frame {
        Frame { at: T0 }
    }

    // The frame received, in window 1.
    pub fn recv() -> Frame {
        Frame { at: T0 + PAGE }
    }

    // The datagrams UDP keeps for later receives, in window 2 (udp.tst).
    pub fn kept() -> Frame {
        Frame { at: T0 + 2 * PAGE }
    }

    // Slot `k` of the send ring, 0 to tx::SLOTS - 1, in window 3 + k
    // (below NWIN, or ipd_main's
    // window call for it fails, and the server ends before it serves).
    pub fn slot(k: Word) -> Frame {
        Frame { at: T0 + (3 + k) * PAGE }
    }

    // The window's page of octets, to read.
    fn octets(self) -> [Tryte] from self {
        // SAFETY: self is one of the windows, made before any frame
        // is touched (the module's head), each a page of mapped trytes
        // from its first, and no Tryst value is in them.
        unsafe { builtin::slice(self.at as *const Tryte, PAGE) }
    }

    // ... and to write: through a copy of the frame, since a Frame names
    // its window and holds none of it.
    fn octets_mut(inout self) -> [Tryte] from self {
        // SAFETY: as octets'; the windows are writable, and nothing else
        // in the server holds a view of one while this is live.
        unsafe { builtin::slice(self.at as *const Tryte, PAGE) }
    }

    // Octet `at`; 0 past the window.
    pub fn get(self, at: Word) -> Word {
        if at >= PAGE {
            return 0;
        }
        octets::field::get(self.octets(), at)
    }

    // Make octet `at` the low eight bits of `v`; nothing past the window.
    pub fn put(self, at: Word, v: Word) {
        if at >= PAGE {
            return;
        }
        let mut me = self;
        let o = me.octets_mut();
        octets::field::put(inout o, at, v);
    }

    // The big-endian number in the `n` octets at `at`, 2 to 4; 0 for any
    // other `n`, or past the window.
    pub fn get_n(self, at: Word, n: Word) -> U32 {
        if n < 2 || n > 4 || !holds(at, n) {
            return field(0);
        }
        octets::field::get_n(self.octets(), at, n)
    }

    // Write `v` as `n` big-endian octets at `at`, 2 to 4, the low ones of
    // `v`; nothing for any other `n`, or past the window.
    pub fn put_n(self, at: Word, v: U32, n: Word) {
        if n < 2 || n > 4 || !holds(at, n) {
            return;
        }
        let mut me = self;
        let o = me.octets_mut();
        octets::field::put_n(inout o, at, v, n);
    }

    // The number in the `n` trytes at `at` (1 to 4), big-endian, each read
    // with its sign, as the assembly server read what a client gave:
    // trytes that are not octets give what they gave there, which may be
    // below 0 or past 2^32; 0 for any other `n`, or past the window. Four
    // trytes of 9,841 make well under a word, so nothing wraps.
    pub fn tget_n(self, at: Word, n: Word) -> Word {
        if n < 1 || n > 4 || !holds(at, n) {
            return 0;
        }
        tget(self.octets(), at, n)
    }

    // Write `v` as `n` big-endian trytes at `at` (1 to 4), as the assembly
    // server's ip_putn did: `v` taken as a signed 32-bit value, then rem
    // and div by 256 from the last. So octets when it fits them, and that
    // server's trytes, below 0 for a negative value, when not; nothing for
    // any other `n`, or past the window. `%` keeps the dividend's sign and
    // `/` truncates, as rem and div did.
    pub fn tput_n(self, at: Word, v: U32, n: Word) {
        if n < 1 || n > 4 || !holds(at, n) {
            return;
        }
        let mut me = self;
        let o = me.octets_mut();
        tput(inout o, at, v, n);
    }

    // The Ethernet address at `at`.
    pub fn get_mac(self, at: Word) -> Mac {
        Mac { hi: self.get_n(at, 3), lo: self.get_n(at + 3, 3) }
    }

    pub fn put_mac(self, at: Word, m: Mac) {
        self.put_n(at, m.hi, 3);
        self.put_n(at + 3, m.lo, 3);
    }

    // The Internet checksum of the `n` octets at `at`, starting from the
    // sum `start` (0, or a pseudo-header's): 0 over a header or message
    // holding its own checksum when that is right. Past the window it is
    // not 0, the sum of damage, though no caller's lengths reach there.
    pub fn sum(self, at: Word, n: Word, start: U32) -> U32 {
        if !holds(at, n) {
            return field(1);
        }
        let o = self.octets();
        octets::sum::sum(o[at..at + n], start)
    }

    // Copy `n` octets from `source` at `src` to this frame at `at`, which
    // may be the same frame, the two ranges overlapping either way.
    pub fn copy(self, at: Word, source: Frame, src: Word, n: Word) {
        copy([source.piece(src, n), Piece::none()], [self.piece(at, n), Piece::none()]);
    }

    // The `n` octets at `at`, as many of them as the window holds: none
    // for a count below 0, and an offset below 0 taken as 0, so that a
    // piece is inside its window whatever it is asked.
    pub fn piece(self, at: Word, n: Word) -> Piece {
        let at = builtin::min(builtin::max(at, 0), PAGE);
        Piece { at: self.at + at, n: builtin::min(builtin::max(n, 0), PAGE - at) }
    }

    // The frame's address, as a call's argument.
    pub fn addr(self) -> Word {
        self.at
    }
}

// tget_n's and tput_n's work on any trytes, the window's or a test's
// (tests.tst), for `n` trytes at `at` that `o` holds.
fn tget(o: [Tryte], at: Word, n: Word) -> Word {
    let mut v = 0;
    for i in at..at + n {
        v = v * 256 + o[i] as Word;
    }
    v
}

fn tput(inout o: [Tryte], at: Word, v: U32, n: Word) {
    let mut x = v.word();
    if x >= 2147483648 {
        x -= 4294967296; // 2^31 and past are the negative i32s
    }
    let mut i = at + n;
    while i > at {
        i -= 1;
        o[i] = (x % 256) as Tryte;
        x = x / 256;
    }
}

// Octets in a frame's window or a connection's ring: the address of the
// first, and how many. Made only by `Frame::piece` and `Ring::pieces`,
// each of which keeps it inside its window or ring, and by `none`.
#[derive(Copy, Clone)]
pub struct Piece {
    at: Word,
    n: Word,
}

impl Piece {
    // No octets.
    pub fn none() -> Piece {
        Piece { at: 0, n: 0 }
    }

    pub fn len(self) -> Word {
        self.n
    }

    // Its first octet's address, as a call's argument (the kernel's copies
    // to and from a client, which check the client's side).
    pub fn addr(self) -> Word {
        self.at
    }

    // The octets after its first `k`: inside it still.
    fn skip(self, k: Word) -> Piece {
        let k = builtin::min(builtin::max(k, 0), self.n);
        Piece { at: self.at + k, n: self.n - k }
    }
}

// A connection's two rings, `TBUF` octets to send then `TBUF` received,
// from the heap, starting a word. Made only by `take`, from room the heap
// has given for good.
#[derive(Copy, Clone)]
pub struct Ring {
    at: Word,
}

impl Ring {
    // A pair from the heap: None if it cannot grow to hold them.
    pub fn take(inout heap: Heap) -> Option[Ring] {
        match heap.words(2 * TBUF) {
            Some(at) => Some(Ring { at: at }),
            None => None,
        }
    }

    // Where `n` octets are, `at` past the first, in the receive ring (else
    // the transmit ring) whose first is at `start`: up to its end, and the
    // rest from its start (0 octets there if none wrap). Each piece is cut
    // to the ring, so what a caller asks past it (`start` below `TBUF` and
    // `at + n` at most `TBUF`, as every caller's are) is not given, and a
    // number below 0 counts as 0.
    pub fn pieces(self, rx: bool, start: Word, at: Word, n: Word) -> [Piece; 2] {
        let base = if rx { self.at + TBUF } else { self.at };
        let start = builtin::min(builtin::max(start, 0), TBUF);
        let at = builtin::min(builtin::max(at, 0), TBUF);
        let n = builtin::max(n, 0);
        let first_at = builtin::min(wrap(start + at), TBUF);
        let first = builtin::min(n, TBUF - first_at);
        let second = builtin::min(n - first, TBUF);
        [Piece { at: base + first_at, n: first }, Piece { at: base, n: second }]
    }
}

// An offset into a ring, below `2 * TBUF`, brought below `TBUF`.
pub fn wrap(at: Word) -> Word {
    if at >= TBUF { at - TBUF } else { at }
}

// Copy the octets of `src`'s pieces, in order, to `dst`'s, as many as both
// hold: a piece of one may span the end of one of the other's. Every move
// of a connection's octets within the server goes through here.
pub fn copy(src: [Piece; 2], dst: [Piece; 2]) {
    let mut i = 0;
    let mut j = 0;
    let mut a = src[0];
    let mut b = dst[0];
    loop {
        if a.n == 0 {
            i += 1;
            if i == 2 {
                return;
            }
            a = src[i];
        } else if b.n == 0 {
            j += 1;
            if j == 2 {
                return;
            }
            b = dst[j];
        } else {
            let n = builtin::min(a.n, b.n);
            // builtin::copy is tmove, which copies as through a temporary,
            // so the two may overlap either way, the same frame's octets
            // included.
            // SAFETY: a piece is inside a made window or a ring (its
            // makers), mapped and writable, with no Tryst value in it, and
            // n is at most either's length.
            unsafe { builtin::copy(b.at as *mut Tryte, a.at as *const Tryte, n) };
            a = a.skip(n);
            b = b.skip(n);
        }
    }
}

// Put the first `n` octets of `Frame::send()` on the wire, waiting until
// they have left (write): what the network server said when it failed.
pub fn send(n: Word) -> Result[(), Word] {
    write(Frame::send(), n)
}

// Put the first `n` octets of frame `f` on the wire, through the network
// server's descriptor, NET_FD, which init lets only the IP server
// inherit, waiting until they have left: what the network server said
// when it failed. The server's thread sends window 0 so, and the sender
// thread the ring's slots (tx.tst); the descriptor is the process's, so
// either may. In place, not sys.tst's, as heap.tst's brk is.
pub fn write(f: Frame, n: Word) -> Result[(), Word] {
    // SAFETY: the network server reads the frame through the kernel, which
    // checks the window's n trytes are the server's.
    let r = unsafe { builtin::sys(SYS_IOCALL, NET_FD, IO_WRITE, f.addr(), n, 0) };
    if r < 0 { Err(r) } else { Ok(()) }
}

// Take the frame the network server has for us into `Frame::recv()`: its
// length, or why there is none (negative).
pub fn receive() -> Word {
    // SAFETY: the kernel writes at most FRAME_MAX trytes, window 1's page,
    // where no Tryst value is.
    unsafe { builtin::sys(SYS_IOCALL, NET_FD, IO_READ, Frame::recv().addr(), FRAME_MAX, 0) }
}

// What ipd.s's ip_tgetn read: each tryte with its sign, times 256 from
// the first.
#[test]
fn tget_reads_signed_trytes_big_endian() {
    let o: [Tryte; 4] = [1, 2, 3, 4];
    assert(tget(o[..], 0, 4) == 16909060); // 0x01020304
    assert(tget(o[..], 1, 2) == 515);
    let neg: [Tryte; 3] = [0, -1, 300];
    assert(tget(neg[..], 1, 1) == -1);
    assert(tget(neg[..], 1, 2) == -256 + 300); // not an octet: as ipd.s gave it
    assert(tget(neg[..], 0, 3) == -256 + 300);
}

// What ipd.s's ip_tputn wrote: rem and div by 256 from the last, on the
// value as a signed 32-bit one.
#[test]
fn tput_writes_octets_and_negative_trytes_as_ipd_s() {
    let mut o: [Tryte; 6] = [7; 6];
    tput(inout o[..], 1, U32::wrap(16909060), 4);
    assert(o[0] == 7 && o[1] == 1 && o[2] == 2 && o[3] == 3 && o[4] == 4 && o[5] == 7);
    // 2^32 - 1 is -1 as an i32, and div truncates: -1 in the last tryte,
    // none 255, and 0 before it.
    tput(inout o[..], 0, U32::wrap(4294967295), 3);
    assert(o[0] == 0 && o[1] == 0 && o[2] == -1 && o[3] == 3);
    // -300 (2^32 - 300): rem -44, then div -1, rem -1.
    tput(inout o[..], 0, U32::wrap(4294966996), 2);
    assert(o[0] == -1 && o[1] == -44);
    // A value past what the trytes hold keeps its low octets.
    tput(inout o[..], 0, U32::wrap(65538), 2);
    assert(o[0] == 0 && o[1] == 2);
    // 2^31 - 1, the largest positive i32, stays positive.
    tput(inout o[..], 0, U32::wrap(2147483647), 4);
    assert(o[0] == 127 && o[1] == 255 && o[2] == 255 && o[3] == 255);
    // ... and 2^31 is the smallest negative: -128 then zeros.
    tput(inout o[..], 0, U32::wrap(2147483648), 4);
    assert(o[0] == -128 && o[1] == 0 && o[2] == 0 && o[3] == 0);
    assert(tget(o[..], 0, 4) == -2147483648);
}

#[test]
fn holds_is_inside_a_window() {
    assert(holds(0, PAGE));
    assert(holds(PAGE, 0));
    assert(!holds(PAGE, 1));
    assert(!holds(1, PAGE));
    assert(!holds(PAGE + 1, 0));
}

// A piece is inside its window whatever it is asked.
#[test]
fn a_frame_piece_stays_in_its_window() {
    let f = Frame::recv();
    let p = f.piece(10, 20);
    assert(p.addr() == f.addr() + 10 && p.len() == 20);
    let p = f.piece(PAGE - 5, 20);
    assert(p.addr() == f.addr() + PAGE - 5 && p.len() == 5);
    let p = f.piece(PAGE + 7, 20);
    assert(p.addr() == f.addr() + PAGE && p.len() == 0);
    let p = f.piece(-3, 4);
    assert(p.addr() == f.addr() && p.len() == 4);
    let p = f.piece(3, -4);
    assert(p.len() == 0);
    let p = f.piece(0, PAGE).skip(PAGE - 1);
    assert(p.addr() == f.addr() + PAGE - 1 && p.len() == 1);
    let p = f.piece(0, 9).skip(20);
    assert(p.addr() == f.addr() + 9 && p.len() == 0);
    let p = Piece::none();
    assert(p.len() == 0);
}

// A ring's octets: up to its end, then on from its start.
#[test]
fn ring_pieces_wrap_and_stay_in_the_ring() {
    let r = Ring { at: 3000 };
    let q = r.pieces(false, 10, 5, 100);
    assert(q[0].addr() == 3015 && q[0].len() == 100 && q[1].addr() == 3000 && q[1].len() == 0);
    let q = r.pieces(true, TBUF - 10, 4, 100);
    assert(q[0].addr() == 3000 + TBUF + TBUF - 6 && q[0].len() == 6);
    assert(q[1].addr() == 3000 + TBUF && q[1].len() == 94);
    // Past the start, at wraps first: TBUF - 1 + 3 is 2 from the start.
    let q = r.pieces(false, TBUF - 1, 3, 1);
    assert(q[0].addr() == 3002 && q[0].len() == 1 && q[1].len() == 0);
    // More than the ring: cut to it.
    let q = r.pieces(false, 0, 0, 3 * TBUF);
    assert(q[0].len() == TBUF && q[1].len() == TBUF);
    assert(wrap(TBUF) == 0 && wrap(TBUF - 1) == TBUF - 1);
}

// frame::copy between two local buffers' pieces: the move a ring's octets
// make, a piece of one spanning two of the other's.
#[test]
fn copy_moves_across_pieces() {
    let src: [Tryte; 6] = [1, 2, 3, 4, 5, 6];
    let mut dst: [Tryte; 6] = [0; 6];
    // SAFETY: the addresses of the two local arrays, which the pieces name
    // no further than their six trytes.
    let s = unsafe { builtin::addr(src[0]) as Word };
    let d = unsafe { builtin::addr_mut(dst[0]) as Word };
    copy(
        [Piece { at: s, n: 4 }, Piece { at: s + 4, n: 2 }],
        [Piece { at: d + 3, n: 3 }, Piece { at: d, n: 3 }],
    );
    assert(dst[3] == 1 && dst[4] == 2 && dst[5] == 3);
    assert(dst[0] == 4 && dst[1] == 5 && dst[2] == 6);
}
