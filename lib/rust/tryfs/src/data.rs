//! A file's data: where its blocks are, and giving them back.
//!
//! A file's data is its extents, [ino, K_EXTENT, end] = [first block,
//! length, birth, sums...] (see [`crate::extent`]): file blocks end -
//! length to end - 1, in disk blocks first to first + length - 1. A file
//! block no extent covers is a hole, and reads as zeros.

use crate::extent::Extent;
use crate::fs::Fs;
use crate::key::Key;
use crate::layout::*;
use crate::store::Store;
use crate::tree::Item;
use crate::Result;

impl<S: Store> Fs<S> {
    /// The disk block holding file block `fb` of inode `ino`, or NO_BLOCK
    /// for a hole.
    pub fn bmap(&mut self, ino: i64, fb: i64) -> Result<i64> {
        for &(i, first, len, start) in self.ecache.iter().flatten() {
            if i == ino && first <= fb && fb < first + len {
                return Ok(start + fb - first);
            }
        }
        let mut it = Item::new();
        if !self.seek(&Key::extent(ino, fb), true, &mut it)? {
            return Ok(NO_BLOCK);
        }
        let k = it.key;
        if k.ino() != ino || k.kind() != K_EXTENT {
            return Ok(NO_BLOCK);
        }
        let end = k.w[2];
        let e = Extent::from_value(it.value()).ok_or(E_IO)?;
        let first = e.first(end);
        if fb < first {
            return Ok(NO_BLOCK);
        }
        self.cache_extent((ino, first, e.len, e.start));
        Ok(e.start + fb - first)
    }

    /// Give back inode `ino`'s data blocks from file block `from` on.
    pub fn free_data(&mut self, ino: i64, from: i64) -> Result<()> {
        let mut it = Item::new();
        loop {
            if !self.seek(&Key::extent(ino, from), true, &mut it)? {
                return Ok(());
            }
            let k = it.key;
            if k.ino() != ino || k.kind() != K_EXTENT {
                return Ok(());
            }
            let end = k.w[2];
            let Some(e) = Extent::from_value(it.value()) else {
                return Err(E_IO);
            };
            let (start, len, first) = (e.start, e.len, e.first(end));
            self.delete(&k)?;
            let keep = (from - first).max(0); // blocks of it below from
            for b in start + keep..start + len {
                self.release(b);
            }
            if keep > 0 {
                // What stays keeps its birth and its sums, in the value
                // `it` still holds; those of the blocks given back go.
                let n = Extent::shorten(&mut it.value, keep);
                self.put(&Key::extent(ino, first + keep), &it.value[..n])?;
            }
        }
    }
}
