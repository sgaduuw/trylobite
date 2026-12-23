# 2026-12-06 · The repository laid out by role (#227, under #212)

The repository moves to a layout by role in one mechanical change, now,
before the #210 migration and the #226 server ports start in parallel
sessions that would each conflict with a later move. No code changed
beyond paths (the plan is
`docs/superpowers/plans/2026-12-06-layout-by-role.md`):

| Before | After |
|---|---|
| `lib/rust/<crate>/` | `crates/<crate>/` |
| `lib/rust/start.s` | `lib/rust-start.s` |
| `user/rust/fsd/`, `user/fsd.s`, `user/fs_*.s` | `servers/fsd/` |
| `user/rust/ipd/`, `user/ipd.s`, `user/ip_*.s` | `servers/ipd/` |
| `user/<server>.s` (init, consd, piped, netd, diskd) | `servers/<server>/<server>.s` |
| `user/fsd-rust.s`, `user/ipd-rust.s` (generated) | `servers/fsd/fsd-rust.s`, `servers/ipd/ipd-rust.s` |
| `user/ping.s`, `pong.s`, `pingpong.s`, `demo-init.s` | `examples/<name>.s` |
| `bin/<tool>.rs`, `bin/sh.rs` with `bin/sh/` | `bin/<tool>/main.rs`, `bin/sh/main.rs` with its modules beside it |
| `sbin/<daemon>.rs` | `sbin/<daemon>/main.rs` |

`servers/` holds the programs built into the kernel image that run the
system: the servers that hold calls, and init; programs that run in the
background (httpd, sshd, ntpd, svcd, dhcp, telnetd) stay in `sbin/`
(AGENTS.md). The entries written before this one, those of the same
day included, and the plans and specs before it, keep the old paths. A checkout from before the move
keeps untracked leftovers after pulling it (the generated
`user/fsd-rust.s` and `user/ipd-rust.s`, Cargo.lock files): `rm -rf user
lib/rust`.

**Not byte-identical, and why that still proves a move.** rustc writes
each crate's remapped source path (`/trylobite/lib/rust/trystd/...`)
into the programs where a panic location would be, and cargo derives
each crate's hash from its path, which decides which upstream crate
instantiates a shared generic. So a plain build after the move differs:
the programs by their shorter or longer path strings, `make benchmark`
by one step (195,232,196). A verification build that remapped every
moved path back to its old name (`--remap-path-prefix`, not committed)
gave 195,232,197 steps and an image whose programs were byte-identical
to before the move but `/sbin/httpd`, 40 trytes smaller: rustc put two
`Vec<String>` instances in tryhttp instead of trystd, one duplicate
drop body fewer. `kernel/trykern.s` and `ipd-rust.s` came out
byte-identical, `fsd-rust.s` identical but for crate hashes in symbol
names; the image's paths, modes and owners matched. The step count after
this change is 195,232,196.

**trystd's build script looks up for `include/layout.s`.** It joined a
fixed `../../../` to each crate's directory, which held only while
every crate sharing the script sat three levels deep; `crates/` is two
deep, `kernel/rust/trykern` and `tools/rust/tryfs` stay three.
