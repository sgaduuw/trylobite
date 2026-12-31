// chacha20-poly1305@openssh.com (OpenSSH's PROTOCOL.chacha20poly1305), one
// direction of it. Its 64 octets of key are two: the first 32 are for the
// payload and the authenticator's key, the others for the length. The
// nonce is the packet's sequence number, as a big-endian uint64.

use crypto;
use octets::field;
use octets::u32::U32;

// What the authenticator adds to a packet.
pub const TAG: Word = 16;
// A packet's length, which is encrypted apart from the rest.
pub const LENGTH: Word = 4;

pub struct Cipher { main: [Tryte; 32], header: [Tryte; 32] }

impl Cipher {
    pub fn new(key: [Tryte; 64]) -> Cipher {
        let mut c = Cipher { main: [0; 32], header: [0; 32] };
        for i in 0..32 {
            c.main[i] = key[i];
            c.header[i] = key[32 + i];
        }
        c
    }

    // Encrypt or decrypt the length of packet `seq`.
    pub fn length(self, seq: U32, inout four: [Tryte]) {
        crypto::chacha20(self.header, nonce(seq), 0, inout four);
    }

    // The one-time key of the authenticator: the stream's first block.
    fn once(self, seq: U32) -> [Tryte; 32] {
        let mut key: [Tryte; 32] = [0; 32];
        crypto::chacha20(self.main, nonce(seq), 0, inout key[..]);
        key
    }

    // Encrypt or decrypt what follows the length.
    fn body(self, seq: U32, inout data: [Tryte]) {
        crypto::chacha20(self.main, nonce(seq), 1, inout data);
    }

    // Encrypt packet `seq` where it is and add its authenticator.
    pub fn seal(self, seq: U32, inout packet: Vec[Tryte]) {
        self.length(seq, inout packet[..LENGTH]);
        self.body(seq, inout packet[LENGTH..]);
        let tag = crypto::poly1305(self.once(seq), packet[..]);
        packet.append(tag[..]);
    }

    // Decrypt packet `seq`, its length still encrypted and its authenticator
    // at its end, where it is, all but the length: false, and it is as it
    // was, if the authenticator is another's.
    pub fn open(self, seq: U32, inout packet: [Tryte]) -> bool {
        let end = packet.len() - TAG;
        let mut tag: [Tryte; TAG] = [0; TAG];
        for i in 0..TAG {
            tag[i] = packet[end + i];
        }
        if !crypto::poly1305_verify(self.once(seq), packet[..end], tag) {
            return false;
        }
        self.body(seq, inout packet[LENGTH..end]);
        true
    }
}

impl Drop for Cipher {
    fn drop(inout self) {
        crypto::wipe(inout self.main[..]);
        crypto::wipe(inout self.header[..]);
    }
}

fn nonce(seq: U32) -> [Tryte; 8] {
    let mut n: [Tryte; 8] = [0; 8];
    field::put_n(inout n[..], 4, seq, 4);
    n
}
