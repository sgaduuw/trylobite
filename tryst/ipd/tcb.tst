// A TCP connection's state, and what a segment, a timer or the window
// does to it with nothing sent: tcp.tst's half that needs no kernel, so
// that tests.tst can drive it. It is the module tcp::tcb in the server
// and tcb in the test image, so it names only frame.tst and the crates.
//
// The clock is the kernel's, so what reads it comes in: a connection's
// time to send again is a `T` (the server's Time, a Word in the tests),
// and a function that reads the clock or gives a time from now is passed
// to what needs one (`clock`, sys::time in the server; `later`,
// Time::later), each a closure resolved when it is compiled, read only
// where the Rust read it, so a time is no earlier or later than there.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize or a u8 is a Word. A sequence number is compared only as a
// distance after wrapping_sub, as the Rust compared them, so a window
// that spans 2^32 counts as one that does not. The Rust's shifts and
// masks of binary fields are builtin::bsh and band.

use frame;
use frame::Mac;
use frame::Piece;
use frame::Ring;
use frame::TBUF;
use frame::field;
use frame::wrap;
use layout::FRAME_MAX;
use octets::u32::U32;

// The most a segment carries: what a frame of FRAME_MAX holds past its
// Ethernet, IP and TCP headers. Our MSS, and the most we send whatever
// theirs says.
pub const MSS: Word = FRAME_MAX - 54;
// A TCP header without options.
pub const TCPHDR: Word = 20;
// Our window scale: the window we offer counts 4 octets, once both ends
// scale.
pub const WSCALE: Word = 2;
// The most a shift can be (RFC 7323): a larger one is taken as this.
const WSMAX: Word = 14;
// The most a window field holds.
const WMAX: Word = 65535;
// Ticks before a segment is sent again, until a round trip has been
// measured, and the least and most it can be.
pub const RTO: Word = 1000000;
const RTOMIN: Word = 100000;
pub const RTOMAX: Word = 2400000;
// Seconds of real time a connection may take to end once its last
// descriptor has closed. Its other end may keep its window closed, or
// open it an octet at a time, and answer every probe, for ever: nobody is
// left to wait for that, and it would hold its entry, one of its port's
// few. Not in ticks, which a busy machine counts many times faster: this
// is what a reader that has paused has to come back.
const CLOSING: Word = 300;
// The longest round trip `rtt` takes as it is: one longer counts as this.
// An eighth of the largest word, so that its sums (`7 * srtt + r`, and
// `srtt + 4 * rttvar`) stay in a word. Far past `RTOMAX`, so the RTO is
// the same; only the smoothed round trip that later ones start from is
// less.
const RTTMAX: Word = 476599842811; // (3^27 - 1) / 2 / 8, rounded down

#[derive(Copy, Clone, Eq)]
pub enum State {
    Free,
    ArpWait, // waiting for ARP before its SYN
    SynSent, // SYN sent, waiting for SYN+ACK
    SynRcvd, // SYN+ACK sent, waiting for the ACK
    Est,     // established
    Dead,    // reset or timed out: `err` says which
}

