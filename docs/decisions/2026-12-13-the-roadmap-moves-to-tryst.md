# 2026-12-13 · The roadmap moves to Tryst

The owner wants a language of the project's own instead of a compiler
for a subset of Rust: Tryst, ternary-first, with roughly Rust's features
and safety, compiled straight to detrytus. Its design, its specification
and its first stage live in detrytus (`docs/tryst.md`; detrytus #163,
#168, #169, #170, and detrytus CONTEXT "Tryst, a native ternary-first
language"). `docs/roadmap.md` follows:

- **Why not the Rust subset compiler.** It kept Rust's binary shape:
  `i64` limbs, `u8` strings and `usize` fences, which the trynum
  migration (#210) spends its effort keeping faithful, and which a
  compiler for the subset would have had to carry too. Tryst makes
  `Word`, `Tryte` and `Trit` primitive and leaves binary types to
  libraries.
- **Safety moves into the compiler.** Host rustc cannot read Tryst, so
  "rustc checks in CI" no longer covers ported code. Tryst checks types,
  exhaustiveness, initialisation, moves and exclusivity itself. Stored
  references are gone (parameters are borrowed, `inout` or `sink`;
  borrows end with their block), so there are no lifetimes and the
  checker stays small enough to self-host. The roadmap's open question
  on a borrow checker is answered by it.
- **Milestone 4 follows Tryst's stages:** core language (done), generics
  and traits, closures and the heap, kernel features, then the compiler
  in itself and in the guest. Each stage is proven by porting real
  trylobite code, and crates move as their stage lands.
- **What does not change.** Rust stays until each crate moves, held to
  `docs/rust-subset.md` and checked by host rustc. The trynum migration
  (#223, #224) continues, since ternary-shaped Rust is what porting
  needs. Trice keeps the speed leaves until Tryst can take them, and the
  servers in assembly still move to Rust first (#226). (Superseded
  2026-12-23, see "The assembly servers go straight to Tryst".)
