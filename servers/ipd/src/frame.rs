//! Frames: octets, one per tryte, as the network server's are, from the
//! Ethernet header on. Fields of more than one octet are big-endian.
//!
//! The server keeps three, each in a block window of its own, from the
//! window's first tryte, which starts a word (the kernel's memcpy once
//! took words only when both ends started one; its tmove does not
//! care, and the layout stayed): window 0 holds the
//! frame being sent (`Frame::SEND`), window 1 the one received
//! (`Frame::RECV`) and window 2 the datagrams UDP keeps (`Frame::KEPT`).
//! ipd_main makes the three windows, and ends if it cannot, before it
//! serves; nothing touches a frame before that. A window is a page, and
//! every access here is checked to stay inside one: what comes off the
//! wire is looked at only at offsets its length has been checked to hold,
//! so the checks are never what stops a read, but they make each access
//! sound whatever its caller passes.
//!
//! The octets the server copies are in a frame or in a connection's
//! rings (`Ring`), and a `Piece` of either is made only here, inside it,
//! so a copy between pieces (`copy`) is sound for any pieces.

use crate::layout::index::PAGE;
use crate::layout::word::{FRAME_MAX, IO_READ, IO_WRITE, NET_FD, SYS_IOCALL};
use crate::tcp::TBUF;
use crate::{Heap, sys};
use trynum::{B32, Word};

/// Where things are in a frame: the Ethernet header, then what it carries.
pub const DST: usize = 0;
pub const SRC: usize = 6;
pub const TYPE: usize = 12;
pub const HDR: usize = 14;

/// Ethernet types: ARP, 0x0806, and IPv4, 0x0800.
pub const T_ARP: B32 = B32::from_u32(0x0806);
pub const T_IP: B32 = B32::from_u32(0x0800);

/// 0 in a field: no address, no port, a checksum not yet summed.
pub const ZERO: B32 = B32::from_u32(0);
/// 1, what a sequence number or the identification counts on by.
pub const ONE: B32 = B32::from_u32(1);

/// A length or a count as a field. Every `usize` on detrytus is 32 bits,
/// so the 0 is never taken there (the build drops the branch); a field of
/// fewer octets takes the low ones, as `put_n` writes them.
#[inline(always)]
pub fn field(n: usize) -> B32 {
    B32::from_usize(n).unwrap_or(ZERO)
}

/// A one-octet field as a number a sum adds (a protocol in `ip::pseudo`).
#[inline(always)]
pub const fn octet(v: u8) -> B32 {
    B32::from_be_bytes([0, 0, 0, v])
}

/// An Ethernet address, as two halves of 24 bits, high first, as NT_ADDRESS
/// gives the interface's.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Mac {
    pub hi: B32,
    pub lo: B32,
}

impl Mac {
    /// Nobody yet: what an ARP request says of the address it asks for.
    pub const NONE: Mac = Mac { hi: ZERO, lo: ZERO };
    /// ff:ff:ff:ff:ff:ff, every host on the wire.
    pub const BROADCAST: Mac = Mac { hi: B32::from_u32(0xff_ffff), lo: B32::from_u32(0xff_ffff) };
}

/// Block window 0's first tryte, V_BLOCK + BLOCK_T0, as an address: window
/// `k`'s is PAGE * k on. The build checks it is an address.
const T0: usize = {
    let t = crate::layout::V_BLOCK + crate::layout::BLOCK_T0;
    assert!(t > 0 && t < 1 << 31, "the block windows are at no address");
    t as usize
};

/// A frame in one of the server's windows, by its first octet. Its field is
/// private, so a frame is one of the three below and nothing else.
#[derive(Clone, Copy)]
pub struct Frame(*mut u8);

impl Frame {
    /// The frame being sent, in window 0.
    pub const SEND: Frame = Frame::window(0);
    /// The frame received, in window 1.
    pub const RECV: Frame = Frame::window(1);
    /// The datagrams UDP keeps for later receives, in window 2 (udp.rs).
    pub const KEPT: Frame = Frame::window(2);

    /// Block window `k`, from its first tryte.
    const fn window(k: usize) -> Frame {
        Frame((T0 + k * PAGE) as *mut u8)
    }

    /// Whether the `n` octets at `at` are inside the window. The checks
    /// here are compares, not a range's `contains`, which the inliner at
    /// opt-level z leaves a call in each access.
    #[inline(always)]
    fn holds(at: usize, n: usize) -> bool {
        at <= PAGE && n <= PAGE - at
    }

