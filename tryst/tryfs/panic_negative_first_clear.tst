// A program that must panic, as a Rust #[should_panic] test would
// (panic_negative_block.tst says how these run). Bits::first_clear
// refuses a negative end, as consts.rs's index() does, rather than
// finding nothing below it. A negative start is refused too, but by
// `has` as the walk's first look, so it would not show this guard gone.
//
// panics: tryfs: a word is not an index

mod layout;
mod bits;

fn main() -> Word {
    let mut a = bits::Bits::new();
    let _ = a.first_clear(0, -1);
    0
}
