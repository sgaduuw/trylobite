// A program that must panic, as a Rust #[should_panic] test would, which
// a Tryst test cannot be (a panic ends the test image). `make
// tryst-test` builds each panic_*.tst as a program, runs it, and passes
// it only when it stops with the panic its `// panics:` line names.
//
// A negative block is no block: consts.rs's index() refuses one, and so
// must Bits here, where -26 to -1 would otherwise truncate to word 0
// and a trit of 3^-1, which is 0, so `set` would count a block it never
// put in.
//
// panics: tryfs: a word is not an index

mod layout;
mod bits;

fn main() -> Word {
    let mut a = bits::Bits::new();
    a.set(-1);
    0
}
