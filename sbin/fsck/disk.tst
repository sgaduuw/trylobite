// The store fsck gives the filesystem's code: the disk's blocks, read
// through the file server into block windows, the one used least recently
// replaced. It writes nothing.

use layout::E_INVAL;
use layout::E_NOBLOCK;
use layout::E_PERM;
use tryfs::store::Store;
use trystd::block::Window;

// The tree needs four blocks at once (tryfs's store.tst); the rest are a
// cache.
const SLOTS: Word = 6;
const NONE: Word = -1;

struct Slot {
    window: Window,
    block: Word,
    used: Word, // the clock when it was last asked for
    checked: bool,
}

pub struct Disk {
    slots: Vec[Slot],
    clock: Word,
    // The last read since `clear` that failed, but for E_NOBLOCK, which says
    // only that the disk is smaller. The mount takes a block it cannot read
    // for a missing superblock, so only this tells a disk that was not read
    // from one with no filesystem or a damaged one.
    pub refused: Option[Word],
}

impl Disk {
    pub fn new() -> Disk { Disk { slots: Vec::new(), clock: 0, refused: None } }

    // Forget every block, so that each is read again, and every refusal.
    pub fn clear(inout self) {
        self.refused = None;
        for i in 0..self.slots.len() {
            self.slots[i].block = NONE;
        }
    }

    // The slot to read a block into: a new one while there may be more.
    fn room(inout self) -> Result[Word, Word] {
        if self.slots.len() < SLOTS {
            self.slots.push(Slot { window: Window::new()?, block: NONE, used: 0, checked: false });
            return Ok(self.slots.len() - 1);
        }
        let mut best = 0;
        for i in 1..SLOTS {
            if self.slots[i].used < self.slots[best].used {
                best = i;
            }
        }
        Ok(best)
    }

    fn read(inout self, b: Word) -> Result[Word, Word] {
        let s = self.room()?;
        self.slots[s].block = NONE; // nothing, unless the read works
        self.slots[s].window.read(b)?;
        self.slots[s].block = b;
        self.slots[s].checked = false;
        Ok(s)
    }
}

impl Store for Disk {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        self.clock += 1;
        let mut found = NONE;
        for i in 0..self.slots.len() {
            if self.slots[i].block == b {
                found = i;
            }
        }
        if found == NONE {
            found = match self.read(b) {
                Ok(s) => s,
                Err(e) => {
                    // Not being root is the reason to say, whatever else fails.
                    if e != E_NOBLOCK && self.refused != Some(E_PERM) {
                        self.refused = Some(e);
                    }
                    return Err(e);
                }
            };
        }
        self.slots[found].used = self.clock;
        Ok(found)
    }

    fn word(self, s: Word, i: Word) -> Word { self.slots[s].window.words()[i] }

    fn forget(inout self, b: Word) {
        for i in 0..self.slots.len() {
            if self.slots[i].block == b {
                self.slots[i].block = NONE;
            }
        }
    }

    fn checked(self, s: Word) -> bool { self.slots[s].checked }
    fn set_checked(inout self, s: Word) { self.slots[s].checked = true; }

    // Mounting and checking only read: none of these is ever asked.
    fn zeros(inout self, _b: Word) -> Result[Word, Word] { Err(E_INVAL) }
    fn set_word(inout self, _s: Word, _i: Word, _w: Word) {}
    fn copy_to(inout self, _s: Word, _to: Word) -> Result[Word, Word] { Err(E_INVAL) }
    fn set_node(inout self, _s: Word) {}
    fn set_seq(inout self, _seq: Word) {}
    fn flush(inout self) -> Result[(), Word] { Ok(()) }
    fn discard(inout self) {}
}
