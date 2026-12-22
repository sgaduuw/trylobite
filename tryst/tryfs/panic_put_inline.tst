// A program that must panic, as tests.rs's #[should_panic] test
// put_refuses_an_inline_key would (panic_negative_block.tst says how
// these run). put takes no inline key: an inline value is longer than an
// Item, and seek cuts what it copies to VALUE_MAX words, so a value put
// back from an Item would lose its tail. The Rust checks it in a debug
// build only; tree.tst checks it in every build, so this program, built
// without checks, panics.
//
// carries: put_refuses_an_inline_key
// panics: an inline value is never put: it would be cut to an Item's

mod layout;
mod consts;
mod sum;
mod key;
mod tree;
mod extent;
mod bits;
mod store;
mod mem;
mod node;
mod fs;
mod ops;
mod data;
mod inline;

fn main() -> Word {
    let mut fs = fs::Fs::new(mem::MemStore::new(20));
    fs.format(20).unwrap();
    let f = fs.create(layout::ROOT_INO, "f", layout::T_FILE, layout::MODE_FILE).unwrap().ino;
    let v = [1, 2];
    let _ = fs.put(key::Key::inline(f), v[..]);
    0
}
