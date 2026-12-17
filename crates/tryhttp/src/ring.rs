//! A queue of at most a fixed number of items, on a `Vec`: httpd's
//! connection and log queues, where the subset keeps no VecDeque. It
//! takes no lock; httpd keeps each behind a mutex.

use alloc::vec::Vec;

/// `bound` slots used in turn, the oldest item at `head`.
pub struct Ring<T> {
    slots: Vec<Option<T>>,
    head: usize,
    len: usize,
}

impl<T> Ring<T> {
    pub fn new(bound: usize) -> Ring<T> {
        Ring { slots: (0..bound).map(|_| None).collect(), head: 0, len: 0 }
    }

    pub fn len(&self) -> usize {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// How many it holds at most.
    pub fn capacity(&self) -> usize {
        self.slots.len()
    }

    /// Put `item` after the last; given back when every slot is taken.
    pub fn push_back(&mut self, item: T) -> Result<(), T> {
        if self.len == self.slots.len() {
            return Err(item);
        }
        let at = (self.head + self.len) % self.slots.len();
        self.slots[at] = Some(item);
        self.len += 1;
        Ok(())
    }

    /// Take the oldest item, if there is one.
    pub fn pop_front(&mut self) -> Option<T> {
        let item = self.slots.get_mut(self.head)?.take()?;
        self.head = (self.head + 1) % self.slots.len();
        self.len -= 1;
        Some(item)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_in_first_out_across_the_end() {
        let mut r = Ring::new(3);
        assert_eq!(r.pop_front(), None);
        // Round after round, so that head and the next free slot pass
        // the end of the slots at every offset.
        let mut next = 0;
        for round in 1..=7 {
            for i in 0..round % 3 + 1 {
                assert_eq!(r.push_back(next + i), Ok(()));
            }
            for i in 0..round % 3 + 1 {
                assert_eq!(r.pop_front(), Some(next + i));
            }
            next += 10;
            assert!(r.is_empty());
        }
    }

    #[test]
    fn a_full_ring_gives_the_item_back() {
        let mut r = Ring::new(2);
        assert_eq!(r.push_back(1), Ok(()));
        assert_eq!(r.pop_front(), Some(1));
        assert_eq!((r.push_back(2), r.push_back(3)), (Ok(()), Ok(())));
        assert_eq!(r.push_back(4), Err(4));
        assert_eq!((r.len(), r.capacity()), (2, 2));
        assert_eq!((r.pop_front(), r.pop_front(), r.pop_front()), (Some(2), Some(3), None));
    }

    #[test]
    fn no_slots_hold_nothing() {
        let mut r = Ring::new(0);
        assert_eq!(r.push_back(1), Err(1));
        assert_eq!(r.pop_front(), None);
    }
}
