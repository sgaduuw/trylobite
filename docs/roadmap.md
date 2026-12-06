# Roadmap: a self-hosting trylobite

Where trylobite is going, and the decisions that shape the way there.
Status: direction agreed 2026-12-06. The milestones are a plan, not a
schedule. CONTEXT.md (2026-12-06, "Self-hosting, packages, static
programs") records why.

## The goal

trylobite builds itself on itself, the way the BSDs do:

- **Userland:** every program and server, built in the running system.
- **Kernel:** built in the running system, then installed with the old
  one kept to fall back to.
- **Toolchain:** the assembler, the compiler and the build driver are
  trylobite programs too. The compiler compiles itself.

Making a fresh disk image is a release step, not part of this. The host
keeps doing it (`tools/fs.py`). An in-system image builder can come much
later.

Unlike `make buildworld`, an update rebuilds only what changed. It ships
as packages, one per program, so an update can target a single tool.

## Decisions

### Rust stays, for its safety

trylobite's programs stay in Rust. Trice (detrytus `docs/trice.md`) is
not a replacement for it, but it has a place below it: see "Which
language where" below.

rustc cannot move into trylobite. It is millions of lines, LLVM is C++
we have no way to build here, and it needs gigabytes. So the compiler
that runs in trylobite is a new one: a compiler for a defined **subset
of Rust**, written in that subset and emitting detrytus code directly.
Because it targets the machine, `usize` can be a word, and the 32/64
mismatch of today's path (rustc for a 32-bit target, then `detrytus ll`)
goes away by construction.

Safety is split while that compiler grows. Host rustc keeps checking the
same source in CI (types and borrows), and the in-system compiler
generates the code. Whether trylobite later gets its own borrow checker
is left open.

What follows now:

- **The subset is written down and enforced early.** A document says
  which Rust features trylobite code may use, and a lint or test fails on
  the rest. Without it, the code grows past what a home-grown compiler
  can handle, and the gap costs more every month. That document is
  [`docs/rust-subset.md`](rust-subset.md), and the suite holds the tree
  to it with a ratchet (`tools/subset.py`).
- **Words get their own type** (#208): an `i64` newtype with checked
  conversions only, so a word cannot be cut to 32 bits by accident. A
  rustc build keeps it a checked `i64`; the subset compiler can make it a
  native word.
- **New tools are written in Rust**, not Python, so they can run in the
  guest. Today's Python build tools are ported as the build moves in.

### Which language where

Three tiers, decided 2026-12-06. Code goes in the highest tier that can
do its job.

1. **Rust, wherever it works.** Its safety is why it stays. This
   includes the servers still written in assembly (`init`, `consd`,
   `piped`, `netd`, `diskd`): ipd's port (#194) showed a server can move
   to Rust, so they move to Rust, not to Trice.
2. **Trice, where Rust is a poor fit but a compiler still beats hand
   assembly.** Trice computes in words, trytes and trits natively, with
   trit-wise operations, `tex`/`tins`, binary operations and `sys` as
   builtins, and `asm { ... }` for an instruction it lacks. Its compiler
   goes straight to detrytus, with no LLVM and no 32/64 friction. That
   suits the speed leaves Rust calls into (`servers/fsd/fs_find.s`, the sums and
   copies, `servers/ipd/ip_order.s`) and parts of program start-up: code that is
   assembly today only because Rust was slow on the binary path.
3. **Assembly, only where nothing else can work:** trap entry and exit,
   context switches, boot entry, locks, and the boot ROM.

Trice code has none of Rust's checks, so it is held to assembly's
standard: small, listed, and covered by tests. Before the first Trice
leaf that passes words to or from Rust, the calling convention needs
settling: Rust passes a `Word` as an `i64`, two words in two registers,
while a Trice `int` is one word in one register. Today's assembly
leaves avoid that by taking pointers and 32-bit values.

Trice also helps self-hosting. Its compiler is Rust (detrytus
`rust/tc`), so it can be among the first tools moved into trylobite in
milestone 3, giving trylobite a compiler of its own long before the
subset compiler exists.

### Every program is static

No shared libraries. Each program carries the parts of its crates it
uses, as it does today.

- **detrytus can't easily do them.** A pointer in static data is four
  trytes computed with `/` and `%`, which only the assembler can work
  out, and the linker's relocations are linear (detrytus CONTEXT, "Rust
  through LLVM IR"). Shared libraries would need non-linear relocations
  at load time, position-independent code or fixed library addresses,
  and a dynamic loader.
- **Each program is pruned.** The translator keeps only what `main`
  reaches. A shared `trystd` would carry everything.
- **No indirection.** No calls through tables, and the cross-crate
  inlining is already done.
- **It suits packages.** No dependencies at run time, no version skew
  between a program and a library, one atomic rename to install, a
  trivial rollback, and builds that can be reproducible.
- **Less to attack.** No library preloading and no loader to exploit.

The costs:

- **A library fix ships every program that uses it.** At about sixty
  programs, and with builds that redo only what changed, that is cheap.
- **Memory.** `spawn` and `spawnw` copy a program's image into every
  process (docs/kernel.md, Booting), so two shells hold two copies.
  If that ever matters, the fix is for processes running the same
  program to share their read-only code pages: a kernel change, with no
  linker or loader work, that covers the common case (several shells,
  sshd sessions, httpd workers). Measure first: how many processes run
  the same program at once, and how much of the free pages their images
  take.

### Shared behaviour lives in servers

When something has to be fixed in one place, or keeps state that
programs share, it belongs in a server reached over IPC (fsd, ipd,
consd), not in a library. A fix to a server is one package. Pure code
(parsing, formatting, data structures, `tryfs`) stays in static crates.
If keys or crypto code ever need updating without rebuilding their
users, the answer is a small server, not a shared library.

### Packages, one per program

Every program, server and the kernel is its own package. A package is
one image plus metadata.

- **Contract versions.** Packages share no code at run time, but they do
  share contracts: the kernel's system call ABI, each server's message
  protocol (fsd, ipd, consd), and the on-disk format (fsd, fsck). A
  package's metadata says which versions it provides and which it needs,
  and the installer refuses a set that does not fit, such as a new fsd
  with an old fsck.
- **Content-addressed, reproducible builds.** A package's identity is a
  hash of its inputs: its sources, the crates it uses, the headers it
  includes, the compiler and the detrytus version. Only packages whose
  hash changed are rebuilt, and only those whose output changed are
  shipped. A compiler change rebuilds everything, correctly. The
  program cache in `~/.cache/trylobite`, keyed on the detrytus binary's
  digest, is a precedent.
- **Headers by subsystem.** `include/layout.s` is included almost
  everywhere, so one edit rebuilds nearly everything. Splitting it by
  subsystem limits that.
- **Atomic installs, with rollback.** Each package installs by renaming
  its image into place. A snapshot before an update gives rollback, as
  boot environments do in FreeBSD. That moves snapshots (format 6's root
  table has room for 80) up the list.
- **Distribution.** Packages come from a repository over HTTP (httpd and
  `fetch` exist) and are signed. The package manager is itself a
  package; the first one comes with the image.

Packaging does not wait for self-hosting. The host builds packages and
the guest installs them, so targeted updates can come long before the
in-system compiler. When the guest builds too, its packages should match
the host's byte for byte, which also checks the self-hosted toolchain.

### What stays on the host

- The first build of the subset compiler, by rustc.
- Release images.
- rustc as the safety check in CI, until or unless trylobite has its own.

## Milestones

Roughly in order. Each pays off on its own before the next starts.

1. **Foundations, now.**
   - The Rust subset, written down, with its lint.
   - `Word` (#208).
   - New tools in Rust.
2. **Packages, built on the host.**
   - Package format and metadata, contract versions included.
   - Content-addressed, reproducible builds.
   - Signing.
   - An in-system package manager with atomic installs.
   - Snapshots, for rollback.
   - Installing a kernel, with the old one kept: write it to fresh
     blocks, switch the boot record in one step, fall back on failure.
     The fallback may need boot ROM support in detrytus.
3. **Building in the guest.**
   - **Limits:** measure and raise what one process may have (address
     space, memory) and how large a disk and a file may be. A compiler
     working on a source tree needs far more than today's programs.
   - **Sources on disk,** as `/usr/src`, kept current with `tar`,
     `fetch` or `ssh`.
   - **A build driver** that reads one build description and runs on
     both host and guest. The Python tools that build the kernel and the
     server images move into it.
   - **The assembler** (detrytus's `asm` crate) as a trylobite program:
     the first real self-hosting.
   - **Replacing running programs.** Installing must replace programs in
     use, fsd included, with running processes keeping their loaded
     image. Check what fsd and the loader do today.
   - The packages built here should match the host's.
4. **The subset compiler.** The long pole, months of work.
   1. On the host, it builds userland, and the suite passes on what it
      built.
   2. It builds the kernel: `no_std`, the `detrytus.*` builtins, named
      sections, signed pointers.
   3. It compiles itself to a fixed point: stage 2 and stage 3 are
      identical.
   4. It runs in the guest. The installed compiler builds the new one,
      and the new one builds everything else.

## Open questions

- Which Rust features the subset admits, and how much of `core` it
  needs, or whether trylobite brings a small core of its own.
- Whether trylobite needs its own borrow checker, or host rustc as the
  checker is enough.
- The package format, its metadata, and how contract versions are named.
- Which signature scheme packages use, and whether sshd's crypto serves.
- How the boot ROM picks a fallback kernel.
- Whether processes running the same program should share code pages,
  once the measurement says.
