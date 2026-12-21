// crates/tryfs/src/consts.rs's counterpart, which has nothing left to
// hold. In Rust it chose which of include/layout.s's numbers are values
// (a `Word`) and which are positions and sizes (a `usize`), and
// converted between the two with `index` and `word`, each checking its
// argument in a debug build. Tryst has no `usize`: a length, an index
// and a size are all a `Word` (docs/tryst.md section 3), so every
// number is layout.tst's as it is, and there is nothing to convert.
// What `index` checked, that a negative word is never used as an index,
// Tryst's indexing checks on every access, in every build (section 4).
//
// Its two tests are not carried. Each expects a panic (`should_panic`),
// which a Tryst test cannot (section 11: a panic ends the run), and
// each is of a conversion this tree does not have: a negative word
// taken as an index, and `usize::MAX` taken as a word.
