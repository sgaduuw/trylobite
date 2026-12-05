//! The kernel's calls, through user/ipd-rs.s's stubs, as the file
//! server has them (user/rust/fsd/src/sys.rs): `ip_sys` takes each
//! argument as a signed i32, and leaves a1 to a5 for `ip_more`. Words
//! that may not fit an i32 go through memory, with detrytus' word
//! builtins, in a buffer user/ipd-rs.s lays out word-aligned, which Rust
//! cannot do itself: a message's words, both ways, since an address is
//! up to 2^32 - 1 and a word past that must reach the server whole to be
//! refused; and a time.

use crate::layout::*;

unsafe extern "C" {
    fn ip_sys(n: i32, a1: i32, a2: i32, a3: i32, a4: i32, a5: i32) -> i32;
    fn ip_more(k: i32) -> i32;
    fn ip_exit(code: i32) -> !;
    /// SYS_CLOCK's seconds and microseconds, as two words at `out`.
    fn ip_clock(out: *mut u8);
    /// SYS_RECEIVE: a0 to a5 as six words at `out`.
    fn ip_receive(out: *mut u8);
    /// SYS_REPLY to `to` with the four words at `w`: a0, as an i32.
    fn ip_reply(to: i32, w: *const u8) -> i32;
    /// SYS_ALARM for the time whose low and high words are at `at`, as a
    /// NOTE_ALARM notice: a0, as an i32.
    fn ip_alarm(at: *const u8) -> i32;
    /// The Internet checksum of `n` octets at `p`, starting from the sum
    /// `start` (user/ip_sum.s).
    fn ip_sum(p: *const u8, n: i32, start: i32) -> i32;
    /// Copy `n` trytes from `from` to `to`, first to last, so `to` may be
    /// below `from` where they overlap (user/ip_copy.s).
    fn ip_tcopy(from: *const u8, to: *mut u8, n: i32);
    /// Drop the first `n` of the `len` trytes at `buf`, moving the rest to
    /// its start (user/ip_copy.s).
    fn ip_tshift(buf: *mut u8, len: i32, n: i32);
    /// The `n` trytes at `p`, each with its sign, as base 256: a word at
    /// `out` (user/ipd-rs.s).
    fn ip_tgetn(p: *const u8, n: i32, out: *mut u8);
    /// `v` as `n` trytes at `p`, by rem and div by 256 (user/ipd-rs.s).
    fn ip_tputn(p: *mut u8, v: i32, n: i32);
    #[link_name = "detrytus.csrr"]
    fn csrr(csr: i32) -> i64;
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> i64;
    #[link_name = "detrytus.sw"]
    fn sw(p: *mut u8, w: i64);
    /// The word-aligned buffer (user/ipd-rs.s).
    static ip_words: u8;
}

/// System call `n`: its a0.
pub fn call(n: i64, a1: i64, a2: i64, a3: i64, a4: i64, a5: i64) -> i64 {
    unsafe { ip_sys(n as i32, a1 as i32, a2 as i32, a3 as i32, a4 as i32, a5 as i32) as i64 }
}

/// What the last call left in a1 (k = 0) to a5 (k = 4).
pub fn more(k: i32) -> i64 {
    unsafe { ip_more(k) as i64 }
}

pub fn exit(code: i64) -> ! {
    unsafe { ip_exit(code as i32) }
}

/// A message receive gave: who sent it (FROM_KERNEL for a notice), its
/// operation (or the notice's NOTE_), its words after that, and the
/// process it is for (the sender, unless that is a thread).
#[derive(Clone, Copy)]
pub struct Message {
    pub from: i64,
    pub op: i64,
    pub a: [i64; 3],
    pub whose: i64,
}

/// Wait for a call or a notice.
pub fn receive() -> Message {
    let w = words();
    unsafe { ip_receive(w) };
    Message {
        from: word(w, 0),
        op: word(w, 1),
        a: [word(w, 2), word(w, 3), word(w, 4)],
        whose: word(w, 5),
    }
}

/// Answer the call of `to` with four words: 0, E_NOPROC.
pub fn reply(to: i64, answer: [i64; 4]) -> i64 {
    let w = words();
    for (i, &x) in answer.iter().enumerate() {
        set_word(w, i, x);
    }
    unsafe { ip_reply(to as i32, w) as i64 }
}

/// Copy `n` trytes from `from` in process `pid`, whose call is held, to
/// `to`: 0, E_NOPROC, E_FAULT. An address past an i32, which `call`
/// cannot pass whole, is nowhere the process has: E_FAULT.
pub fn copyin(pid: i64, from: i64, to: *mut u8, n: usize) -> i64 {
    if from != from as i32 as i64 {
        return E_FAULT;
    }
    call(SYS_COPYIN, pid, from, addr(to), n as i64, 0)
}

/// Copy `n` trytes from `from` to `to` in process `pid`: as copyin.
pub fn copyout(pid: i64, from: *const u8, to: i64, n: usize) -> i64 {
    if to != to as i32 as i64 {
        return E_FAULT;
    }
    call(SYS_COPYOUT, pid, addr(from), to, n as i64, 0)
}