// A connection. Every field is pub: tcp.tst, its parent, and held.tst
// work on it, as tcp.rs and held.rs did in one crate, and a Tryst field
// is private to the module that declares it. Not Copy, so that nothing
// copies one out of the table by mistake.
pub struct Tcb[T] {
    pub state: State,
    pub lport: U32,      // our port,
    pub raddr: U32,      // the other end's address,
    pub rport: U32,      // its port,
    pub mac: Mac,        // and the next hop's Ethernet address
    pub hop: U32,        // the next hop, while ARP is asked
    pub una: U32,        // the oldest octet not acknowledged
    pub nxt: U32,        // the next octet to send
    pub rcv: U32,        // the next octet expected
    pub wnd: Word,       // the other end's window, in octets, below 2^30
    pub mss: Word,       // and its largest segment, at most `MSS`
    pub snd_shift: Word, // what the other end's window field is shifted by,
    pub rcv_shift: Word, // and ours (WSCALE once both SYNs say so; ours offers it)
    pub len: Word,       // octets in the transmit buffer, from `una`,
    pub tstart: Word,    // from here in its ring
    pub dead: Option[T], // when to send again
    pub tries: Word,     // times sent so far
    pub rlen: Word,      // octets received, not yet read,
    pub rstart: Word,    // from here in its ring
    pub fin_sent: bool,  // our FIN is sent,
    pub fin_acked: bool, // acknowledged,
    pub fin_rcvd: bool,  // and the other end's has come
    pub shut: bool,      // its last descriptor has closed: what comes is dropped
    pub shut_at: Option[Word], // the uptime, in seconds, `outstayed` first saw that
    pub parent: Option[Word], // the listener, until accepted
    pub cpid: Option[Word],   // the connecting process, until answered
    pub cfd: Word,       // the descriptor reserved for `cpid`
    pub err: Word,       // `Dead`: E_RESET, E_TIMEDOUT, E_REFUSED
    pub rlimit: Word,    // ticks a read waits for data (IO_TIMEOUT), 0 for ever,
    pub wlimit: Word,    // and a write for room
    pub wdone: bool,     // nothing more will be written: our FIN follows
    pub echo: bool,      // the echo service's connection
    pub out: bool,       // made by IP_CONNECT, not accepted from a SYN
    pub rto: Word,       // ticks before sending again (0: `RTO`)
    pub srtt: Word,      // the round trip, smoothed (0: not measured),
    pub rttvar: Word,    // and how much it varies
    pub rt_sent: Option[Word], // when the segment being timed went,
    pub rt_seq: U32,     // and the sequence number past its end
    pub probe: bool,     // an octet probes a closed window
    pub persist: bool,   // the time has come to probe one
    pub buf: Option[Ring], // its rings, once it has opened (tcp::alloc)
}

// A segment's ends and what it acknowledges and offers.
#[derive(Copy, Clone)]
pub struct Head {
    pub lport: U32,
    pub raddr: U32,
    pub rport: U32,
    pub mac: Mac,
    pub rcv: U32,
    pub wnd: U32,         // the field
    pub ws: Option[Word], // a SYN's window-scale option
}

impl[T] Tcb[T] {
    // A free entry, its buffers not yet taken (tcp::alloc): the Rust's
    // Tcb::FREE, a function since a Tryst const holds no struct.
    pub fn free() -> Tcb[T] {
        Tcb {
            state: State::Free,
            lport: field(0),
            raddr: field(0),
            rport: field(0),
            mac: Mac::none(),
            hop: field(0),
            una: field(0),
            nxt: field(0),
            rcv: field(0),
            wnd: 0,
            mss: 0,
            snd_shift: 0,
            rcv_shift: 0,
            len: 0,
            tstart: 0,
            dead: None,
            tries: 0,
            rlen: 0,
            rstart: 0,
            fin_sent: false,
            fin_acked: false,
            fin_rcvd: false,
            shut: false,
            shut_at: None,
            parent: None,
            cpid: None,
            cfd: 0,
            err: 0,
            rlimit: 0,
            wlimit: 0,
            wdone: false,
            echo: false,
            out: false,
            rto: 0,
            srtt: 0,
            rttvar: 0,
            rt_sent: None,
            rt_seq: field(0),
            probe: false,
            persist: false,
            buf: None,
        }
    }

    // Where `n` octets of the transmit buffer are, `at` past `una`'s
    // (none before it has rings, which it has once it is not `Free`).
    pub fn tx(self, at: Word, n: Word) -> [Piece; 2] {
        match self.buf {
            Some(r) => r.pieces(false, self.tstart, at, n),
            None => [Piece::none(), Piece::none()],
        }
    }

    // Where `n` octets of the receive buffer are, `at` past the first
    // not yet read.
    pub fn rx(self, at: Word, n: Word) -> [Piece; 2] {
        match self.buf {
            Some(r) => r.pieces(true, self.rstart, at, n),
            None => [Piece::none(), Piece::none()],
        }
    }

    // The first `n` octets of the transmit buffer need not be kept.
    fn tx_drop(inout self, n: Word) {
        self.tstart = wrap(self.tstart + n);
        self.len -= n;
    }

    // The first `n` octets of the receive buffer have been read.
    pub fn rx_drop(inout self, n: Word) {
        self.rstart = wrap(self.rstart + n);
        self.rlen -= n;
    }

