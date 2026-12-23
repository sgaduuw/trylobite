# 2026-12-12 · The kernel no longer keeps a coprocessor bank (#263)

With rmandel and rsqrt on `Float`, no program used the binary
coprocessor (detrytus platform.md, page −15), yet every trap saved its
eight-word bank into the process record and `resume` put it back when
another process had used the hart. That goes: `ktrap`'s save, `resume`'s
restore and `fpu_owner`, the page −15 mapping, `V_FPU`, `FPU_KA`,
`FPU_REGS`, `PCB_FPU` (each record 24 trytes shorter) and the frame's
`SF_FPU` (a signal frame 24 trytes shorter; `sigreturn` no longer clears
a hart's ownership). A load from page −15 is now a page fault like any
unmapped page's (`tests/test_kernel.py`, red before the change).

- **Measured alone**, matched builds (`make clean clean-rust`, then
  `make BLOCKS=243 kernel disk`; `--seed 1958 --clock 1767225600
  --harts 1`), before at 749a6da and after on top of it:

  | | before | after | change |
  |---|---|---|---|
  | boot to the shell and `exit` | 973,644 steps | 937,662 | −35,982 (−3.7%) |
  | `make benchmark` | 173,312,669 steps | 167,355,932 | −5,956,737 (−3.4%) |
  | kernel code | 44,216 trytes | 43,862 | −354 |
  | kernel data spare | 14,704 trytes | 14,728 | +24 |
  | one `rmandel` (third run less second) | 365,979 steps | 357,755 | −2.2% |
  | one `rsqrt 99` | 1,882,017 steps | 1,856,794 | −1.3% |
  | one `rsqrt` | 333,769 steps | 326,439 | −2.2% |

  The save was 17 instructions on every trap, timer and system call
  alike, and the check before the restore 7 more on every `resume`.
- **Rust's `f32` and `f64`** would now fault at their first use of the
  coprocessor. The subset's `float` rule (no exceptions left) keeps them
  out of the source, but not out of what `core` brings in: see [Every
  Rust build refuses the binary
  coprocessor](2026-12-12-every-rust-build-refuses-the-binary-coprocessor.md),
  where the translator refuses them.
