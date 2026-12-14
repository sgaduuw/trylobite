//! The bookkeeping of httpd's file cache (#293): which files' bodies it
//! holds, under what stamp, and which go when it is full. It does no I/O
//! and takes no lock: httpd keeps one behind a mutex, with the file's
//! metadata as the stamp and a shared, read-only body.
//!
//! A body is kept only for the stamp the file had when it was read; a
//! lookup under any other stamp drops it. The cache holds at most
//! `limit` bytes in all and no body over `file_limit`; to make room it
//! drops the bodies used least recently. A dropped body a worker is
//! still sending lives on in that worker until it is done.

use alloc::string::String;
use alloc::vec::Vec;

struct Entry<S, B> {
    path: String,
    stamp: S,
    body: B,
    len: usize,
    /// When it was last looked up or put in, by the cache's own count.
    used: usize,
}

pub struct Cache<S, B> {
    /// Few enough (a site's files) to search in order.
    entries: Vec<Entry<S, B>>,
    /// The bytes the entries hold.
    size: usize,
    limit: usize,
    file_limit: usize,
    /// Lookups and insertions so far: what `used` counts in.
    clock: usize,
}

impl<S: PartialEq, B: Clone> Cache<S, B> {
    /// An empty cache of at most `limit` bytes, none of its bodies over
    /// `file_limit`. A limit of 0 keeps nothing.
    pub fn new(limit: usize, file_limit: usize) -> Cache<S, B> {
        Cache {
            entries: Vec::new(),
            size: 0,
            limit,
            file_limit: file_limit.min(limit),
            clock: 0,
        }
    }

    /// Whether a body of `len` bytes may be kept, so is worth reading
    /// whole to keep.
    pub fn fits(&self, len: usize) -> bool {
        len <= self.file_limit && self.limit > 0
    }

    /// The body kept for `path`, if it was kept under `stamp`; one kept
    /// under another stamp is stale, and dropped.
    pub fn get(&mut self, path: &str, stamp: &S) -> Option<B> {
        let at = self.entries.iter().position(|e| e.path == path)?;
        if self.entries[at].stamp != *stamp {
            self.remove(at);
            return None;
        }
        self.clock += 1;
        self.entries[at].used = self.clock;
        Some(self.entries[at].body.clone())
    }

    /// Keep `body`, `len` bytes, for `path` under `stamp`, replacing what
    /// was kept for it and dropping the least recently used bodies until
    /// it fits; nothing when it is over `file_limit`.
    pub fn put(&mut self, path: &str, stamp: S, body: B, len: usize) {
        if !self.fits(len) {
            return;
        }
        if let Some(at) = self.entries.iter().position(|e| e.path == path) {
            self.remove(at);
        }
        while self.size + len > self.limit {
            let oldest = (0..self.entries.len()).min_by_key(|&i| self.entries[i].used);
            let Some(oldest) = oldest else { break };
            self.remove(oldest);
        }
        self.clock += 1;
        self.size += len;
        self.entries.push(Entry {
            path: String::from(path),
            stamp,
            body,
            len,
            used: self.clock,
        });
    }

    /// The bytes kept, and how many bodies.
    pub fn held(&self) -> (usize, usize) {
        (self.size, self.entries.len())
    }

    fn remove(&mut self, at: usize) {
        let gone = self.entries.swap_remove(at);
        self.size -= gone.len;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn body(c: char, n: usize) -> String {
        core::iter::repeat_n(c, n).collect()
    }

    #[test]
    fn a_body_comes_back_under_its_stamp_only() {
        let mut c = Cache::new(100, 50);
        c.put("/a", 1, body('a', 10), 10);
        assert_eq!(c.get("/a", &1).as_deref(), Some("aaaaaaaaaa"));
        assert_eq!(c.get("/b", &1), None);
        // Another stamp: the file changed. The stale body is dropped,
        // not kept for a stamp that might come back.
        assert_eq!(c.get("/a", &2), None);
        assert_eq!(c.held(), (0, 0));
        assert_eq!(c.get("/a", &1), None);
    }

    #[test]
    fn the_least_recently_used_go_first() {
        let mut c = Cache::new(30, 30);
        c.put("/a", 0, body('a', 10), 10);
        c.put("/b", 0, body('b', 10), 10);
        c.put("/c", 0, body('c', 10), 10);
        assert!(c.get("/a", &0).is_some()); // now /b is the oldest
        c.put("/d", 0, body('d', 15), 15); // needs 15: /b, then /c go
        assert_eq!(c.held(), (25, 2));
        assert!(c.get("/a", &0).is_some());
        assert!(c.get("/d", &0).is_some());
        assert_eq!(c.get("/b", &0), None);
        assert_eq!(c.get("/c", &0), None);
    }

    #[test]
    fn a_body_over_the_file_limit_is_not_kept() {
        let mut c = Cache::new(100, 20);
        assert!(c.fits(20) && !c.fits(21));
        c.put("/a", 0, body('a', 21), 21);
        assert_eq!(c.held(), (0, 0));
        // The file limit is at most the whole limit.
        let c: Cache<usize, String> = Cache::new(10, 50);
        assert!(c.fits(10) && !c.fits(11));
    }

    #[test]
    fn a_limit_of_zero_keeps_nothing() {
        let mut c = Cache::new(0, 0);
        assert!(!c.fits(0));
        c.put("/a", 0, String::new(), 0);
        assert_eq!(c.held(), (0, 0));
        assert_eq!(c.get("/a", &0), None);
    }

    #[test]
    fn putting_a_path_again_replaces_its_body() {
        let mut c = Cache::new(100, 100);
        c.put("/a", 1, body('a', 10), 10);
        c.put("/a", 2, body('b', 20), 20);
        assert_eq!(c.held(), (20, 1));
        assert_eq!(c.get("/a", &2).as_deref(), Some(body('b', 20).as_str()));
    }
}