    // What its segments say of it: the two ends, what it expects, and its
    // window, the room it has: in octets on a SYN, shifted by `rcv_shift`
    // after, never more than the field holds; and with `syn`, the window
    // scale it offers, if it does.
    pub fn head(self, syn: bool) -> Head {
        let room = TBUF - self.rlen;
        let wnd = if syn { room } else { builtin::bsh(room, -self.rcv_shift) };
        let offer = syn && self.rcv_shift != 0;
        Head {
            lport: self.lport,
            raddr: self.raddr,
            rport: self.rport,
            mac: self.mac,
            rcv: self.rcv,
            wnd: field(builtin::min(wnd, WMAX)),
            ws: if offer { Some(self.rcv_shift) } else { None },
        }
    }

    // The other end's window is `f`: in octets on a SYN, shifted by
    // `snd_shift` after: a field below 2^16 by at most `WSMAX`, below 2^30.
    pub fn peer_window(inout self, f: U32, syn: bool) {
        let wnd = f.word();
        self.wnd = if syn { wnd } else { builtin::bsh(wnd, self.snd_shift) };
    }

    // Scale windows, or not, as a SYN's window-scale option `ws` says
    // (None: it had none): both ways if it had one, ours by `WSCALE`.
    pub fn scale(inout self, ws: Option[Word]) {
        match ws {
            Some(shift) => {
                self.snd_shift = builtin::min(shift, WSMAX);
                self.rcv_shift = WSCALE;
            }
            None => {
                self.snd_shift = 0;
                self.rcv_shift = 0;
            }
        }
    }
}

// Connection `t` sends again its RTO from now.
pub fn ttime[T, L](inout t: Tcb[T], later: L) where L: Fn(Word) -> T {
    t.dead = Some(later(if t.rto == 0 { RTO } else { t.rto }));
}

// Connection `t` has failed with `e`: its calls get that.
pub fn die[T](inout t: Tcb[T], e: Word) {
    t.err = e;
    t.state = State::Dead;
    t.dead = None;
}

// Whether connection `t` has closed and not ended in CLOSING seconds, the
// machine being `up` seconds up.
pub fn outstayed[T, C](inout t: Tcb[T], up: C) -> bool where C: Fn() -> Word {
    if !t.shut {
        return false;
    }
    let now = up();
    let since = t.shut_at.unwrap_or(now);
    t.shut_at = Some(since);
    now - since >= CLOSING
}

// What a segment acknowledging `ack` with window field `wnd` acknowledges
// of connection `t`'s, and its window.
pub fn acked[T, C, L](inout t: Tcb[T], ack: U32, wnd: U32, clock: C, later: L)
where
    C: Fn() -> Word,
    L: Fn(Word) -> T,
{
    let mut n = ack.wrapping_sub(t.una).word(); // how much,
    let flight = t.nxt.wrapping_sub(t.una).word(); // of what is in flight
    if n > flight {
        return; // more than was sent: ignore that
    }
    t.peer_window(wnd, false);
    if t.wnd == 0 {
        t.tries = 0; // a closed window: probing it is no sign the other end has gone
    } else if t.probe {
        // An open one: a probe it did not take goes again, with what
        // follows it.
        if n == 0 && n != flight {
            t.nxt = t.una;
            t.rt_sent = None;
            if !t.fin_acked {
                t.fin_sent = false;
            }
        }
        t.probe = false;
    }
    if n == 0 {
        return;
    }
    // A copy, so that the field can be cleared while its value is used.
    let timed = t.rt_sent;
    if let Some(sent) = timed {
        if t.rt_seq.wrapping_sub(t.una).word() <= n {
            // The segment timed is acknowledged: a round trip measured, from
            // the low words as the machine's sub gives it, wrapping as it
            // does past the largest word.
            t.rt_sent = None;
            rtt(inout t, clock().wrapping_sub(sent));
        }
    }
    t.una = ack;
    // The data in flight: a FIN sent and not acknowledged is counted in
    // `flight`, so it is 1 or more when this takes 1.
    let data = flight - (if t.fin_sent && !t.fin_acked { 1 } else { 0 });
    if n > data {
        t.fin_acked = true; // and our FIN
        n = data;
    }
    t.tx_drop(n); // those octets need not be kept
    t.tries = 0;
    t.dead = None;
    if t.una != t.nxt {
        ttime(inout t, later); // some is still out
    }
}

