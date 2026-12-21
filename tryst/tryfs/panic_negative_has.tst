// A program that must panic, as a Rust #[should_panic] test would
// (panic_negative_block.tst says how these run). Bits::has refuses a
// negative block, as consts.rs's index() does, rather than reading word
// 0 for blocks -26 to -1.
//
// panics: tryfs: a word is not an index

mod layout;
mod bits;

fn main() -> Word {
    let mut a = bits::Bits::new();
    let _ = a.has(-1);
    0
}
