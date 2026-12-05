//! Frames: octets, one per tryte, as the network server's are, from the
//! Ethernet header on. Fields of more than one octet are big-endian.
//!
//! The server keeps two, each in a block window of its own, from the
//! window's first tryte, which starts a word, so that the kernel copies a
//! frame between it and the network server's a word at a time (its
//! memcpy takes words only when both ends start one): window 0 holds the
//! frame being sent (`Frame::SEND`) and window 1 the one received
//! (`Frame::RECV`). A window is a page, and a frame at most FRAME_MAX
//! octets, so every offset below FRAME_MAX stays in the window; what
//! comes off the wire is read only at offsets its length has been checked
//! to hold.

use crate::layout::*;
use crate::sys;

/// Where things are in a frame: the Ethernet header, then what it carries.
pub const DST: usize = 0;
pub const SRC: usize = 6;
pub const TYPE: usize = 12;
pub const HDR: usize = 14;

/// Ethernet types: ARP, 0x0806, and IPv4, 0x0800.
pub const T_ARP: u32 = 0x0806;
pub const T_IP: u32 = 0x0800;

/// An Ethernet address, as two halves of 24 bits, high first, as NT_ADDRESS
/// gives the interface's.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Mac {
    pub hi: u32,
    pub lo: u32,
}

impl Mac {
    /// Nobody yet: what an ARP request says of the address it asks for.
    pub const NONE: Mac = Mac { hi: 0, lo: 0 };
    /// ff:ff:ff:ff:ff:ff, every host on the wire.
    pub const BROADCAST: Mac = Mac { hi: 0xff_ffff, lo: 0xff_ffff };
}

/// A frame in one of the server's windows, by its first octet.
#[derive(Clone, Copy)]
pub struct Frame(*mut u8);

impl Frame {
    /// The frame being sent, in window 0.
    pub const SEND: Frame = Frame::window(0);
    /// The frame received, in window 1.
    pub const RECV: Frame = Frame::window(1);

    /// Block window `k`, from its first tryte (udp.rs keeps its slots in
    /// window 2).
    pub const fn window(k: i64) -> Frame {
        Frame((V_BLOCK + k * PAGE + BLOCK_T0) as usize as *mut u8)
    }

    /// Octet `at`.
    #[inline(always)]
    pub fn get(self, at: usize) -> u32 {
        unsafe { *self.0.add(at) as u32 }
    }

    /// Make octet `at` the low 8 bits of `v`.
    #[inline(always)]
    pub fn put(self, at: usize, v: u32) {
        unsafe { *self.0.add(at) = v as u8 }
    }

    /// The big-endian number in the `n` octets at `at`, 1 to 4.
    pub fn get_n(self, at: usize, n: usize) -> u32 {
        let mut v = 0;
        for i in 0..n {
            v = v << 8 | self.get(at + i);
        }
        v
    }

    /// Write `v` as `n` big-endian octets at `at`, 1 to 4.
    pub fn put_n(self, at: usize, v: u32, n: usize) {
        for i in 0..n {
            self.put(at + n - 1 - i, v >> (8 * i));
        }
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
    /// holding its own checksum when that is right (user/ip_sum.s).
    pub fn sum(self, at: usize, n: usize, start: u32) -> u16 {
        sys::sum(self.0.wrapping_add(at), n, start) as u16
    }

    /// Copy `n` octets from `from` at `src` to this frame at `at`.
    pub fn copy(self, at: usize, from: Frame, src: usize, n: usize) {
        unsafe { core::ptr::copy_nonoverlapping(from.0.add(src), self.0.add(at), n) };
    }

    /// The frame's address, as a call's argument.
    pub fn addr(self) -> i64 {
        sys::addr(self.0)
    }

    /// Octet `at`'s address.
    pub fn at(self, at: usize) -> *mut u8 {
        self.0.wrapping_add(at)
    }
}

/// Put the first `n` octets of `Frame::SEND` on the wire, through the
/// network server `net`, waiting until they have left: what NT_SEND said
/// when it failed.
pub fn send(net: i64, n: usize) -> Result<(), i64> {
    let r = sys::call(SYS_CALL, net, NT_SEND, Frame::SEND.addr(), n as i64, 0);
    if r < 0 { Err(r) } else { Ok(()) }
}

/// Take the frame the network server `net` has for us into `Frame::RECV`:
/// its length, or why there is none (negative).
pub fn receive(net: i64) -> i64 {
    sys::call(SYS_CALL, net, NT_RECEIVE, Frame::RECV.addr(), FRAME_MAX, 0)
}