// Connection `t`, established: the next segment to send of what waits in
// its transmit buffer past what is in flight, as much as the other end's
// window takes, and its FIN after the last octet once nothing more will
// be written: its octets, how far past the oldest not acknowledged they
// start, and whether the FIN goes with them; None when nothing goes now.
// A window that is closed with nothing out is waited for: the other end
// says when it opens, and if that is lost, a probe of one octet after
// the RTO (`persist`) asks again. tcp::push sends what this gives until
// it gives nothing.
pub fn next_segment[T, C, L](inout t: Tcb[T], clock: C, later: L) -> Option[(Word, Word, bool)]
where
    C: Fn() -> Word,
    L: Fn(Word) -> T,
{
    if t.fin_sent {
        return None; // everything has gone, the FIN too
    }
    let out = t.nxt.wrapping_sub(t.una).word(); // the octets in flight
    let unsent = t.len - out; // those not yet sent: no FIN is out
    let mut n = builtin::min(unsent, t.mss); // no more than a segment,
    let mut wnd = t.wnd;
    if wnd == 0 && out == 0 && unsent != 0 {
        // A closed window, nothing out (a FIN alone needs no room): wait
        // for it to open, and probe it if it has not after a while.
        if !t.persist {
            if t.dead.is_none() {
                ttime(inout t, later);
            }
            return None;
        }
        t.probe = true; // the probe
        wnd = 1;
    }
    n = builtin::min(n, builtin::max(wnd - out, 0)); // and the room left in its window
    let fin = t.wdone && n == unsent;
    if fin {
        t.fin_sent = true;
    }
    let total = n + (if fin { 1 } else { 0 });
    if total == 0 {
        return None; // nothing to send
    }
    if out == 0 {
        ttime(inout t, later); // the first out: time it out
    }
    t.nxt = t.una.wrapping_add(field(out + total));
    if t.rt_sent.is_none() {
        t.rt_seq = t.nxt; // time this one's round trip
        t.rt_sent = Some(clock());
    }
    Some((n, out, fin))
}

// Connection `t`'s oldest octet out was not acknowledged in time: what is
// sent next starts from it again (tcp::goback sends it).
pub fn rewind[T](inout t: Tcb[T]) {
    t.nxt = t.una;
    if !t.fin_acked {
        t.fin_sent = false;
    }
    t.rt_sent = None; // nothing sent again is timed
    t.probe = false;
}

// Connection `t` sends again: twice as long to wait next time, at most
// RTOMAX, from now.
pub fn back_off[T, L](inout t: Tcb[T], later: L) where L: Fn(Word) -> T {
    let rto = if t.rto == 0 { RTO } else { t.rto }; // at most RTOMAX
    t.rto = builtin::min(rto + rto, RTOMAX);
    ttime(inout t, later);
}

// The segment of connection `t` timed took `r` ticks there and back:
// update its smoothed round trip and variance, and its RTO from them
// (RFC 6298). Each division is the machine's `div` on a word, rounded
// toward 0, as the assembly server's was.
pub fn rtt[T](inout t: Tcb[T], r: Word) {
    // Taken as 0 to RTTMAX: srtt and rttvar then stay in 0 to RTTMAX, and
    // every sum below in a word. Only a clock read wrong, or a round trip
    // of days, is cut.
    let r = within(r, 0, RTTMAX);
    if t.srtt == 0 {
        t.srtt = r; // the first: variance half of it
        t.rttvar = r / 2;
    } else {
        // Variance: 3/4 of it and 1/4 of how far this was off; the round
        // trip: 7/8 of it and 1/8 of this one.
        t.rttvar = (builtin::abs(t.srtt - r) + 3 * t.rttvar) / 4;
        t.srtt = (7 * t.srtt + r) / 8;
    }
    // Time out after it and four times its variance.
    t.rto = within(t.srtt + 4 * t.rttvar, RTOMIN, RTOMAX);
}

// `x`, or `lo` below it, or `hi` above it (lo <= hi): two instructions.
fn within(x: Word, lo: Word, hi: Word) -> Word {
    builtin::max(lo, builtin::min(x, hi))
}

// Connection `t` is the echo service's: move what it received to what
// it sends, and close it once the other end has.
pub fn echo[T](inout t: Tcb[T]) {
    let n = builtin::min(t.rlen, TBUF - t.len); // what came, or the room to send it
    if n > 0 {
        frame::copy(t.rx(0, n), t.tx(t.len, n));
        t.len += n;
        t.rx_drop(n);
    }
    if t.fin_rcvd && t.rlen == 0 {
        t.wdone = true; // all of it is on its way back
        t.shut = true;
    }
}

