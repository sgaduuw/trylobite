# 2026-12-12 · rsqrt in ternary floats, printed shortest (#263)

`bin/rsqrt` finds its roots by Newton's method as before, in `Float`,
and prints each with `sayln!` as `Float::write_decimal` writes it, the
shortest decimal that reads back. The `f32` column goes: there is one
float type now. Its usage line and exit 1 for a bad `N` stay, and it
is in the subset (`Word` counts, `esayln!`), so its baseline entries
(float 5, fmt-macro 2, int-binary 4) are gone, and with rmandel's the
`float` rule has no exceptions left.

- **The oracle** is the model's Newton steps and its brute-force
  shortest (`tests/test_rust.py`), and each printed root, parsed, reads
  back as the float the steps ended on. `sqrt(2)` is now
  `1.414213562`: Newton's method stops a place away from the correctly
  rounded root, `1.4142135624`, which `Float::sqrt` gives.
- **Size:** 7,360 trytes of program file, from 23,696 with core's float
  formatting (Grisu and Dragon), so it fits its first page and no
  longer takes a second (docs/kernel.md's example of a program that
  does is now `sshd` alone).