    /// Octet `at`; 0 past the window.
    #[inline(always)]
    pub fn get(self, at: usize) -> u8 {
        if at >= PAGE {
            return 0;
        }
        // SAFETY: self is one of the three windows, made before any frame
        // is touched (the module's head), each a page of mapped octets
        // from its first, and at is below a page.
        unsafe { *self.0.add(at) }
    }

    /// Make octet `at` `v`; nothing past the window.
    #[inline(always)]
    pub fn put(self, at: usize, v: u8) {
        if at >= PAGE {
            return;
        }
        // SAFETY: as get's; the window is writable.
        unsafe { *self.0.add(at) = v }
    }

    /// The big-endian number in the `n` octets at `at`, 2 to 4; 0 for any
    /// other `n`, or past the window.
    #[inline(always)]
    pub fn get_n(self, at: usize, n: usize) -> B32 {
        if n < 2 || n > 4 || !Frame::holds(at, n) {
            return ZERO;
        }
        // SAFETY: ip_ngetn reads the n octets at its address, 2 to 4 of
        // them, and nothing else; they are inside the window (get's).
        unsafe { sys::ip_ngetn(self.0.add(at), n) }
    }

    /// Write `v` as `n` big-endian octets at `at`, 2 to 4, the low ones of
    /// `v`; nothing for any other `n`, or past the window.
    #[inline(always)]
    pub fn put_n(self, at: usize, v: B32, n: usize) {
        if n < 2 || n > 4 || !Frame::holds(at, n) {
            return;
        }
        // SAFETY: ip_nputn writes the n octets at its address, 2 to 4 of
        // them, and nothing else; they are inside the window (put's).
        unsafe { sys::ip_nputn(self.0.add(at), v, n) }
    }

    /// The number in the `n` trytes at `at` (1 to 4), big-endian, each read
    /// with its sign, as the assembly server read what a client gave:
    /// trytes that are not octets give what they gave there, which may be
    /// below 0 or past 2^32; 0 for any other `n`, or past the window.
    pub fn tget_n(self, at: usize, n: usize) -> Word {
        if n < 1 || n > 4 || !Frame::holds(at, n) {
            return Word::ZERO;
        }
        // ip_words is a word-aligned word of ipd.s's that nothing else
        // holds, and a word loaded is in a word's range.
        // SAFETY: ip_tgetn reads the n trytes at its address (1 to 4, in
        // the window: get's) and writes one word at out; lw reads it back.
        unsafe {
            let out = (&raw const sys::ip_words).cast_mut();
            sys::ip_tgetn(self.0.add(at), n, out);
            sys::lw(out)
        }
    }

    /// Write `v` as `n` big-endian trytes at `at` (1 to 4), as the assembly
    /// server's ip_putn did: octets when `v`, taken as a signed 32-bit
    /// value, fits them, and that server's trytes when not; nothing for
    /// any other `n`, or past the window.
    pub fn tput_n(self, at: usize, v: B32, n: usize) {
        if n < 1 || n > 4 || !Frame::holds(at, n) {
            return;
        }
        // SAFETY: ip_tputn writes the n trytes at its address, 1 to 4 of
        // them and inside the window (put's), and nothing else.
        unsafe { sys::ip_tputn(self.0.add(at), v, n) }
    }

    /// The Ethernet address at `at`.
    pub fn get_mac(self, at: usize) -> Mac {
        Mac { hi: self.get_n(at, 3), lo: self.get_n(at + 3, 3) }
    }

    pub fn put_mac(self, at: usize, m: Mac) {
        self.put_n(at, m.hi, 3);
        self.put_n(at + 3, m.lo, 3);
    }

    /// The Internet checksum of the `n` octets at `at`, starting from the
    /// sum `start` (0, or a pseudo-header's): 0 over a header or message
    /// holding its own checksum when that is right (servers/ipd/ip_sum.s).
    /// Past the window it is not 0, the sum of damage, though no caller's
    /// lengths reach there.
    pub fn sum(self, at: usize, n: usize, start: B32) -> B32 {
        if !Frame::holds(at, n) {
            return ONE;
        }
        // SAFETY: ip_sum reads the n octets at its address, inside the
        // window (get's), and nothing else.
        unsafe { sys::ip_sum(self.0.add(at), n, start) }
    }

    /// Copy `n` octets from `from` at `src` to this frame at `at`, which may
    /// be the same frame, the two ranges overlapping either way.
    pub fn copy(self, at: usize, from: Frame, src: usize, n: usize) {
        copy([from.piece(src, n), Piece::NONE], [self.piece(at, n), Piece::NONE]);
    }

