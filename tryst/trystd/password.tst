// Password hashes, as /etc/shadow keeps them: crates/trycrypto's, since
// there is no cryptography of our own, through lib/tryst-password.rs,
// which tools/fs.py links into a program that calls this.

use layout::SYS_RANDOM;
use sys::tst_sys;

// Each tryte these are given, and each at `salt`, is to hold a byte.
extern fn tst_password_verify(typed: [Tryte], stored: [Tryte]) -> Word;
// `salt` is the address of SALT trytes and `out` of HASH_MAX to write.
extern fn tst_password_hash(typed: [Tryte], salt: Word, out: Word) -> Word;

// lib/tryst-password.rs holds trycrypto to both numbers.
const SALT: Word = 16;
const HASH_MAX: Word = 92;

// Whether the password `typed` is the one `stored` was made from. What is
// no such hash (nothing, `*`, `!`) no password opens.
pub fn verify(typed: [Tryte], stored: [Tryte]) -> bool {
    let typed = utf8(typed);
    let stored = utf8(stored);
    // SAFETY: utf8 gives bytes, which the borrows keep in place.
    unsafe { tst_password_verify(typed[..], stored[..]) == 1 }
}

// A new hash of the password `typed`, with a salt of its own.
pub fn hash(typed: [Tryte]) -> Vec[Tryte] {
    let typed = utf8(typed);
    let mut salt: [Tryte; SALT] = [0; SALT];
    for i in 0..SALT / 4 {
        // SAFETY: the call names no memory.
        let mut bits = unsafe { tst_sys(SYS_RANDOM, 0, 0, 0, 0, 0) };
        for k in 0..4 {
            salt[4 * i + k] = (bits % 256) as Tryte;
            bits /= 256;
        }
    }
    let mut out: [Tryte; HASH_MAX] = [0; HASH_MAX];
    // SAFETY: utf8 gives bytes, and so does the loop above; the call reads
    // all of salt and writes within out, which are this call's alone.
    let n = unsafe {
        tst_password_hash(typed[..], builtin::addr(salt[0]) as Word, builtin::addr_mut(out[0]) as Word)
    };
    Vec::of(out[..n])
}

// How many values a tryte has.
const TRYTES: Word = 19683;

// The bytes of `s` in UTF-8, which is what a password is hashed as
// wherever it comes from: tools/fs.py encodes it so, and ssh sends it so.
// Each tryte is a character, as the console gives one: past 9,841 it is
// below 0, and past 19,682 the console has made it another.
fn utf8(s: [Tryte]) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    for t in s {
        let c = if t < 0 { t as Word + TRYTES } else { t as Word };
        if c < 128 {
            out.push(c as Tryte);
            continue;
        }
        if c < 2048 {
            out.push((192 + c / 64) as Tryte);
        } else {
            out.push((224 + c / 4096) as Tryte);
            out.push((128 + c / 64 % 64) as Tryte);
        }
        out.push((128 + c % 64) as Tryte);
    }
    out
}
