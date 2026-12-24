# 2026-12-12 · rmandel draws in ternary floats (#263)

`bin/rmandel` keeps its algorithm and its picture, worked out now in
`Float`: each `+ - * /` one instruction, rounded to nearest, where `f32`
went through the coprocessor. Float has no literals, so 1.2, 2.4, −2.1
and 2.8 are tenths, `n / 10` rounded once, and its counts are `usize`.

- **The oracle is the model.** `tests/test_rust.py` draws the picture
  with `tests/ternary_float.py`, operation for operation in the
  program's order, where it used numpy's float32.
- **The picture did not change.** About 9.5 digits against `f32`'s 7
  and a different rounding leave every one of the 520 characters as it
  was, so the picture alone cannot tell which floats drew it; a second
  test requires the float instructions in rmandel's translation (red on
  the `f32` program, green now).
