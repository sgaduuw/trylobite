//! The entropy pool: where every random byte a program asks for comes
//! from (docs/kernel.md, "Random numbers"). It follows Linux's design
//! (drivers/char/random.c) with vetted RustCrypto primitives and no
//! cryptography of our own:
//!
//! - **The generator** is ChaCha20 under a 32-byte key. Each draw runs
//!   it from the key, keeps the first 32 bytes of the stream as the next
//!   key and hands out the bytes after them ("fast key erasure"), so the
//!   bytes a draw gave cannot be worked out from the key left behind.
//! - **Events** are the times of external interrupts (a packet
//!   arriving, a key pressed, a disk transfer ending): the hart's cycle
//!   count and the monotonic clock's nanoseconds, with the interrupt's
//!   source. Each is xored into the next two words of a ring of
//!   EVENT_WORDS, which only collects them: an interrupt costs a dozen
//!   instructions, where hashing it would cost tens of thousands of
//!   steps with interrupts off (SHA-256's 32-bit arithmetic is long on a
//!   ternary machine). Xoring in a value an attacker knows or picks
//!   takes nothing away from what the ring already holds; SHA-256 at the
//!   reseed does the mixing.
//! - **Reseeding** replaces the key with the SHA-256 of the old key, the
//!   ring of events, anything `stir` hashed in, and fresh words from the
//!   machine's entropy source (the `entropy` CSR, detrytus platform.md, The
//!   entropy source). The first draw seeds the generator, taking up the
//!   boot's interrupts too; later ones reseed it first once 1, 2, 4 ...
//!   seconds have passed, up to every RESEED_MAX seconds of the
//!   monotonic clock. Not at boot: a reseed is five SHA-256 blocks, some
//!   100,000 steps, which would hold up every boot for a pool most runs
//!   never draw on.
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
//! Everything here runs under the devices' lock (DEV, tryst/kernel/devices.tst),
//! so one pool serves every hart.

use chacha20::ChaCha20;
use chacha20::cipher::{KeyIvInit, StreamCipher};
use sha2::{Digest, Sha256};

use crate::layout::*;
use crate::word::{Word, csr, entropy, load};

/// The `cycle` CSR: this hart's cycles since it started.
const CSR_CYCLE: i32 = -8748;

/// Words in the ring of events: two an event, the last eight events'
/// worth before they start to pile up on earlier ones.
const EVENT_WORDS: usize = 16;
/// Words from the entropy source at each reseed: 8 × 27 trits, some
/// 342 bits, more than the 256 of the key.
const SOURCE_WORDS: usize = 8;
/// The longest the generator goes between reseeds, in seconds (Linux's
/// interval too).
const RESEED_MAX: Word = 64;

struct Pool {
    /// The generator's key.
    key: [u8; 32],
    /// What `stir` hashed in since the last reseed.
    input: [u8; 32],
    /// The ring of events since the last reseed.
    events: [Word; EVENT_WORDS],
    /// Where the next event goes in it.
    next: usize,
    /// When to reseed next, in monotonic seconds: 0, at once, until the
    /// first draw has seeded the generator.
    reseed_at: Word,
    /// Seconds from one reseed to the next: doubles to RESEED_MAX.
    interval: Word,
    /// Bytes drawn ahead for `rk_random_u32`, as Linux batches get_random_u32:
    /// the last `left` of them not given out yet.
    batch: [u8; BATCH],
    left: usize,
}

/// Bytes `rk_random_u32` draws at a time: one ChaCha20 block, less the next key.
const BATCH: usize = 32;

/// The one pool, guarded by DEV.
static mut POOL: Pool = Pool {
    key: [0; 32],
    input: [0; 32],
    events: [0; EVENT_WORDS],
    next: 0,
    reseed_at: 0,
    interval: 1,
    batch: [0; BATCH],
    left: 0,
};

fn pool() -> &'static mut Pool {
    // DEV (devices.tst, which makes both calls in) makes this the only
    // reference while it lives.
    unsafe { &mut *(&raw mut POOL) }
}

/// The monotonic clock: (seconds, nanoseconds). Reading the seconds
/// latches the nanoseconds for this hart.
fn monotonic() -> (Word, Word) {
    let s = load(V_POWER + POWER_MONO);
    (s, load(V_POWER + POWER_MONO_NS))
}

/// Note an event from `source` (an interrupt's source number) at this
/// moment: two xors into the ring.
#[unsafe(no_mangle)]
pub extern "C" fn rk_random_event(source: i32) {
    let p = pool();
    let (_, ns) = monotonic();
    let at = p.next;
    p.events[at] ^= csr(CSR_CYCLE);
    // Nanoseconds are below 2^30, and a source fits above them.
    p.events[at + 1] ^= ns + (Word::from(source) << 30);
    p.next = (at + 2) % EVENT_WORDS;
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
#[allow(dead_code)]
pub fn fill(out: &mut [u8]) {
    draw(pool(), out);
}

/// Fill `out` from the generator, reseeding first when it is time.
fn draw(p: &mut Pool, out: &mut [u8]) {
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

/// 32 random bits, for the random() call (syscall.tst): four bytes of a batch
/// drawn ahead, so most calls cost no ChaCha20 block. The Tryst has them as a
/// word from 0 to 2^32 - 1, as the translated code holds every u32.
#[unsafe(no_mangle)]
pub extern "C" fn rk_random_u32() -> u32 {
    let p = pool();
    if p.left < 4 || monotonic().0 >= p.reseed_at {
        let mut batch = [0; BATCH];
        draw(p, &mut batch);
        p.batch = batch;
        p.left = BATCH;
    }
    let at = BATCH - p.left;
    p.left -= 4;
    let b = &mut p.batch[at..at + 4];
    let r = u32::from_le_bytes([b[0], b[1], b[2], b[3]]);
    // Given out once: none of it stays behind.
    b.fill(0);
    r
}

/// A new key from the old one, the events, what `stir` hashed in and
/// fresh words from the entropy source; the pool starts over.
fn reseed(p: &mut Pool) {
    let mut h = Sha256::new();
    h.update(b"trylobite reseed");
    h.update(p.key);
    h.update(p.input);
    absorb_words(&mut h, &p.events);
    for _ in 0..SOURCE_WORDS {
        h.update(entropy().to_le_bytes());
    }
    let (s, ns) = monotonic();
    absorb_words(&mut h, &[csr(CSR_CYCLE), s, ns]);
    p.key = h.finalize().into();
    p.input = [0; 32];
    p.events = [0; EVENT_WORDS];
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
