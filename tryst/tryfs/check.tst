// crates/tryfs/src/check.rs, its first part: the tree's shape, as
// `records` and `collect` walk it. The rest of the checker (what the
// items say about inodes, directories and files, and its findings as
// text) is not ported yet; the tests here use this part after every
// change, where the Rust's `ok` uses the whole.
//
// The Rust collects every leaf item into a Vec for the checks that
// follow; Tryst has no heap yet (stage 3), and the shape alone needs
// none of them kept, so the walk counts them. Two keys in a node are
// compared as it goes, where the Rust gathers the node's items first.

use layout::N_SUM;
use layout::CH_BLOCK;
use layout::CH_SUM;
use layout::CHILD_WORDS;
use fs::Fs;
use key::Key;
use key::cmp;
use node;
use store::Store;

// What is wrong with the tree's shape: the Rust's CheckError variants
// that `records` gives, each naming the node.
#[derive(Copy, Clone, Eq)]
pub enum Shape {
    // A node that cannot be read, and why.
    Unreadable(Word, Word),
    // The root, not of the sum the root table records.
    RootSum(Word),
    // An inner node with no children.
    NoChildren(Word),
    KeysOutOfOrder(Word),
    KeyBelowParent(Word),
    KeyPastParent(Word),
    // An inner node's item whose value is not a child's.
    NotAChild(Word),
    // A child, not of the sum its parent records: the parent and child.
    ChildSum(Word, Word),
}

// Walk the tree, checking its shape on the way: keys rise within each
// node and stay within what their parent says, each child is of the sum
// its parent records, and the root of the sum the root table records. A
// root the table does not name yet (a call's own, before its commit) has
// no recorded sum to compare. The leaf items, counted.
pub fn shape[S: Store](inout fs: Fs[S]) -> Result[Word, Shape] {
    let root = fs.root;
    if fs.root == fs.live.root {
        let s = match fs.node(root) {
            Ok(s) => s,
            Err(e) => return Err(Shape::Unreadable(root, e)),
        };
        if fs.store.word(s, N_SUM) != fs.live.sum {
            return Err(Shape::RootSum(root));
        }
    }
    let mut n = 0;
    collect(inout fs, root, None, None, inout n)?;
    Ok(n)
}

fn collect[S: Store](inout fs: Fs[S], b: Word, lo: Option[Key], hi: Option[Key], inout out: Word) -> Result[(), Shape] {
    let s = match fs.node(b) {
        Ok(s) => s,
        Err(e) => return Err(Shape::Unreadable(b, e)),
    };
    let level = node::level(fs.store, s);
    let n = node::count(fs.store, s);
    if level > 0 && n == 0 {
        return Err(Shape::NoChildren(b));
    }
    // The keys in turn, each against the one before.
    let mut pos = node::ITEMS;
    let mut prev = Key::empty();
    for i in 0..n {
        let s = match fs.node(b) {
            Ok(s) => s, // the walk below may have moved it
            Err(e) => return Err(Shape::Unreadable(b, e)),
        };
        let k = node::key(fs.store, s, pos);
        if i > 0 && cmp(prev.words(), k.words()) != Trit::Neg {
            return Err(Shape::KeysOutOfOrder(b));
        }
        let next = pos + node::size(fs.store, s, pos);
        // An inner node's first key bounds nothing: its child covers
        // every key below the second's.
        let bound = level == 0 || i > 0;
        if bound {
            if let Some(lo) = lo {
                if cmp(k.words(), lo.words()) == Trit::Neg {
                    return Err(Shape::KeyBelowParent(b));
                }
            }
        }
        if let Some(hi) = hi {
            if cmp(k.words(), hi.words()) != Trit::Neg {
                return Err(Shape::KeyPastParent(b));
            }
        }
        if level == 0 {
            out += 1;
        } else {
            if node::vlen(fs.store, s, pos) != CHILD_WORDS {
                return Err(Shape::NotAChild(b));
            }
            let c = node::value(fs.store, s, pos, CH_BLOCK);
            let sum = node::value(fs.store, s, pos, CH_SUM);
            // The next key, the child's bound above, or the parent's.
            let above = if i + 1 < n { Some(node::key(fs.store, s, next)) } else { hi };
            let cs = match fs.node(c) {
                Ok(cs) => cs,
                Err(e) => return Err(Shape::Unreadable(c, e)),
            };
            if fs.store.word(cs, N_SUM) != sum {
                return Err(Shape::ChildSum(b, c));
            }
            let below = if i > 0 { Some(k) } else { lo };
            collect(inout fs, c, below, above, inout out)?;
        }
        prev = k;
        pos = next;
    }
    Ok(())
}
