# 2026-12-22 · Programs in Tryst: echo, head, touch and wc

The first programs of `bin/` in Tryst, over the first modules of a trystd
in Tryst (`tryst/trystd`). None needs a heap, which Tryst does not have
yet; they prove the start code, the system calls and the build that its
stage 3, part 2 needs for `sort`, `grep` and `ls`. Three decisions are the
owner's:

- **Four more programs than the stage 3 design names, and earlier.** It
  said none but `sort`, `grep` and `ls` would move.
- **The Rust copies stay for now, and `main.tst` wins** where a directory
  has both. One function says so, `program_sources` in `tools/fs.py`, and
  make and the tests both ask it. Neither builds those four `main.rs` any
  more, so they can go stale: they go once part 2 is in.
- **A panic says its message** on standard error before the program ends
  with `RUST_PANIC`. A Rust program's says nothing.

And what shaped the rest:

- **The entry is `run`, not `main`.** Tryst keeps `main` for a program on
  the bare machine and refuses it parameters; a program here gets argc
  and argv in a0 and a1 from `spawnw`, which is already a call of
  `run(argc, argv)`.
- **An address is a `Word`,** as in `tryst/fsd`, since Tryst has no raw
  pointer to a slice. An argument is its string's address, ended by a 0,
  and a path goes to the file server as it came.
- **Output is one 243-tryte buffer** (`io::Out`), written whole however
  long the line. The Rust's `Line` drops what runs past its buffer; no
  program's output within that differs. `Show` and `format` replace it.
- **An argument is code points, not UTF-8.** `touch hé` works, where the
  Rust `head`, `touch` and `wc` panic: their `env::args` wants bytes.
  `cp` still does; the other Rust tools were not tried.
- **The error texts are a second copy** of `Error::message`'s, which a
  test holds to the Rust's (`tests/test_tryst_programs.py`).
