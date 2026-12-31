// The files httpd keeps in memory (#293), by path. One goes out again only
// while its file is what it was when read, or, with `recheck` set, until a time
// that whoever put or checked it said; those used least recently go to make
// room. It takes no lock and reads no clock.

use body::Body;
use trystd::fs::Stat;
use trystd::fs::Time;

pub struct Entry {
    path: Vec[Tryte],
    body: Body,
    until: DWord, // when it is to be looked up again
    used: Word,   // the cache's clock when it was last
}

pub struct Cache {
    pub entries: Vec[Entry], // few enough, a site's files, to search in order
    pub size: Word,          // trytes in all, at most `limit`
    limit: Word,
    file_limit: Word,
    clock: Word, // uses so far
}

// Whether a file is what it was: any change to it, a chmod or a chown too,
// moves its ctime, and a new file at its path has another inode.
pub fn unchanged(a: Stat, b: Stat) -> bool {
    a.ino == b.ino && a.size == b.size && same_time(a.mtime, b.mtime) && same_time(a.ctime, b.ctime)
}

fn same_time(a: Time, b: Time) -> bool { a.secs == b.secs && a.nanos == b.nanos }

impl Cache {
    // One of at most `limit` trytes in all and `file_limit` a file; a limit of
    // 0 keeps nothing.
    pub fn new(limit: Word, file_limit: Word) -> Cache {
        Cache { entries: Vec::new(), size: 0, limit: limit, file_limit: file_limit.min(limit), clock: 0 }
    }

    // Whether a file of `size` may be kept, so is worth reading whole.
    pub fn fits(self, size: Word) -> bool { self.limit > 0 && size <= self.file_limit }

    // The file at `path`, if it is still `stat`: good unchecked until `until`.
    // One that has changed is dropped.
    pub fn get(inout self, path: [Tryte], stat: Stat, until: DWord) -> Option[Body] {
        let i = self.find(path)?;
        if !unchanged(self.entries[i].body.stat(), stat) {
            self.remove(i);
            return None;
        }
        self.entries[i].until = until;
        Some(self.use_of(i))
    }

    // The file at `path`, if it is good unchecked at `now`.
    pub fn fresh(inout self, path: [Tryte], now: DWord) -> Option[Body] {
        let i = self.find(path)?;
        if now < self.entries[i].until { Some(self.use_of(i)) } else { None }
    }

    // Keep `body` for `path`, good unchecked until `until`, in place of what
    // was there, if it fits.
    pub fn put(inout self, path: [Tryte], sink body: Body, until: DWord) {
        let size = body.len();
        if !self.fits(size) {
            return;
        }
        if let Some(i) = self.find(path) {
            self.remove(i);
        }
        while self.size + size > self.limit {
            let mut oldest = 0;
            for i in 1..self.entries.len() {
                if self.entries[i].used < self.entries[oldest].used {
                    oldest = i;
                }
            }
            self.remove(oldest);
        }
        self.clock += 1;
        self.size += size;
        self.entries.push(Entry { path: Vec::of(path), body: body, until: until, used: self.clock });
    }

    fn find(self, path: [Tryte]) -> Option[Word] { self.entries[..].position(fn(e) e.path[..].same(path)) }

    fn use_of(inout self, i: Word) -> Body {
        self.clock += 1;
        self.entries[i].used = self.clock;
        self.entries[i].body.share()
    }

    fn remove(inout self, i: Word) {
        self.size -= self.entries[i].body.len();
        self.entries.remove(i);
    }
}