// The tests' clock: a time is a Word, `later(x)` is x itself and the
// clock reads 1000, so what a test sees is the ticks asked for.
fn later(ticks: Word) -> Word {
    ticks
}

fn clock() -> Word {
    1000
}

// An open connection of the tests: `una` at 2^32 - 3, so that 3 octets
// on is 0 again, with `len` octets in its buffer, `flight` of them out,
// and an open window.
fn open(len: Word, flight: Word) -> Tcb[Word] {
    let mut t: Tcb[Word] = Tcb::free();
    t.state = State::Est;
    t.una = U32::wrap(-3);
    t.nxt = t.una.wrapping_add(field(flight));
    t.len = len;
    t.wnd = 10000;
    t.mss = 536;
    t
}

// What tcp.rs asserted when it was built: here a test, as Tryst has no
// assert a build checks. ipv4.tst's IHDR is HDR and an IP header of 20,
// which this module cannot name: ipv4 is ip::ipv4 in the server.
#[test]
fn the_builds_asserts_hold() {
    assert(TBUF % 3 == 0); // each buffer starts a word
    assert(builtin::bsh(TBUF, -WSCALE) <= WMAX); // the window field holds a scaled buffer
    assert(frame::HDR + 20 + TCPHDR + MSS <= FRAME_MAX); // a segment fits a frame
    assert(layout::NTCP <= layout::NHANDLE); // a connection's handle is its number
}

// The buffers' starts wrap at TBUF as octets are taken from their front.
#[test]
fn dropping_from_a_buffer_wraps_its_start() {
    let mut t: Tcb[Word] = Tcb::free();
    t.tstart = TBUF - 3;
    t.len = 10;
    t.tx_drop(5);
    assert_eq(t.tstart, 2);
    assert_eq(t.len, 5);
    t.rstart = TBUF - 1;
    t.rlen = 7;
    t.rx_drop(1);
    assert_eq(t.rstart, 0);
    assert_eq(t.rlen, 6);
    t.rx_drop(6);
    assert_eq(t.rstart, 6);
    assert_eq(t.rlen, 0);
    // No rings yet: no octets anywhere.
    let q = t.tx(0, 10);
    assert(q[0].len() == 0 && q[1].len() == 0);
}

// An acknowledgment that passes 2^32 counts the octets it covers.
#[test]
fn an_ack_across_the_wrap_takes_what_it_covers() {
    let mut t = open(8, 5); // una 2^32 - 3, nxt 2
    acked(inout t, field(1), field(100), clock, later); // 4 of the 5
    assert_eq(t.una.word(), 1);
    assert_eq(t.len, 4);
    assert_eq(t.tstart, 4);
    assert(t.dead == Some(RTO)); // one is still out: timed out again
    assert_eq(t.wnd, 100);
    // The last: nothing out, so no time to send again.
    acked(inout t, field(2), field(100), clock, later);
    assert_eq(t.len, 3);
    assert(t.dead.is_none());
}

// One past what was sent acknowledges nothing, and changes nothing.
#[test]
fn an_ack_past_what_was_sent_is_ignored() {
    let mut t = open(8, 5);
    t.tries = 3;
    acked(inout t, field(3), field(100), clock, later); // 6 past una, 5 out
    assert_eq(t.una.word(), U32::wrap(-3).word());
    assert_eq(t.len, 8);
    assert_eq(t.tries, 3);
    assert_eq(t.wnd, 10000); // nor its window
}

// A FIN in flight is one past the data: its acknowledgment is the FIN's,
// and takes no octet that is not there.
#[test]
fn the_ack_of_a_fin_takes_only_the_data() {
    let mut t = open(4, 5); // 4 octets and the FIN
    t.fin_sent = true;
    acked(inout t, field(2), field(100), clock, later);
    assert(t.fin_acked);
    assert_eq(t.len, 0);
    assert_eq(t.tstart, 4);
    // The data alone, without the FIN: not acknowledged.
    let mut u = open(4, 5);
    u.fin_sent = true;
    acked(inout u, field(1), field(100), clock, later);
    assert(!u.fin_acked);
    assert_eq(u.len, 0);
}

