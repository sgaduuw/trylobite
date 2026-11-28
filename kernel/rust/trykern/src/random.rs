//! The entropy pool: where every random byte a program asks for comes
//! from (docs/kernel.md, "Random numbers"). It follows Linux's design
//! (drivers/char/random.c) with vetted RustCrypto primitives and no
//! cryptography of our own:
//!
//! - **The generator** is ChaCha20 under a 32-byte key. Each draw runs
//!   it from the key, keeps the first 32 bytes of the stream as the next
//!   key and hands out the bytes after them ("fast key erasure"), so the
//!   bytes a draw gave cannot be worked out from the key left behind.
//! - **The input pool** is a SHA-256 digest that events are hashed into:
//!   the time of every external interrupt (a packet arriving, a key
//!   pressed, a disk transfer ending), by the hart's cycle count and the
//!   monotonic clock's nanoseconds, with the interrupt's source. Events
//!   wait in a small buffer, a few words each, and are hashed in when it
//!   fills, so an interrupt costs a few stores, not a hash.
//! - **Reseeding** replaces the key with the SHA-256 of the old key, the
//!   input pool, the events waiting and fresh words from the machine's
//!   entropy source (the `entropy` CSR, detrytus platform.md, The
//!   entropy source). At boot, and then at the first draw after 1, 2, 4
//!   ... seconds, up to every RESEED_MAX seconds of the monotonic clock.
//!
//! The entropy CSR is the hardware source: the host's /dev/urandom in
//! the emulator, a noise source on real hardware (an FPGA's ring
//! oscillators, say) behind the same CSR, so nothing here changes for it.
//! A second source, such as a device of its own, hands its bytes to
//! `stir`. Either way the generator stays good while any one input is:
//! a seeded entropy source (`detrytus run --seed N`, for repeatable
//! runs) still has event timings mixed in, and in a run with both
//! `--seed` and `--clock` every draw repeats exactly.
//!
//! Everything here runs under the kernel lock, so one pool serves every
//! hart.

use chacha20::ChaCha20;
use chacha20::cipher::{KeyIvInit, StreamCipher};
use sha2::{Digest, Sha256};

use crate::layout::*;
use crate::word::{Word, addr, csr, load_at};

/// The `entropy` CSR: a fresh random word at each read.
const CSR_ENTROPY: i32 = -2187;
/// The `cycle` CSR: this hart's cycles since it started.
const CSR_CYCLE: i32 = -8748;

/// Words an event takes in the buffer: its source, the cycle count and
/// the monotonic clock's nanoseconds.
const EVENT_WORDS: usize = 3;
/// Events the buffer holds before they are hashed into the input pool.
const EVENTS: usize = 8;
/// Words from the entropy source at each reseed: 8 × 27 trits, some
/// 342 bits, more than the 256 of the key.
const SOURCE_WORDS: usize = 8;
/// The longest the generator goes between reseeds, in seconds (Linux's
/// interval too).
const RESEED_MAX: Word = 64;

struct Pool {
    /// The generator's key.
    key: [u8; 32],
    /// The input pool: the digest every batch of events is hashed into.
    input: [u8; 32],
    /// Events not hashed in yet, EVENT_WORDS each.
    events: [Word; EVENTS * EVENT_WORDS],
    /// Words of `events` in use.
    used: usize,
    /// When to reseed next, in monotonic seconds.
    reseed_at: Word,
    /// Seconds from one reseed to the next: doubles to RESEED_MAX.
    interval: Word,
}

/// The one pool, guarded by the kernel lock.
static mut POOL: Pool = Pool {
    key: [0; 32],
    input: [0; 32],
    events: [0; EVENTS * EVENT_WORDS],
    used: 0,
    reseed_at: 0,
    interval: 1,
};

fn pool() -> &'static mut Pool {
    // The kernel lock makes this the only reference while it lives.
    unsafe { &mut *(&raw mut POOL) }
}

/// The monotonic clock: (seconds, nanoseconds). Reading the seconds
/// latches the nanoseconds for this hart.
fn monotonic() -> (Word, Word) {
    let power = addr(V_POWER);
    let s = load_at(power, POWER_MONO);
    (s, load_at(power, POWER_MONO_NS))
}

/// Seed the generator from the entropy source. Hart 0 calls it at boot,
/// before any process can ask for a byte.
pub fn seed() {
    reseed(pool());
}

/// Note an event from `source` (an interrupt's source number) at this
/// moment. Cheap: three stores, and every EVENTS events one hash.
pub fn event(source: Word) {
    let p = pool();
    let (_, ns) = monotonic();
    let at = p.used;
    p.events[at] = source;
    p.events[at + 1] = csr(CSR_CYCLE);
    p.events[at + 2] = ns;
    p.used = at + EVENT_WORDS;
    if p.used == p.events.len() {
        fold(p);
    }
}

/// Hash `bytes` from some other source into the input pool, for the
/// next reseed to take up.
#[allow(dead_code)]
pub fn stir(bytes: &[u8]) {
    let p = pool();
    let mut h = Sha256::new();
    h.update(b"trylobite stir");
    h.update(p.input);
    h.update(bytes);
    p.input = h.finalize().into();
}

/// Fill `out` with random bytes.
pub fn fill(out: &mut [u8]) {
    let p = pool();
    if monotonic().0 >= p.reseed_at {
        reseed(p);
    }
    let mut stream = ChaCha20::new(&p.key.into(), &[0; 12].into());
    let mut next = [0; 32];
    stream.apply_keystream(&mut next);
    out.fill(0);
    stream.apply_keystream(out);
    p.key = next;
}

/// Hash the waiting events into the input pool.
fn fold(p: &mut Pool) {
    let mut h = Sha256::new();
    h.update(b"trylobite events");
    h.update(p.input);
    absorb_words(&mut h, &p.events[..p.used]);
    p.input = h.finalize().into();
    p.used = 0;
}

/// A new key from the old one, the input pool, the waiting events and
/// fresh words from the entropy source; the pool starts over.
fn reseed(p: &mut Pool) {
    let mut h = Sha256::new();
    h.update(b"trylobite reseed");
    h.update(p.key);
    h.update(p.input);
    absorb_words(&mut h, &p.events[..p.used]);
    for _ in 0..SOURCE_WORDS {
        h.update(csr(CSR_ENTROPY).to_le_bytes());
    }
    let (s, ns) = monotonic();
    absorb_words(&mut h, &[csr(CSR_CYCLE), s, ns]);
    p.key = h.finalize().into();
    p.input = [0; 32];
    p.used = 0;
    p.reseed_at = s + p.interval;
    if p.interval < RESEED_MAX {
        p.interval *= 2;
    }
}

fn absorb_words(h: &mut Sha256, words: &[Word]) {
    for w in words {
        h.update(w.to_le_bytes());
    }
}
