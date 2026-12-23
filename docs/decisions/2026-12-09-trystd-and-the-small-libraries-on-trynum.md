# 2026-12-09 · trystd and the small libraries on trynum (#221)

#221 moves `trystd`, `tryhttp`, `trysvc` and `trycrypto` onto trynum's
types in four pull requests: printing and typed layout constants (PR
1), then trystd's modules (2a, 2b) and the small libraries (2c). The
plan, with its rulings, the owner's answers and each step as landed,
is `docs/superpowers/plans/2026-12-08-trystd-migration.md`.

- **Printing without `core::fmt`.** `io::Line` became the sink: pieces
  (`io::Piece`) write themselves, formats are typed values in
  `io::form` (`Pad0`, `Right`, `Left`, `Tern`, `Hept`, `Hex`, `Oct`,
  `Millis`, `Octet`), and `say!`, `sayln!`, `esay!` and `esayln!` only
  sequence `emit` calls. `Hept` is balanced base 27 in the owner's
  alphabet, defined once in trynum. `u8` is not a piece; `usize` is
  the one binary integer that is.
- **Twins, not changes (strategy A).** Where a public item has a binary
  integer, a `_w` twin sits beside it with its own body, and the old
  form keeps its body until #223 moves the programs, deletes it and
  renames the twin back. Making the old forms delegate to the twins
  put six programs over a page (grep, passwd, su, ntpd, ssh-keygen,
  ssh), since a word crosses a call as two limbs and every conversion
  costs instructions. A twin accepts what the old type held and
  refuses the rest: `E_INVAL` for an argument past an `i32`,
  `E_NOPROC` for a process or group outside `0..=i32::MAX`.
- **The system-call edge.** `sys`'s word wrappers check once that an
  argument fits an `i32`; the result comes back whole, its high limb
  in `a1` (`sysw`). Ticks and clock times are `DWord`. A seek to 2^31
  still fails: fsd cuts its reply to an `i32`, which waits for whole-
  word system-call arguments (#241).
- **`Debug` only in test builds,** in trystd and tryhttp; the seven
  programs that `unwrap`ped or `{:?}`-printed trystd's errors handle
  them.
- **A host-tested crate cannot depend on trystd:** `cargo test` meets
  trystd's language items beside std's. So `tryhttp` writes to an
  `FnMut(&[u8])`, as `Word::write_decimal` does, not to `Piece`.
- **`tryssh` is #223's** (the owner, 2026-12-09). Of its 42
  `int-binary`, 33 are `u32` in the API ssh, sshd and ssh-keygen use
  and the bodies behind it, and 9 are `u64`: `Window::space`, a count,
  with the arithmetic on it in `channel.rs` (6), and the nonces and the
  seek in `transport.rs` (3). Twins would have moved no count, and
  `Link` and `disconnect` need a live connection, so they could not be
  tested before a caller existed. #223 changes them in place with
  those callers: the `u32`s to `B32`, `space` to a `Word` or `DWord`,
  the nonces and the seek to `B64`. ssh has 224 trytes before its next
  page.
- **Recorded exceptions** (`docs/rust-subset.md`, The ratchet): `Arc`
  for good where threads share ownership (ruling 7); until #223 the
  old forms, the `print!` family and the `Display` impls programs
  still use, and `sys.rs`'s raised `int-binary` (77 to 82).
- **Numbers.** `make benchmark` 190,867,983 steps after #220,
  191,028,728 at 2b's merge (+0.08%), unchanged by 2c. 2a changed no
  program's size; 2b grew rthreads 118 trytes (+0.85%) and shrank ssh,
  telnet, httpd, sshd and telnetd by 100 to 140; 2c shrank passwd
  2,675 (trycrypto's last `format!`) and changed nothing else. No
  program changed page.