    /// The `n` octets at `at`, as many of them as the window holds.
    pub fn piece(self, at: usize, n: usize) -> Piece {
        let at = at.min(PAGE);
        Piece { at: self.0.wrapping_add(at), n: n.min(PAGE - at) }
    }

    /// The frame's address, as a call's argument.
    pub fn addr(self) -> Word {
        sys::addr(self.0)
    }
}

/// Octets in a frame's window or a connection's ring: where they start, and
/// how many. Made only by `Frame::piece` and `Ring::pieces`, each of which
/// keeps it inside its window or ring.
#[derive(Clone, Copy)]
pub struct Piece {
    at: *mut u8,
    n: usize,
}

impl Piece {
    /// No octets.
    pub const NONE: Piece = Piece { at: core::ptr::null_mut(), n: 0 };

    pub fn len(self) -> usize {
        self.n
    }

    /// Its first octet's address, as a call's argument (the kernel's copies
    /// to and from a client, which check what they are given).
    pub fn addr(self) -> Word {
        sys::addr(self.at)
    }

    /// The octets after its first `k`: inside it still.
    fn skip(self, k: usize) -> Piece {
        let k = k.min(self.n);
        Piece { at: self.at.wrapping_add(k), n: self.n - k }
    }
}

/// A connection's two rings, `TBUF` octets to send then `TBUF` received,
/// from the heap, starting a word. Made only by `take`, from room the heap
/// has given for good.
#[derive(Clone, Copy)]
pub struct Ring(*mut u8);

impl Ring {
    /// A pair from the heap: None if it cannot grow to hold them.
    pub fn take(heap: &mut Heap) -> Option<Ring> {
        heap.words(2 * TBUF).map(Ring)
    }

    /// Where `n` octets are, `at` past the first, in the receive ring (else
    /// the transmit ring) whose first is at `start`: up to its end, and the
    /// rest from its start (0 octets there if none wrap). Each piece is cut
    /// to the ring, so what a caller asks past it (`start` below `TBUF` and
    /// `at + n` at most `TBUF`, as every caller's are) is not given.
    pub fn pieces(self, rx: bool, start: usize, at: usize, n: usize) -> [Piece; 2] {
        let base = if rx { self.0.wrapping_add(TBUF) } else { self.0 };
        let from = wrap(start.min(TBUF) + at.min(TBUF)).min(TBUF);
        let first = n.min(TBUF - from);
        let second = (n - first).min(TBUF);
        [Piece { at: base.wrapping_add(from), n: first }, Piece { at: base, n: second }]
    }
}

/// An offset into a ring, below `2 * TBUF`, brought below `TBUF`.
pub fn wrap(at: usize) -> usize {
    if at >= TBUF { at - TBUF } else { at }
}

/// Copy the octets of `from`'s pieces, in order, to `to`'s, as many as
/// both hold: a piece of one may span the end of one of the other's. Every
/// move of a connection's octets within the server goes through here, and
/// the assembly leaf `ip_tcopy`.
pub fn copy(from: [Piece; 2], to: [Piece; 2]) {
    let (mut i, mut j) = (0, 0);
    let (mut a, mut b) = (from[0], to[0]);
    loop {
        if a.n == 0 {
            i += 1;
            if i == 2 {
                return;
            }
            a = from[i];
        } else if b.n == 0 {
            j += 1;
            if j == 2 {
                return;
            }
            b = to[j];
        } else {
            let n = a.n.min(b.n);
            // ip_tcopy copies as through a temporary, so the two may overlap
            // either way, the same frame's octets included.
            // SAFETY: a piece is inside a made window or a ring (its makers),
            // mapped and writable, and n is at most either's length.
            unsafe { sys::ip_tcopy(a.at, b.at, n) };
            (a, b) = (a.skip(n), b.skip(n));
        }
    }
}

/// Put the first `n` octets of `Frame::SEND` on the wire, through the
/// network server's descriptor, NET_FD, which init lets only the IP
/// server inherit, waiting until they have left: what the network server
/// said when it failed.
pub fn send(n: usize) -> Result<(), Word> {
    let r = sys::call(SYS_IOCALL, &[NET_FD, IO_WRITE, Frame::SEND.addr(), sys::word(n)]);
    if r < Word::ZERO { Err(r) } else { Ok(()) }
}

/// Take the frame the network server has for us into `Frame::RECV`: its
/// length, or why there is none (negative).
pub fn receive() -> Word {
    sys::call(SYS_IOCALL, &[NET_FD, IO_READ, Frame::RECV.addr(), FRAME_MAX])
}
