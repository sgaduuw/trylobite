// Password hashes, as /etc/shadow keeps them: crates/trycrypto's, since
// there is no cryptography of our own, through lib/tryst-crypto.rs,
// which tools/fs.py links into a program that calls this.

use random;
use text::utf8;

// Each tryte these are given, and each at `salt`, is to hold a byte.
extern fn tst_password_verify(typed: [Tryte], stored: [Tryte]) -> Word;
// `salt` is the address of SALT trytes and `out` of HASH_MAX to write.
extern fn tst_password_hash(typed: [Tryte], salt: Word, out: Word) -> Word;

// lib/tryst-crypto.rs holds trycrypto to both numbers.
const SALT: Word = 16;
const HASH_MAX: Word = 92;

// Whether the password `typed` is the one `stored` was made from. What is
// no such hash (nothing, `*`, `!`) no password opens.
pub fn verify(typed: [Tryte], stored: [Tryte]) -> bool {
    verify_octets(utf8(typed)[..], stored)
}

// The same for one that is octets already, which it has to be, as ssh sends it.
pub fn verify_octets(typed: [Tryte], stored: [Tryte]) -> bool {
    let stored = utf8(stored);
    // SAFETY: both are octets, which the borrows keep in place.
    unsafe { tst_password_verify(typed, stored[..]) == 1 }
}

// A new hash of the password `typed`, with a salt of its own.
pub fn hash(typed: [Tryte]) -> Vec[Tryte] {
    let typed = utf8(typed);
    let mut salt: [Tryte; SALT] = [0; SALT];
    random::fill(inout salt[..]);
    let mut out: [Tryte; HASH_MAX] = [0; HASH_MAX];
    // SAFETY: utf8 gives bytes, and so does random::fill; the call reads
    // all of salt and writes within out, which are this call's alone.
    let n = unsafe {
        tst_password_hash(typed[..], builtin::addr(salt[0]) as Word, builtin::addr_mut(out[0]) as Word)
    };
    Vec::of(out[..n])
}
