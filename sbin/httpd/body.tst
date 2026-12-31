// A file read whole, shared by the cache and the workers that send it: one
// that the cache drops stays until the last of them is done.

use trystd::fs::Stat;

struct Held {
    count: AtomicWord, // of the Bodies that point here
    stat: Stat,
    bytes: Vec[Tryte],
    // The box this is in, which the last Body takes out and drops.
    own: Option[Box[Held]],
}

pub struct Body { at: *mut Held }

impl Body {
    // `bytes`, read from a file that was `stat` just before.
    pub fn new(stat: Stat, sink bytes: Vec[Tryte]) -> Body {
        let mut held = Box::new(Held { count: AtomicWord::new(1), stat: stat, bytes: bytes, own: None });
        // SAFETY: a box's contents stay where they are when the box moves,
        // here into them: nothing drops them until `own` is taken out.
        unsafe {
            let at = builtin::addr_mut(*held);
            (*at).own = Some(held);
            Body { at: at }
        }
    }

    // Another for the same file.
    pub fn share(self) -> Body {
        // SAFETY: this Body counts, so what it points at is there.
        unsafe { (*self.at).count.fetch_add(1, Order::Relaxed); }
        Body { at: self.at }
    }

    // What the file was when it was read.
    pub fn stat(self) -> Stat {
        // SAFETY: as in share, and it never changes.
        unsafe { (*self.at).stat }
    }

    pub fn len(self) -> Word {
        // SAFETY: as in stat.
        unsafe { (*self.at).bytes.len() }
    }

    pub fn bytes(self) -> [Tryte] from self {
        if self.len() == 0 {
            return self.none();
        }
        // SAFETY: as in stat; the borrow keeps this Body, and so them.
        unsafe { builtin::slice(builtin::addr((*self.at).bytes[0]), self.len()) }
    }

    fn none(self) -> [Tryte] from self {
        // SAFETY: a view of nothing reads nothing.
        unsafe { builtin::slice(self.at as *const Tryte, 0) }
    }
}

impl Drop for Body {
    fn drop(inout self) {
        // SAFETY: as in share. The one that takes the count to 0 is the last,
        // and AcqRel puts what the others did before it.
        unsafe {
            if (*self.at).count.fetch_add(-1, Order::AcqRel) == 1 {
                drop((*self.at).own.take());
            }
        }
    }
}
