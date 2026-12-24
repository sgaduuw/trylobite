# 2026-12-22 · Programs in Tryst: eight more small ones

`chmod`, `fail`, `hello`, `nologin`, `printenv`, `spin`, `uname` and
`upper`, on the terms of the four before them ([Programs in Tryst: echo,
head, touch and
wc](2026-12-22-programs-in-tryst-echo-head-touch-and-wc.md)): the Rust
copies stay, unbuilt, until part 2 is in. What they added to
`tryst/trystd`:

- **The environment is read where spawnw put it.** `lib/tryst-start.s`
  keeps a2, its address, in a word that `env::var`, `first_var` and
  `next_var` start from, rather than passing it to `run`, which would give
  every program a parameter only `printenv` wants. A variable is its
  string's address, as an argument is. Nothing sets one: that needs a new
  block, so a heap.
- **`os::release` adds the kernel's version to an `Out`** instead of
  giving back a record, as `uname` is the only one to ask. `free` and
  `uptime` will want the rest of SYS_INFO, and a record then.
- **The tests were run on the Rust programs first,** so what they hold the
  Tryst ones to is what the Rust did. Two things differ, both past ASCII:
  `chmod` and `uname` take such an argument, where the Rust panics, and
  `upper` leaves a letter such as š (353) alone, where the Rust takes
  it for the a (97) it is modulo 256 and changes it.
