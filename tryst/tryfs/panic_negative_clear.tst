// A program that must panic, as a Rust #[should_panic] test would
// (panic_negative_block.tst says how these run). Bits::clear refuses a
// negative block, as consts.rs's index() does, rather than clearing a
// trit of word 0 and counting a block taken away that was never in.
//
// panics: tryfs: a word is not an index

mod layout;
mod bits;

fn main() -> Word {
    let mut a = bits::Bits::new();
    a.clear(-1);
    0
}
