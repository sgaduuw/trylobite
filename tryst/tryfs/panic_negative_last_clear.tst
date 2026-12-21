// A program that must panic, as a Rust #[should_panic] test would
// (panic_negative_block.tst says how these run). Bits::last_clear
// refuses a negative start, as consts.rs's index() does, rather than
// walking down past block 0.
//
// panics: tryfs: a word is not an index

mod layout;
mod bits;

fn main() -> Word {
    let mut a = bits::Bits::new();
    let _ = a.last_clear(-1, 27);
    0
}
