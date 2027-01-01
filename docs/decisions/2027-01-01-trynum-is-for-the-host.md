# 2027-01-01 · trynum is for the host

[The Rust library's going](2027-01-01-the-rust-library-goes.md) left `trynum`
with two users, `crates/tryfs` and the host's disk tool, and both run on the
host. So what only Rust on detrytus used goes: the machine's builtins
(`sys.rs`), `Trit`, `DWord`, `B64`, and every method that neither user calls,
among them the spellings in balanced ternary and base 27. The compiler said
which those are: with each method marked deprecated, it names every use.

**What stays** is `Tryte`, `Word` and `B32`, with the operations `tryfs` needs.
`Word`'s give what the machine's give, and `tests/model.rs` still holds them to
a model that works trit by trit, in a debug and a release build.

**A type or a method comes back from the history** with the first user it has.
New programs are Tryst, which has these numbers itself.