/// Reserve a descriptor of process `pid`'s for a handle to come: the
/// descriptor, E_MFILE, E_NOPROC.
pub fn reserve(pid: i64) -> i64 {
    call(SYS_RESERVE, pid, 0, 0, 0, 0)
}

/// Put handle `handle` in process `pid`'s descriptor `fd`, reserved
/// before: the descriptor, or why not.
pub fn fill(pid: i64, fd: i64, handle: usize) -> i64 {
    call(SYS_FILL, pid, fd, handle as i64, 0, 0)
}

/// Make block window `k`: 0, E_INVAL, E_NOMEM.
pub fn window(k: i64) -> i64 {
    call(SYS_WINDOW, k, 0, 0, 0, 0)
}

/// Make the heap reach `end` (BRK_QUERY only asks): the break, E_NOMEM.
pub fn brk(end: i64) -> i64 {
    call(SYS_BRK, end, 0, 0, 0, 0)
}

/// A NOTE_SIGNAL notice for process `pid`: 0, E_NOPROC.
pub fn notify(pid: i64) -> i64 {
    call(SYS_NOTIFY, pid, 0, 0, 0, 0)
}

/// A NOTE_ALARM notice when the clock reaches the time whose low and
/// high words are `low` and `high` (NO_ALARM, 0 cancels it): 0, E_INVAL.
pub fn alarm(low: i64, high: i64) -> i64 {
    let w = words();
    set_word(w, 0, low);
    set_word(w, 1, high);
    unsafe { ip_alarm(w) as i64 }
}

/// The wall clock, the `time` CSR (detrytus isa.md 8.2): its low word,
const CSR_TIME: i32 = -8747;
/// ... and its high word, `timeh`.
const CSR_TIMEH: i32 = -8744;

/// The clock in ticks, its low and high words (TIMEH_TICKS), read high,
/// low, high until the high word held, so that the two agree.
pub fn now() -> (i64, i64) {
    loop {
        let high = unsafe { csrr(CSR_TIMEH) };
        let low = unsafe { csrr(CSR_TIME) };
        if unsafe { csrr(CSR_TIMEH) } == high {
            return (low, high);
        }
    }
}

/// The clock's low word alone, as user/ipd.s reads it for a round trip
/// or a first sequence number.
pub fn time() -> i64 {
    unsafe { csrr(CSR_TIME) }
}

/// The time `ticks` from now (0 <= ticks, a word), its low and high
/// words: a low word that passes the largest word wraps, as the machine's
/// add does, and carries into the high (user/ipd.s's ip_later).
pub fn later(ticks: i64) -> (i64, i64) {
    let (low, high) = now();
    let at = low + ticks;
    if at > TIMEH_TICKS / 2 { (at - TIMEH_TICKS, high + 1) } else { (at, high) }
}

/// The Internet checksum of the `n` octets at `p`, starting from `start`.
pub fn sum(p: *const u8, n: usize, start: u32) -> i64 {
    unsafe { ip_sum(p, n as i32, start as i32) as i64 }
}

/// The number in the `n` trytes at `p` (1 to 4), big-endian, each read
/// with its sign, as user/ipd.s reads what a client gives: trytes that
/// are not octets give what they give there, which may be below 0 or
/// past 2^32. A Rust u8 load is only for trytes known to be octets.
pub fn tgetn(p: *const u8, n: usize) -> i64 {
    let w = words();
    unsafe { ip_tgetn(p, n as i32, w) };
    word(w, 0)
}

/// Write `v` as `n` big-endian trytes at `p`, as user/ipd.s's ip_putn
/// does: octets when `v` fits them, and that server's trytes when not.
pub fn tputn(p: *mut u8, v: i32, n: usize) {
    unsafe { ip_tputn(p, v, n as i32) }
}

/// Copy `n` trytes from `from` to `to` (`ip_tcopy`): every move of a
/// connection's octets goes through it or `shift`.
pub fn copy(from: *const u8, to: *mut u8, n: usize) {
    unsafe { ip_tcopy(from, to, n as i32) }
}

/// Drop the first `n` of the `len` trytes at `buf`, moving the rest to its
/// start (`ip_tshift`).
pub fn shift(buf: *mut u8, len: usize, n: usize) {
    unsafe { ip_tshift(buf, len as i32, n as i32) }
}

/// The time of day: seconds since 1970 and microseconds.
pub fn clock() -> (i64, i64) {
    let w = words();
    unsafe { ip_clock(w) };
    (word(w, 0), word(w, 1))
}

/// Word `i` from the word-aligned address `p`.
#[inline(always)]
pub fn word(p: *const u8, i: usize) -> i64 {
    unsafe { lw(p.wrapping_add(3 * i)) }
}

#[inline(always)]
pub fn set_word(p: *mut u8, i: usize, w: i64) {
    unsafe { sw(p.wrapping_add(3 * i), w) }
}

/// The words buffer: its first word's address (a word's centre).
fn words() -> *mut u8 {
    (&raw const ip_words).cast_mut()
}

/// An address as a call's argument.
pub fn addr(p: *const u8) -> i64 {
    p as usize as i64
}
