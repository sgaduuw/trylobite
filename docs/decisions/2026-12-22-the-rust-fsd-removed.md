# 2026-12-22 · The Rust fsd removed

**Why.** With the Tryst file server the default, the Rust one was kept
only as an alternative, and every change to fsd's behaviour had to be
made twice and tested twice (the `fsd-rust` CI job ran the whole suite
on it). The Tryst server is also the better of the two on every measure
taken ([fsd in Tryst](2026-12-22-fsd-in-tryst.md), all at detrytus
4190fab):

| | Rust fsd | Tryst fsd |
|---|---:|---:|
| `make fsbench` create (2,000 entries), steps | 155,279,290 | 125,849,540 |
| image, trytes | 79,233 | 70,458 |
| deepest call chain, trytes of stack | 11,871 | 5,838 |

**Decision.** One fsd, in Tryst. Gone: `servers/fsd/src` with its
`Cargo.toml` and `Cargo.lock`, the Makefile's `FSD_IMPL` and the
generated `servers/fsd/fsd-impl.s` it chose through, the `fsd-rust` job,
the tests of the switch, and `tests/test_fsd_calls.py`, which read the
Rust translation's calls. `servers/fsd/fsd.s` includes the Tryst host
assembly and the section directly. What stayed, and why:

- `servers/fsd` keeps its name and its assembly: `fsd.s` (start code,
  `fs_clock`, the buffers the section names as `extern static`s),
  `fs_find.s` and `fs_sum.s` (leaves the section calls), `fs_tryst.s`
  and `fs_tcopy.s` (the host's part for Tryst). It is the server's
  directory of `servers/` as every image program has one, and
  `tryst/fsd` the source, as `crates/` holds the IP server's crates; a
  move would rename the host assembly for no gain.
- The memcpy, memmove, memset, memcmp and bcmp only the Rust
  translation called went (`fs_copy.s` among them). `servers/ipd/ip_rt.s`
  had a copy of them, kept alike by a test; the bare-machine copy cases
  (once `tests/test_fsd_copy.py`) now run on `ip_rt.s` itself as
  `tests/test_ip_rt.py`, so the IP server's copies stay tested.
- `crates/tryfs` stays whole: the host's disk tool and `sbin/fsck` build
  on it, and the Tryst port is held to it, so a format change is still
  made in both. Its `Store` hooks that only the Rust server overrode
  (`find`, `verify_items`, `item_added` and its kin, `trytes`,
  `sum_words`) stay too: their defaults are what fsck and the host tool
  run, the port's store overrides the same hooks, and keeping the two
  copies module for module is what makes carrying a change by hand
  tractable. Taking them out is a refactor of its own.
- `tools/server.py` describes each server by its one source
  (`TrystServer` for fsd, `RustServer` for ipd), so the stack check
  reads the section as it reads a translation, and the Rust walk's own
  tests moved to the IP server.

**Tests.** `make clean`, `make kernel`, then the suite (`uv run pytest
-n auto --dist worksteal`), and the cargo tests of the crates whose
comments or build script changed.
