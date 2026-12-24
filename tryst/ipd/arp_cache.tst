// ARP's cache: the Ethernet addresses heard, ARPS of them, the oldest
// replaced when it is full, as the assembly server's ip_lookup and
// ip_learn kept them. arp.tst holds it in the server's record; it is a
// module of its own, under arp, because it needs nothing of the server,
// so tests.tst reaches it without one (arp.tst names `Server`, which
// only lib.tst, the section's root, has).

use frame::Mac;
use frame::field;
use octets::u32::U32;

// Entries in the cache.
pub const ARPS: Word = 8;

#[derive(Copy, Clone)]
struct Entry {
    addr: U32, // 0: none
    mac: Mac,
}

pub struct Table {
    e: [Entry; ARPS],
    next: Word, // the entry to replace next: the oldest
}

impl Table {
    // Empty: no address known.
    pub fn new() -> Table {
        Table { e: [Entry { addr: field(0), mac: Mac::none() }; ARPS], next: 0 }
    }

    // The Ethernet address of `hop`, if the cache has it. Address 0 is an
    // empty entry's, so it is never found.
    pub fn find(self, hop: U32) -> Option[Mac] {
        if hop == field(0) {
            return None;
        }
        for i in 0..ARPS {
            if self.e[i].addr == hop {
                return Some(self.e[i].mac);
            }
        }
        None
    }

    // Keep `addr` at `mac`, in its entry if it has one, else in place of
    // the oldest. Address 0, a host that does not know its own yet, is not
    // kept.
    pub fn learn(inout self, addr: U32, mac: Mac) {
        if addr == field(0) {
            return;
        }
        let mut k = self.next;
        let mut found = false;
        for i in 0..ARPS {
            if !found && self.e[i].addr == addr {
                k = i;
                found = true;
            }
        }
        if !found {
            self.next = (k + 1) % ARPS;
        }
        self.e[k] = Entry { addr: addr, mac: mac };
    }
}

fn mac(n: Word) -> Mac {
    Mac { hi: U32::wrap(n), lo: U32::wrap(n + 1) }
}

#[test]
fn learn_then_find() {
    let mut t = Table::new();
    assert(t.find(U32::wrap(5)).is_none());
    t.learn(U32::wrap(5), mac(50));
    t.learn(U32::wrap(6), mac(60));
    assert(t.find(U32::wrap(5)).unwrap() == mac(50));
    assert(t.find(U32::wrap(6)).unwrap() == mac(60));
    assert(t.find(U32::wrap(7)).is_none());
}

// Address 0 is neither kept nor found, though every empty entry holds it.
#[test]
fn address_0_is_never_kept_or_found() {
    let mut t = Table::new();
    t.learn(field(0), mac(1));
    assert(t.find(field(0)).is_none());
    assert_eq(t.next, 0); // and took no entry
    // Nor, when the cache is full, the oldest's place.
    for i in 0..ARPS {
        t.learn(U32::wrap(10 + i), mac(100 + i));
    }
    t.learn(field(0), mac(1));
    for i in 0..ARPS {
        assert(t.find(U32::wrap(10 + i)).unwrap() == mac(100 + i));
    }
    assert_eq(t.next, 0);
}

// A known address is learnt again in its own entry, which takes no new one.
#[test]
fn a_known_address_keeps_its_entry() {
    let mut t = Table::new();
    t.learn(U32::wrap(5), mac(50));
    t.learn(U32::wrap(6), mac(60));
    t.learn(U32::wrap(5), mac(70));
    assert(t.find(U32::wrap(5)).unwrap() == mac(70));
    assert(t.find(U32::wrap(6)).unwrap() == mac(60));
    assert_eq(t.next, 2);
    assert(t.e[0].addr == U32::wrap(5));
}

// Full, the cache replaces its oldest entry, and goes round.
#[test]
fn a_full_cache_replaces_the_oldest() {
    let mut t = Table::new();
    for i in 0..ARPS {
        t.learn(U32::wrap(10 + i), mac(100 + i));
    }
    assert_eq(t.next, 0);
    for i in 0..ARPS {
        assert(t.find(U32::wrap(10 + i)).unwrap() == mac(100 + i));
    }
    // A ninth address takes the first's entry, and only that.
    t.learn(U32::wrap(99), mac(990));
    assert(t.find(U32::wrap(10)).is_none());
    assert(t.find(U32::wrap(99)).unwrap() == mac(990));
    assert(t.find(U32::wrap(11)).unwrap() == mac(101));
    assert_eq(t.next, 1);
    // Learning a kept one again does not move the oldest on: the next new
    // address still takes the second's entry.
    t.learn(U32::wrap(12), mac(120));
    t.learn(U32::wrap(98), mac(980));
    assert(t.find(U32::wrap(11)).is_none());
    assert(t.find(U32::wrap(12)).unwrap() == mac(120));
}