// The segment timed, once acknowledged, is a round trip measured; one
// acknowledged only in part is not.
#[test]
fn an_ack_of_the_timed_segment_measures_its_round_trip() {
    let mut t = open(8, 5);
    t.rt_sent = Some(700); // 300 before the clock's 1000
    t.rt_seq = t.nxt;
    acked(inout t, field(0), field(100), clock, later); // 3 of the 5
    assert(t.rt_sent == Some(700));
    assert_eq(t.srtt, 0);
    acked(inout t, field(2), field(100), clock, later);
    assert(t.rt_sent.is_none());
    assert_eq(t.srtt, 300);
    assert_eq(t.rttvar, 150);
}

// A closed window resets the tries, as probing it is no sign the other
// end has gone; when it opens, a probe it did not take goes again.
#[test]
fn a_window_that_opens_sends_its_untaken_probe_again() {
    let mut t = open(8, 1);
    t.tries = 4;
    let una = t.una;
    acked(inout t, una, field(0), clock, later);
    assert_eq(t.tries, 0);
    assert_eq(t.wnd, 0);
    t.probe = true;
    t.rt_sent = Some(5);
    t.fin_sent = true;
    acked(inout t, una, field(50), clock, later); // opens, the probe not taken
    assert(!t.probe);
    assert(t.nxt == t.una);
    assert(t.rt_sent.is_none());
    assert(!t.fin_sent);
}

// Window scaling: both ways only when both SYNs say so, the other end's
// shift at most 14, a SYN's window never scaled, and a window field never
// more than it holds.
#[test]
fn windows_scale_as_the_syns_say() {
    let mut t: Tcb[Word] = Tcb::free();
    t.scale(Some(20));
    assert_eq(t.snd_shift, WSMAX);
    assert_eq(t.rcv_shift, WSCALE);
    t.peer_window(field(1000), true);
    assert_eq(t.wnd, 1000);
    t.peer_window(field(1000), false);
    assert_eq(t.wnd, 16384000);
    t.scale(Some(3));
    t.peer_window(field(65535), false);
    assert_eq(t.wnd, 524280);
    // Ours: the room, TBUF less what waits to be read.
    let h = t.head(true);
    assert_eq(h.wnd.word(), WMAX); // TBUF is past what the field holds
    assert(h.ws == Some(WSCALE));
    t.rlen = 1;
    let h = t.head(false);
    assert_eq(h.wnd.word(), (TBUF - 1) / 4); // rounded down
    assert(h.ws.is_none()); // offered on a SYN alone
    t.scale(None);
    assert_eq(t.snd_shift, 0);
    assert_eq(t.rcv_shift, 0);
    assert(t.head(true).ws.is_none());
    assert_eq(t.head(false).wnd.word(), WMAX);
}

// RFC 6298's estimator, its divisions truncating, its RTO kept in
// RTOMIN to RTOMAX, and a round trip taken as at most RTTMAX, so that
// its sums stay in a word (a test image traps one that does not).
#[test]
fn the_rto_follows_the_round_trips() {
    let mut t: Tcb[Word] = Tcb::free();
    rtt(inout t, 300000);
    assert_eq(t.srtt, 300000);
    assert_eq(t.rttvar, 150000);
    assert_eq(t.rto, 900000);
    rtt(inout t, 100000);
    assert_eq(t.rttvar, 162500); // (200000 + 3 * 150000) / 4
    assert_eq(t.srtt, 275000); // (7 * 300000 + 100000) / 8
    assert_eq(t.rto, 925000);
    rtt(inout t, 7);
    assert_eq(t.rttvar, (275000 - 7 + 3 * 162500) / 4);
    assert_eq(t.srtt, (7 * 275000 + 7) / 8);
    let mut u: Tcb[Word] = Tcb::free();
    rtt(inout u, 10); // short: the least RTO
    assert_eq(u.rto, RTOMIN);
    let mut v: Tcb[Word] = Tcb::free();
    rtt(inout v, -5); // a clock read wrong: 0, so not measured
    assert_eq(v.srtt, 0);
    assert_eq(v.rto, RTOMIN);
    let mut w: Tcb[Word] = Tcb::free();
    rtt(inout w, 3812798742493); // the largest word: RTTMAX
    assert_eq(w.srtt, RTTMAX);
    rtt(inout w, 3812798742493);
    assert_eq(w.srtt, RTTMAX);
    assert_eq(w.rttvar, RTTMAX / 2 * 3 / 4);
    assert_eq(w.rto, RTOMAX);
}

