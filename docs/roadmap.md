# Roadmap: a self-hosting trylobite

Where trylobite is going, and the decisions that shape the way there.
Status: direction agreed 2026-12-06; the language and milestone 4
revised 2026-12-13 for Tryst. The milestones are a plan, not a schedule.
[Self-hosting, packages, static programs](decisions/2026-12-06-self-hosting-packages-static-programs.md)
(2026-12-06)
and [The roadmap moves to Tryst](decisions/2026-12-13-the-roadmap-moves-to-tryst.md)
(2026-12-13) record why.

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

### Tryst, with its own safety checker

trylobite's code moves from Rust to **Tryst**, a ternary-first language
of the project's own (detrytus `docs/tryst.md`, and its design in
detrytus `docs/superpowers/specs/2026-12-13-native-language-design.md`).
Decided 2026-12-13, it replaces the earlier plan of a compiler for a
subset of Rust.

rustc cannot move into trylobite: it is millions of lines, LLVM is C++
we have no way to build here, and it needs gigabytes. So the compiler
that runs in trylobite was always going to be a new one. The earlier
plan made it a compiler for a written-down subset of Rust, with host
rustc checking the same source in CI. But rustc and LLVM think in
binary: every feature arrives as `i64` limbs, `u8` strings and `usize`
fences, and the migration onto trynum (#210) spends its effort keeping
those faithful. Tryst drops that tax. `Word`, `Tryte` and `Trit` are its
primitives, a two-valued `bool` sits beside the three-valued `Trit`,
strings are trytes, and binary types live only in libraries.

Safety comes with it. rustc cannot read Tryst, so Tryst's compiler does
its own checking: types, exhaustiveness, initialisation, moves and
exclusivity. A reference cannot be stored: a parameter is borrowed,
`inout` or `sink`, and a borrow lives only within its block. So there
are no lifetimes, and the checker stays small enough to self-host. That
answers the old open question: trylobite does get its own borrow
checker, and it is Tryst's.

The compiler is `detrytus tryst`, a Rust program in detrytus
(`rust/tryst/`) on Trice's back end. It becomes the self-hosting
compiler of milestone 4. Its first stage, the core language, is done
(detrytus #168, #169): it compiles trynum's behaviour, all of
`floats.txt` included, and runs it on the emulator.

What follows now:

- **Rust stays until each crate moves.** Code still in Rust keeps to
  [`docs/rust-subset.md`](rust-subset.md), held there by a ratchet
  (`tools/subset.py`), and host rustc keeps checking it in CI. The
  migration onto trynum (#210: #223 programs, #224 kernel) continues: it
  makes the Rust ternary-shaped, which is what porting needs.
- **Porting goes crate by crate, with an aid.** A planned `syn`-based
  translator does the mechanical part of each crate (syntax, `usize` to
  `Word`, `match` arms), and a person does the rest in the same pull
  request. A crate moves when the Tryst stage it needs has landed
  (milestone 4).
- **New tools are written in Tryst** where `tryst/trystd` has what they
  need, and in Rust until then, not in Python, so they can run in the
  guest.

### Which language where

Three tiers, decided 2026-12-06. Code goes in the highest tier that can
do its job.

1. **Tryst, once it can do the job; Rust until then.** Each crate
   moves to Tryst when the stage it needs has landed. Until then Rust,
   for its safety. The servers written in assembly, and `init`,
   went straight to Tryst, with no Rust
   version between (#226; decided 2026-12-23): the file server showed
   that a server can be Tryst, and a Rust port would be written twice.
2. **Trice, where Rust is a poor fit but a compiler still beats hand
   assembly.** Trice computes in words, trytes and trits natively, with
   trit-wise operations, `tex`/`tins`, binary operations and `sys` as
   builtins, and `asm { ... }` for an instruction it lacks. Its compiler
   goes straight to detrytus, with no LLVM and no 32/64 friction. That
   suits the speed leaves the servers call into (`servers/fsd/fs_find.s`
   and `fs_sum.s`) and parts of
   program start-up: code that is assembly today only because Rust was slow
   on the binary path.
3. **Assembly, only where nothing else can work:** trap entry and exit,
   context switches, boot entry, locks, and the boot ROM.

Trice code has none of Rust's checks, so it is held to assembly's
standard: small, listed, and covered by tests. Trice and Tryst share
one calling convention, detrytus `docs/abi.md`. Before the first Trice
leaf that passes words to or from Rust, Rust's side needs settling
(#225): Rust passes a `Word` as an `i64`, two words in two registers,
while a Trice `int` is one word in one register. Today's assembly
leaves avoid that by taking pointers and 32-bit values. A leaf moves on
to Tryst when Tryst can take it.

Trice also helps self-hosting. Its compiler is Rust (detrytus
`rust/tc`), so it can be among the first tools moved into trylobite in
milestone 3, giving trylobite a compiler of its own long before
Tryst's compiler runs there.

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

- The first build of Tryst's compiler, by rustc: it is a Rust program
  until it compiles itself (milestone 4).
- Release images.
- rustc as the safety check in CI, for code still in Rust.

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
   - **The assembler** as a trylobite program (done, `bin/asm`): the
     first real self-hosting. It is detrytus' assembler in Tryst
     (`tryst/asm` there), not its `asm` crate, and assembles itself here.
   - **Replacing running programs.** Installing must replace programs in
     use, fsd included, with running processes keeping their loaded
     image. Check what fsd and the loader do today.
   - The packages built here should match the host's.
4. **Tryst, and its compiler in itself.** The long pole. Each stage of
   the language is proven by porting real trylobite code, and crates
   move as their stage lands (the design's "Staging"). The suite passes
   on what each stage builds, as it does on what rustc builds today.
   1. **The core language** (done, detrytus #168): primitives, structs,
      enums, `match`, modules, `unsafe`, builtins, and the move and
      exclusivity checkers. Proven on trynum's behaviour.
   2. **Generics and traits**, monomorphised; `Option`, `Result`, `?`.
      trystd, tryfs and trynum move. Proven on tryfs: `tryst/tryfs` is
      crates/tryfs in Tryst with its tests carried, and
      `tryst/tryfs/STAGE3.md` lists the tests that wait for stage 3.
   3. **Closures, iterators, `Vec`, `String` and `Box`,** with a heap
      through trystd. The servers and programs move, fsd first: the
      file server is Tryst (`tryst/fsd`), and the Rust one it replaced
      is gone ([fsd in Tryst](decisions/2026-12-22-fsd-in-tryst.md),
      [The Rust fsd removed](decisions/2026-12-22-the-rust-fsd-removed.md)).
      Twelve programs that need no heap went ahead: `echo`, `head`,
      `touch` and `wc`, then `chmod`, `fail`, `hello`, `nologin`,
      `printenv`, `spin`, `uname` and `upper`. With the heap came
      `sort` and `ls`, and `grep`
      ([Programs in Tryst: grep, sort and ls](decisions/2026-12-23-programs-in-tryst-grep-sort-and-ls.md)).
      The other programs are to come. The servers and `init` have:
      the disk, network, pipe and console servers and `init` from their
      assembly (`tryst/diskd`, `tryst/netd`, `tryst/piped`,
      `tryst/consd`, `tryst/init`, #226), and the IP server from its
      Rust, which is gone (`tryst/ipd`, #385).
   4. **Kernel features:** named sections, signed pointers, the
      remaining `detrytus.*` builtins. The kernel moves.
   5. **The compiler in itself.** Tryst's compiler is ported to Tryst
      and compiles itself to a fixed point: stage 2 and stage 3 are
      identical. Then it runs in the guest: the installed compiler
      builds the new one, and the new one builds everything else.

## Open questions

- How much of trystd and trynum becomes Tryst's own standard library.
- When the Trice leaves move to Tryst, and whether Trice is retired
  then.
- The package format, its metadata, and how contract versions are named.
- Which signature scheme packages use, and whether sshd's crypto serves.
- How the boot ROM picks a fallback kernel.
- Whether processes running the same program should share code pages,
  once the measurement says.
