// A program that must panic, as a Rust #[should_panic] test would
// (panic_negative_block.tst says how these run). Bits::count refuses a
// negative end, as consts.rs's index() does, rather than counting none.
//
// panics: tryfs: a word is not an index

mod layout;
mod bits;

fn main() -> Word {
    let mut a = bits::Bits::new();
    let _ = a.count(-1);
    0
}