// Each time a segment goes again it waits twice as long, to RTOMAX.
#[test]
fn backing_off_doubles_the_rto_to_its_most() {
    let mut t: Tcb[Word] = Tcb::free();
    back_off(inout t, later);
    assert_eq(t.rto, 2 * RTO);
    assert(t.dead == Some(2 * RTO));
    back_off(inout t, later);
    assert_eq(t.rto, RTOMAX);
    back_off(inout t, later);
    assert_eq(t.rto, RTOMAX);
    assert(t.dead == Some(RTOMAX));
}

// A segment at a time, no more than the MSS or the window's room, the
// FIN with the last octet once nothing more is written, the first out
// timed and given a time to send again.
#[test]
fn segments_go_as_the_window_takes_them() {
    let mut t = open(1000, 0);
    t.wnd = 700;
    let s = next_segment(inout t, clock, later);
    assert(s == Some((536, 0, false)));
    assert(t.rt_sent == Some(1000));
    assert(t.rt_seq == t.nxt);
    assert(t.dead == Some(RTO));
    let s = next_segment(inout t, clock, later);
    assert(s == Some((164, 536, false))); // what the window has left
    assert(next_segment(inout t, clock, later).is_none()); // full
    // The rest, and the FIN after it, once the window opens.
    t.wnd = 10000;
    t.wdone = true;
    let s = next_segment(inout t, clock, later);
    assert(s == Some((300, 700, true)));
    assert(t.fin_sent);
    assert_eq(t.nxt.wrapping_sub(t.una).word(), 1001);
    assert(next_segment(inout t, clock, later).is_none()); // the FIN has gone
}

// A window closed with nothing out is waited for, and probed with one
// octet once `persist` says it has stayed closed.
#[test]
fn a_closed_window_is_probed_only_when_its_time_comes() {
    let mut t = open(10, 0);
    t.wnd = 0;
    assert(next_segment(inout t, clock, later).is_none());
    assert(t.dead == Some(RTO)); // waits a while
    assert(!t.probe);
    t.persist = true;
    let s = next_segment(inout t, clock, later);
    assert(s == Some((1, 0, false)));
    assert(t.probe);
    // A FIN alone needs no room.
    let mut u = open(0, 0);
    u.wnd = 0;
    u.wdone = true;
    assert(next_segment(inout u, clock, later) == Some((0, 0, true)));
}

// Sent again from the oldest octet out: the FIN too unless acknowledged,
// and nothing timed.
#[test]
fn rewinding_sends_from_the_oldest_octet_again() {
    let mut t = open(10, 11);
    t.fin_sent = true;
    t.rt_sent = Some(3);
    t.probe = true;
    rewind(inout t);
    assert(t.nxt == t.una);
    assert(!t.fin_sent);
    assert(t.rt_sent.is_none());
    assert(!t.probe);
    t.fin_sent = true;
    t.fin_acked = true;
    rewind(inout t);
    assert(t.fin_sent);
}

// A connection that fails says why, and waits for no time.
#[test]
fn a_dead_connection_keeps_its_error() {
    let mut t = open(0, 0);
    t.dead = Some(5);
    die(inout t, -26);
    assert(t.state == State::Dead);
    assert_eq(t.err, -26);
    assert(t.dead.is_none());
}

// A closed connection has CLOSING seconds to end, from when it closed,
// whatever its other end acknowledges meanwhile; an open one any time.
#[test]
fn a_closed_connection_has_its_time_to_end() {
    let mut t = open(8, 5);
    assert(!outstayed(inout t, fn() 0));
    assert(!outstayed(inout t, fn() 10000));
    t.shut = true;
    assert(!outstayed(inout t, fn() 10007));
    acked(inout t, field(1), field(0), clock, later);
    assert(!outstayed(inout t, fn() 10006 + CLOSING));
    assert(outstayed(inout t, fn() 10007 + CLOSING));
}

// The echo service closes once the other end has and all it sent is on
// its way back.
#[test]
fn the_echo_service_closes_after_the_other_end() {
    let mut t = open(0, 0);
    echo(inout t);
    assert(!t.wdone && !t.shut);
    t.fin_rcvd = true;
    echo(inout t);
    assert(t.wdone && t.shut);
}
