# CONTEXT.md

The decisions behind trylobite and why they were made. Add an entry at
the end when you make one someone might later want to undo.

## Glossary

What each term means here and where it lives. A change that adds a
domain term or changes what one means updates this list.

- **ASID**: a process's address-space number for the TLB, its slot's
  number plus 1; a slot spawned into again starts a new epoch, and each
  hart runs `fence.vm` for it once (AGENTS.md, `resume`).
- **Birth commit, birth**: the commit an extent's first block was written
  in (`EX_BIRTH`). A block added to the extent later keeps it, so it may
  look older than the block, never younger; the freeing rule of the
  snapshot work, which goes by birth, needs that. Mount refuses one
  after the commit that wrote its leaf, or before commit 1
  (`extent_ok`, `crates/tryfs/src/extent.rs`).
- **Block window**: a page of a process's at `V_BLOCK + PAGE * k`, for
  k below `NWIN` (9), made with `SYS_WINDOW`; disk calls copy a block
  into or out of one. The file server keeps its block cache in its
  windows (`tryst/fsd/win.tst`).
- **Calling slots**: a server's `PCB_CALL_LO` to `PCB_CALL_HI`, the
  slots that hold every process waiting in a call to it while
  `PCB_CALLERS` counts any; `call` keeps them and `receive` walks only
  them, the whole table if it finds nobody there
  (`kernel/rust/trykern/src/ipc.rs`). A caller whose process is stopped
  or held is in them and counted, but `receive` does not take its call
  until it goes on (`signal::halted`).
- **Checks build**: the file server built with its debug asserts
  (`FSD_CHECKS=1`, which make and pytest read; `tools/server.py
  --checks`), which every other build leaves out entirely: the checks too
  costly for every call of the shipped server, such as `Fs::settle`'s
  counts of the block sets. A section built so says it on its first line
  (`CHECKS_LINE`); CI's `fsd-checks` job runs the file system's tests on
  it.
- **Child sum**: the sum (`N_SUM`) of an inner node's child, kept in
  the parent's item value beside the child's block (`CH_SUM`,
  `CH_BLOCK`); a read compares the child with it (docs/filesystem.md,
  The tree).
- **Commit**: putting one call's changes on the disk, `Fs::commit`:
  seal the new nodes, flush them, write the superblock in the other
  block, flush again (`crates/tryfs/src/fs.rs`). `SB_SEQ` counts them.
- **Data sum**: the sum of a data block's 6,561 words, every one (a
  node's skips its own `N_SUM`), kept in its extent (`EX_SUMS`), not in
  the block. Checked once each time the block is loaded into a window
  (`Fs::check_data`), and `E_IO` with `fsd: bad sum in block N` when it
  fails. Mounting and `check` do not read data blocks, so do not check
  it (`crates/tryfs/src/data.rs`; the sum itself is `fs_sum` in
  `servers/fsd/fs_sum.s`).
- **Descriptor, handle**: a descriptor is a (server process, handle) pair in a
  process's record, `NDESC` (81) of them, put there only by that server
  (`SYS_GIVE`, or `SYS_RESERVE` then `SYS_FILL`); the handle is the
  server's own number for what it gave (`kernel/rust/trykern/src/desc.rs`).
  Each is open (it names a handle), free, or reserved.
- **Direct map**: every physical page up to `MEM_MAX` mapped at
  physical + `DMAP` in every address space, for the kernel, which
  reaches physical memory through it (`include/layout.s`).
- **Extent cache**: `Fs::ecache`, the last `CACHED` (4) extents
  `bmap_sum` found, each whole, its blocks' sums with it: a block of one
  costs no lookup, read for the first time or again. Forgotten for an
  inode by any change to its extents (`forget_for`), and all of it by an
  abort, a mount or a reset (`forget_cached`).
- **Fallback**: a mount taking the older sound superblock because the
  newest one's tree is damaged (`Fs::mount`).
- **Float**: `trynum::Float`, the machine's own floating point (detrytus
  isa.md 7.11) in one word: 6 trits of exponent, 21 of significand,
  about 9.5 digits, rounding to nearest with ties toward zero, no
  negative zero. Each operation is one instruction on detrytus and an
  exact model on the host (`crates/trynum/src/float_host.rs`), both
  held to `tests/ternary_float.py` through
  `crates/trynum/tests/floats.txt`. trylobite's Rust uses no `f32` or
  `f64`.
- **Fresh block**: one the current call allocated; nothing on the disk
  points to it, so it may change in place and be written early.
  *Freed* blocks are those the call stopped using (`fs.rs`).
- **FS_SPAWNAS, spawnfas**: file-server operation 19, `spawnf` with
  the child's ids: its record is the arguments, their length and a
  run-as record at `SA_RUNAS`, which the server hands the kernel's
  `spawnas` from inside its own buffer; naming any id is root's
  (`Server::spawnfas`, `tryst/fsd/lib.tst`; trystd's
  `process::spawn_file_as`). Prose calls it `spawnfas`, so that
  `spawnas` means the kernel's call.
- **Held block, the hold**: a block freed by the last commit, or used
  by the older superblock's tree alone, kept in use until the next
  commit so that the fallback's tree stays whole; rebuilt at mount
  (`Fs::held`, `hold_older`). Given up by the release commit, a commit
  of nothing that the next changing call writes first (`Fs::settle`)
  when more is held than is free beyond the reserve.
- **Held call**: a call its server has received and not yet answered:
  the caller is `ST_REPLY`, with the server as its `PCB_PEER`. Only the
  server ends it, by its reply, or an end of either; a caught signal
  tells the server (`NOTE_INTR`) rather than cutting the call short
  (`kernel/rust/trykern/src/signal.rs`, `tell_server`).
- **Host tool**: `tools/rust/tryfs`, a host program over the tryfs crate
  that makes and reads disk images, run through `tools/fs.py`.
- **Image**: a program as loaded, in pages from `P_PROG0`; its first
  word (`IMAGE_PAGES`) says how many pages it takes if more than one.
  The file server's is `FS_PAGES`, which `servers/fsd/fsd.s` works out.
- **Inline data, inline file**: a regular file's trytes kept as the
  value of its `[ino, K_INLINE]` item, `⌈size / 3⌉` words, in place of
  extents, while its size is at most `INLINE_MAX` (2,187); covered by
  its leaf's sum. A write past that moves it to block 0 in the same
  transaction, and nothing moves it back (`Fs::write_at`, `Fs::read_at`,
  `crates/tryfs/src/inline.rs`; docs/filesystem.md, Small files).
- **Leaf cursor**: `Fs::cursor`, where the last search in a leaf ended
  (`Fs::find_in`): the leaf's block, the item's position and the tree's
  generation. A search of the same leaf at the same generation starts
  there (`node::find_from`, `fs_find`), and from the first item again if
  the item there is past the key, so the answer is a full walk's. The
  generation is what makes a reused block safe: a changed leaf's block
  is freed and may hold another leaf two commits on. Only a leaf checked
  against its parent's sum is remembered (not a fresh one, nor the root
  a delete gave way to before the commit).
- **Slot array**: fsd's in-memory index of the leaf in one block window,
  the word offset of each item in key order, a tryte each, up to
  `FS_SLOT_CAP` (1,092) items; none on the disk (`servers/fsd/fs_find.s`,
  "Slot arrays for fsd's leaves" below). `fs_find` binary-searches it,
  and walks a leaf of more items.
- **Window residency number**: `Win::id` in fsd's `win.tst`, a number from one
  counter, given to each block put in a block window and kept when `copy_to`
  moves the same leaf to another block; the slot array's record stores the one
  it was built for. Not the tree's generation (the **Leaf cursor** entry), which
  counts changes to the tree and lives in tryfs.
- **LISTED**: the third word of a service's line in `SVC_STATUS`: what
  `/etc/svc.d` says of it as svcd last read the files, `on`, `off`
  (`svc.disabled=1`) or `gone` (no file, but its process is still
  there). It is kept apart from the state, how its process is, so that
  neither hides the other (docs/kernel.md, Services).
- **Listener limit**: the `limit` of `IP_LISTEN`: the most TCP entries
  a listening port may hold at once (its *count*: not free, on that
  `lport`, neither the echo service's nor outgoing), and the number ipd
  keeps for it, *reserved* while the port holds fewer. The limits of all
  listeners together are at most `NTCP - UNRESERVED` (28). A SYN past it
  is dropped (`servers/ipd/src/tcp.rs`, `count`, `reserved`).
- **Live entry**: entry 0 of the root table, kind `RT_LIVE`: the
  filesystem's tree.
- **Lookup, server**: a server is a process that answers others' calls
  and registers a name (`SYS_REGISTER`); a client finds it with
  `SYS_LOOKUP` and checks its protocol version (`names.rs`).
- **Notice**: what `receive` gives from `FROM_KERNEL` instead of a
  call, before any call: `NOTE_INTR`, `NOTE_IRQ`, `NOTE_ALARM`,
  `NOTE_CLOSED`, `NOTE_SIGNAL` and `NOTE_ENDED`, in that order
  (`take_notice`, `kernel/rust/trykern/src/ipc.rs`). A server ignores
  any it does not know.
- **Piece**: what a program prints, written into an `io::Line` by
  `emit` or the `say!` family without `core::fmt`: text, a number, an
  `&io::Error`, or a format value of `io::form` such as `Pad0`
  (`io::Piece`, docs/rust-subset.md, Printing).
- **Process record**: a slot's words, at the `PCB_` offsets in
  `include/layout.s` (`kernel/rust/trykern/src/proc.rs`).
- **Program directory**: a program's directory in `bin/` or `sbin/`,
  named as the program is on the disk, with its main file (`main.rs`, or
  `main.tst`, which wins)
  and its modules in it: `bin/cp/main.rs` is `/bin/cp`
  (`tools/fs.py`, `program_name`).
- **Reserve**: the blocks ordinary allocations leave free,
  `min(RESERVE_BLOCKS, blocks / RESERVE_SHARE)`, which only calls that
  free space and access-time updates may take (`Fs::reserve`,
  `with_reserve`), so that a full disk can still be read and emptied.
- **Reservation (descriptor)**: a descriptor a server has kept, with
  `SYS_RESERVE`, for the one call it holds, to fill with `SYS_FILL` just
  before it replies. It names nothing (its server word stays 0), so no
  call, close, copy, child or `give` reaches it, and `dup2` onto it is
  `E_BUSY`; it is free again when that call ends unfilled. Not the
  filesystem's block *reserve* above (`desc.rs`, `Held`).
- **Ring (TCP)**: one of a connection's two buffers in the IP server,
  `TBUF` (four pages, 78,732 octets) on its heap, whose octets start at
  `tstart` or `rstart` and run on past the end to its start; `Tcb::tx`
  and `Tcb::rx` give where some are as at most two pieces
  (`servers/ipd/src/tcp.rs`, `ring`). An entry's pair is taken the
  first time it is used and kept for its next connection.
- **Rogue**: a service whose process is running or stopping while its
  LISTED is not `on`, as in rcctl. `svctl` derives it from the two words
  of the status; svcd has no state of that name. `svctl disable` makes
  one of a running service, and a restart of one starts it again.
- **Root table**: the trees a filesystem holds, `ROOT_MAX` entries of
  `RT_WORDS` words from `SB_TABLE` in each superblock; entries never
  move (docs/filesystem.md, The superblocks).
- **Run-as record**: the `RA_` record `spawnas` reads at `a5`, `RUNAS`
  trytes in the caller's memory: `RA_UID` and `RA_GID`, the user and
  group the child runs as, effective and saved, then `RA_RUID` and
  `RA_RGID`, its real ones, each `KEEP_ID` to leave the parent's
  (`include/layout.s`; `RunAs` in `cred.rs`).
- **Run-as user**: the ids a child starts as in place of its parent's,
  set by `run_as` (`cred.rs`) for a caller whose effective user is root:
  `spawnw` names the user, effective and saved, in `a5`; `spawnas` names
  the group and the real ids as well, in a run-as record. The file
  server applies a setuid or setgid bit this way, always with `spawnas`,
  and the ids a root client names with `FS_SPAWNAS`.
- **Sealing**: filling in a node's `N_SEQ` and `N_SUM` before it is
  written (`node::seal`); the commit seals new nodes children first, so
  each parent can record its child sums (`Fs::seal_tree`).
- **Service, service file**: a daemon `svcd` starts, from the file of
  its name in `/etc/svc.d` (shipped in `/usr/share/svc`, off):
  `key=value` lines, the `svc.` keys svcd's and the rest the service's
  environment. The file must be root's, in the service user's group,
  mode 640 or less (docs/kernel.md, Services).
- **Service user**: the user a service runs as, `svc.user` or `_NAME`
  (`_dhcp`, `_httpd`): a group of its own, a locked password,
  `/sbin/nologin`, and the home `/var/empty`, which does not exist
  (`etc/passwd`).
- **Setgid directory**: a directory with `MODE_SETGID`: what is made in
  it takes its group, not the caller's, and a directory made in it is
  setgid too (`Server::make`). Its owner may set the bit whatever its
  groups, where a file's owner must be in the file's group
  (`Who::keeps_setgid`), and `tar x` keeps a setgid bit a directory
  inherited when it restores the archived mode.
- **Slot**: an entry of the kernel's process table, `NPROC` (243) of
  them; its index is the process id. A thread is a slot whose
  `PCB_SPACE` names another's address space.
- **spawnas**: `SYS_SPAWNAS` (65), `spawnw` with the child's ids in a
  run-as record, since `spawnw` has no register left for a group
  (`rk_sys_spawnas` in `kernel/rust/trykern/src/mm.rs`).
- **Stopped**: a service state: its process ended after `SVC_STOP`, and
  svcd does not start it again until `SVC_START` or the next boot.
  `svctl ls stopped` lists it with the ones that are done.
- **Superblocks**: blocks 0 and 1 (`FS_SUPERS`), written in turn by a
  commit's parity; each holds the root table, the counts and, on a disk
  the kernel boots from, the boot record (docs/filesystem.md).
- **svc**: the server name `sbin/svcd` registers (protocol
  `SVC_PROTOCOL`), the 8th of the kernel's 9: `SVC_STATUS` for anyone,
  `SVC_START`, `SVC_STOP`, `SVC_RESTART`, `SVC_RELOAD` and `SVC_REREAD`
  for root (docs/kernel.md, Services).
- **svcd**: `sbin/svcd/main.rs`, the supervisor `/etc/init` starts as root.
  It starts each service with all its user's ids through `FS_SPAWNAS`,
  changing only its own environment and supplementary groups around the
  call, so that no service may signal it, and starts again one that
  faults, `RETRIES` (3) times at most (docs/kernel.md, Services).
- **svctl**: `sbin/svctl/main.rs`, which lists the services and asks svcd to
  start, stop, restart and reload them, and edits the files of
  `/etc/svc.d` as root (`enable`, `disable`, `set`, `get`), rcctl's verbs
  over this machine's files.
- **Time, length**: a time is a point on the clock, which counts in 54
  trits: two words, low and high (`timeh` × 3^27 + `time`), compared
  high word first (`word::Time`). Every deadline and every time a call
  takes is one. A length is a difference of two times, which may stay
  one word where the machine's `sub` wraps it: the ticks a process ran
  (2026-12-04, Times are two words).
- **Torn write**: a block write cut part way by a power failure, its
  first words new and the rest as before (`MemStore`'s power cut,
  `crates/tryfs/src/power.rs`).
- **Transaction**: every file-server call that changes the disk, ended
  by a commit or an abort (`Fs::abort`), so the disk holds the tree as
  the last commit left it.
- **trystd**: the system library every Rust program depends on, with
  std's names over the kernel's calls (`crates/trystd`); and its part
  so far in Tryst, for the Tryst programs (`tryst/trystd`).
- **tryfs**: the filesystem format as one `no_std` crate, shared by the
  host tool and fsck (`crates/tryfs`), and its port to Tryst, which the
  file server runs (`tryst/tryfs`), kept in step by hand.
- **trysvc**: the service-file reader as one `no_std` crate,
  `crates/trysvc`, shared by svcd and svctl so that what one starts and
  the other reports cannot disagree about a file (`parse`, `valid_name`,
  `GRACE`, and `set` and `unset` for svctl's edits).
- **trynum**: the ternary number types as one `no_std` crate,
  `crates/trynum`: `Trit`, `Tryte`, `Word` and `DWord` for ordinary
  values, `B32` and `B64` for binary algorithms (docs/rust-subset.md,
  the integer rule), and `Float`. On detrytus `Word`'s operations are the machine's
  builtins; only its `sys.rs` knows the target.
- **trysys**: the system calls of trylobite's Rust as one `no_std`
  crate, `crates/trysys`, over trynum's `Word` and the entry
  `syscall` in `lib/rust-sys.s`: a call's number and arguments go as
  six whole words at `tp`, and a0 to a5 come back there (#241). The
  Rust fsd made its calls through it first; trystd and ipd do.
- **Twin, `_w` form**: the ternary-typed form of a library function,
  field accessor or constant whose old form has a binary integer in it
  (`process::id_w` beside `process::id`). Both have their own bodies
  until #223 moves the programs, deletes the old form and renames the
  twin back (2026-12-09, below).
- **Umask**: a process's file creation mask, kept by the file server per
  process (`FS_UMASK`), `UMASK_DEFAULT` (0o022) when it has none.
- **`/usr/share/svc`**: the service files that ship, root's, mode 644,
  each with `svc.disabled=1`. svcd does not read it; the build's
  `ENABLED` and `svctl enable` copy a file from it into `/etc/svc.d`
  without that line.
- **vhost**: one site of `httpd`: the names (`vhost.LABEL.name`, split at
  spaces) a request's `Host` may carry, and the root it is served from
  (`vhost.LABEL.wwwroot`). A host no vhost names gets the default root
  (docs/kernel.md, Services).
- **Window scale**: RFC 7323's shift of a TCP window field, set by an
  option in both SYNs or not at all: the IP server's own is `WSCALE` (2),
  the other end's what its SYN said, at most 14 (`snd_shift`,
  `rcv_shift` in `servers/ipd/src/tcp.rs`). A SYN's own window is never
  scaled.
- **wwwroot**: a directory `httpd` serves a site from: the default
  site's (`wwwroot=`, `/var/www` if not given) or a vhost's. `tools/fs.py
  www` puts the repository's `var/www` in `/var/www`.

---

### 2026-11-18 · A separate repository, with detrytus pinned

The kernel lives apart from the machine so each can move at its own
pace. detrytus is a git dependency pinned in `uv.lock`, so a detrytus
change never breaks the kernel until the pin is moved on purpose.

### 2026-11-18 · The kernel lives in negative addresses, entered translated

Following the detrytus convention, the kernel runs in negative virtual
addresses (`physical - 4 pages`) and user programs in positive ones,
with page 0 unmapped. The firmware runs untranslated in ring +1, so it
sets `ptbr` before its `tret` and the kernel's first instruction already
runs through the page table. No identity mapping is needed for the
switch, which an identity map would otherwise force into the kernel's
address range.

### 2026-11-18 · Page tables built at assembly time, for now

Milestone 1 has a fixed set of processes, so their page tables are
assembled as data (`kernel/pagetables.s`). Superseded in milestone 2:
only the boot address space is assembled now; processes get their
tables at run time.

### 2026-11-18 · Process records and the zero-sscratch convention

Each process has a record holding its registers (register `r` at
`3 * (r + 13)`), pc, `ptbr`, state and mailbox. While a process runs,
`sscratch` holds its record; in the kernel it holds 0. A trap swaps `sp`
with `sscratch`, so it gets the record to save into, or 0 for a trap
inside the kernel, which panics. The kernel is not preemptible: traps
leave interrupts off in ring 0, and there is one kernel stack.

### 2026-11-18 · Messages: one slot per process, non-blocking send

`send` places a value in the receiver's one-slot mailbox, or hands it
straight to a receiver already blocked in `recv`. A full mailbox makes
`send` return −1 rather than block the sender, which kept the kernel's
first scheduler simple; the sender yields and retries. `recv` blocks. If
every live process is blocked in `recv`, the kernel reports deadlock and
powers off with exit code 1.

### 2026-11-18 · `puts` exists because preemption splits `putc` output

With one system call per character, a timer interrupt mid-line
interleaves two processes' output character by character. `puts` prints
a whole string in one call. It reads user memory with `SUA` on, and only
after checking the address lies in the caller's page, so a process can
neither make the kernel print kernel memory nor make it fault.

### 2026-11-18 · Every exception goes to the kernel

The firmware delegates causes +1 to +9. Anything that still reaches ring
+1 powers the machine off with the cause as the exit code, so a missing
delegation cannot pass silently.

### 2026-11-19 · Labels are virtual, through section run addresses

The kernel used to be assembled at physical addresses, so its labels
were physical: code reached its own data pc-relatively, the firmware
entered it with `kentry - KOFF`, and the debugger could not name kernel
addresses. detrytus now lets a section load at one address and run at
another (sgaduuw/detrytus#7), so the kernel and user sections carry
their virtual run addresses and every label is what the code sees. The
same change brought `.words`, which replaced a `+1` adjustment that the
process table needed because `.zero` starts one tryte below a word's
centre.

### 2026-11-19 · Three regions, so address spaces share almost everything

Every address space has a direct map of physical memory (mid entry −1,
one superpage), the kernel (mid entry 0, a leaf table shared by all),
and the process (mid entry +1). Moving user programs to their own
mid-level region, at 3¹⁷, is what lets the kernel's leaf table be shared
instead of copied: a new address space differs from the boot one only in
its root, its mid table's entry +1, and the leaf table under it. A
process costs four pages.

### 2026-11-19 · The page allocator is a free list in the free pages

Each free page's centre word holds the next free page's number, reached
through the direct map; page 0, the boot page, means "none". A count of
free pages lets `spawn` check it has all four before taking any, so it
never has to undo a half-built process. Tables are zeroed when allocated;
the process's own page is not, since the program copy overwrites it.

Freeing a page writes its centre word, which in a root table is entry 0.
The first version freed a process's pages while still running on its
address space, corrupting the live table; `release` now switches to the
boot address space first.

### 2026-11-19 · spawn copies program images loaded at boot

There is no file system, so programs are images the loader places in
fixed physical pages. `spawn(n)` copies image `n` into a fresh page, so
the same program can run several times, each copy with its own data. The
kernel starts only program 0, `init`, which starts the rest.

### 2026-11-19 · Process numbers are handed out round-robin

`spawn` searches for a free slot starting after the last one it used.
Taking the lowest free slot reused a number at once: a spawn is slow
enough that a child could exit before its parent's next spawn, which
then got the same number, so a message meant for the old process could
reach the new one. A process's ASID is its number plus 1, and spawning
into a slot runs `fence.vm` for that ASID; the emulator's never-evicting
TLB makes a missing fence visible at once, and a test checks it.

### 2026-11-19 · RAM size is a build parameter

The kernel cannot probe how much memory the machine has, so each build
states it (`.equ RAM_PAGES, 40` in `demo.s`) and the emulator must be
run with at least that many pages. Tests use small values to exhaust
memory on purpose.

### 2026-11-19 · Paging makes the emulator slow; noted for detrytus

With translation on, detrytus runs about 100,000 instructions a second
against about 600,000 without (measured on `demo.s`: 293,517 steps in
3.1 s). Every access rebuilds a `Ptbr` object and rechecks the leaf's
permission trits. A spawn costs 92,499 instructions (measured: the
difference between an init that spawns once and one that spawns twice),
mostly zeroing three tables and copying a page, so the test suite takes
about a minute. A
faster translation path in detrytus is the fix, rather than fewer tests.

### 2026-11-19 · The detrytus speed-up arrived

sgaduuw/detrytus#8 made translation about 2.5 times faster. With the pin
moved to it, the 21 tests take 23.1 s instead of about 60 s (measured on
the same machine). A Rust emulator core is planned in detrytus for the
next big step.

### 2026-11-19 · Tests run on detrytus' Rust core too

detrytus now has a Rust core, reached from Python through an optional
package (`detrytus-rs`). The test helper builds machines with
`detrytus.machine.create`, so `DETRYTUS_BACKEND=rust` runs the suite on
it: 21 tests in 1.5 s against 17.3 s on the Python core (measured on
the same machine). `tools/install-rust-backend` installs the package at
the detrytus commit `uv.lock` pins, so the two cores never come from
different versions. CI runs the tests on both cores; the Python job
stays, as detrytus' reference.

### 2026-11-20 · The tests drive the detrytus binary

detrytus is retiring its Python tools (its rust-plan, phase 6), so the
tests no longer import a Python package. They stay in Python and pytest,
as the owner preferred, but call the `detrytus` command: `asm -` with
the source on stdin builds a kernel (the image's labels and symbols are
read from its metadata), `run --stats` runs it (the exit code is read
from the stats line, since the process status is only its low byte),
and the one test that inspects memory afterwards runs a `debug` script
using `xp`, which reads physical memory untranslated. The binary is
installed with `cargo install` at the commit `detrytus.rev` pins,
replacing the `uv.lock` pin. The 21 tests take about 2 seconds,
against about 17 on detrytus' Python core.


### 2026-11-20 · Several harts, under one kernel lock

detrytus gained several harts (its isa.md 5.6), so the kernel runs on up
to nine, harts −4 to +4: enough for a triad or the middle nine, with
per-hart tables of fixed size. Hart 0 boots and starts the others
through the hart controller; each enters the firmware like hart 0, with
the kernel entry in `a0`, and the firmware passes the hart's number in
`a1`, because `hartid` is a ring +1 CSR. The kernel keeps it in `tp`,
and in the process record while a process runs, so a trap can reload it.

- **One lock for the whole kernel.** Taken after a trap has saved the
  process's registers, given back just before `resume` restores them.
  The kernel is small and its paths are short, so this costs little and
  makes every structure safe at once; finer locks can come if a
  measurement asks for them. It also keeps a `puts` line whole. With the
  lock held whenever the kernel stack is used, one stack serves every
  hart.
- **`ST_RUNNING`.** A process on a hart is no longer marked ready, so
  two harts cannot pick it. Preemption and `yield` turn it back to ready.
- **Idle harts wait on their mailbox.** A hart with nothing to run, while
  something runs elsewhere, marks itself idle, gives the lock back and
  waits in `wfi` with only the doorbell enabled. `spawn` and a `send`
  that wakes a receiver ring one idle hart's doorbell. The doorbell stays
  rung while a word waits, so a wake-up just before the `wfi` is not
  lost; the woken hart empties its mailbox under the lock. The firmware
  delegates the doorbell to ring 0 (`ideleg`). Deadlock is now "every
  live process waits and none runs anywhere"; "all exited" is unchanged.
- **Reused ASIDs are flushed lazily.** A `fence.vm` in `spawn` only
  cleared the spawning hart's TLB, and another hart may have run the
  slot's last tenant. Rather than interrupting every hart, each slot
  counts its tenants (an epoch), and a hart flushes the ASID in `resume`
  when it first runs a slot in a new epoch. Stale entries for an ASID
  can only matter once that ASID runs again, and the kernel's own
  mappings never change, so this is enough.
- **`SYS_HART`** returns the running hart's number: useful to programs,
  and how the tests show work really ran on several harts.

The cost on one hart: each trap now takes and gives the lock and checks
the slot's epoch, so the demo runs about 5% more kernel instructions.
The tests run every case on one hart and on three.

### 2026-11-20 · kernel.s moved to include/, and says how to build it

Running `kernel.s` on its own failed with "undefined symbol
'RAM_PAGES'" from deep inside `kernel/mm.s`, which reads as a bug rather
than "this is not the file to run". It now lives at `include/kernel.s`,
beside the other files meant only to be included, and its first line
uses `RAM_PAGES` with a comment saying what to run instead: the
assembler prints the failing line, comment and all. A real `.error`
directive would need a detrytus assembler change; this needs none.

### 2026-11-21 · Hot-plug: hart 0 hears it, a leaving hart stops itself

The hart controller announces a hart added or asked to go with an
external interrupt on its event hart, hart 0 by default. Hart 0 suits
the job: the platform never removes it, so the events always have
somewhere to go. The firmware delegates the external interrupt to ring
0 as well as the doorbell, and hart 0 enables it while running and
while idle; idle, it takes the events as soon as it wakes.

- **Added:** a hart in the middle nine is started as at boot. Others
  stay stopped, as at boot.
- **Asked to go:** hart 0 marks it leaving and rings its doorbell if it
  waits for work. The hart checks the mark at `pick`, the one point where
  it holds no process (whatever it ran is already back in the table as
  ready, waiting or exited), wakes another hart for any work it left,
  gives the lock up and stops itself; the platform then removes it. A
  running hart reaches `pick` within a timer slice.
- **Starting clears the mark.** A hart added and asked to go before hart
  0 sees either event is gone by then, but would keep the mark; plugged
  in again, it would leave at once.
- The kernel prints `trylobite: hart N joined` and `... left`, so a run
  shows what the platform did and the tests can check it.

The tests schedule events with `--plug` and `--unplug` at times after
the kernel has booted (user code starts at about time 93000).

### 2026-11-21 · Lock waiters sleep in `wrs`, and CSR writes from zero

`klock_take` waits with `lr` and `wrs` (detrytus 81b2b5a) instead of
spinning on `amoswap`: a hart that finds the lock held sleeps until the
holder's release breaks its reservation, then takes it with `sc.aq`. It
clears `sie` while waiting, because a pending enabled interrupt ends a
`wrs` at once, and a hart entering on a timer trap has its timer pending
until `on_timer` moves `stimecmp`, under the lock; an idle hart coming
back from `wfi` has its doorbell pending until it empties its mailbox,
also under the lock. With the demo's workload on three harts the kernel
runs 594,000 instructions instead of 677,000; the lock itself 18,000
instead of 106,000. On one hart the longer lock costs under 2%. Steps
barely change: the machine counts rounds, and a sleeping hart still sits
through them.

Getting there found a mistake older than the lock. `csrw X, zero` reads
X and writes nothing, since a CSR instruction whose source is `r0` only
reads. Trap entry meant to zero `sscratch` that way, so in the kernel it
still held the user's stack pointer, and a trap inside the kernel would
have saved registers there instead of reaching `kpanic`. `puts` meant to
turn SUA off the same way (harmless: `resume` rewrites `ststatus`). Each
now writes from a register holding 0, and AGENTS.md says so.

### 2026-11-21 · getc, and failures that are negative by name

Milestone 3 is a shell, and a shell reads what is typed. `getc` (9)
returns the next code point from the console, which detrytus now feeds
from `run --input FILE` (pin 3aa4f85).

- **Negative means no character.** A code point is never negative, so
  the sign alone tells a character from none, and one `br3` separates
  none, NUL and a character. The owner asked whether returning −1 would
  confuse anyone on a machine where −1 is as ordinary a value as 0 or
  1: it would, as a magic number. So the rule is the sign, and the value
  has a name, `GETC_NONE`. The kernel returns that name rather than
  whatever negative value the device used.
- **It does not wait.** Nothing tells the kernel that input arrived, so
  a blocking `getc` would have to poll the console on every timer tick,
  and deadlock detection would need to know about it. With all input
  fed up front, none now means none ever. A blocking `getc` can come
  with a console interrupt from detrytus, and may then add a second
  negative value for "would block".
- **Every error code has a name.** The kernel wrote failures as bare
  literals, and −1 meant three things: no such call, mailbox full, no
  free slot. They are now `E_NOCALL`, `E_FULL`, `E_NOSLOT` and so on in
  `include/layout.s`, with the same values, so nothing a program sees
  changes. The rule, in AGENTS.md: a result that is a status or never
  negative reports failure as a negative name; a result that can be any
  word (`recv`, and soon `wait`'s exit code) carries no failure in it.

### 2026-11-21 · wait, and exit codes that outlive their process

A shell runs a program and then needs to know how it went, so `wait`
(10) blocks until a given child has ended and says how.

- **Two results.** An exit code can be any word, negative ones included
  (the tests exit with −1), so it cannot share a register with "not
  your child". `wait` returns the status in `a0`, as every call does,
  and the code in `a1`. The status is three-way: negative a failure
  (`E_NOCHILD`), 0 the child exited (`a1` its code), +1 it faulted (`a1`
  the trap cause). One `br3` takes it apart.
- **Zombies.** A process's pages go back the moment it ends, as before,
  but its record stays as `ST_ZOMBIE`, holding how it ended in its saved
  `a0` and `a1`, the very registers its parent's `wait` returns. Those
  were dead anyway, so the record needed only one new field,
  `PCB_PARENT`.
- **Orphans go at once.** A parent that ends unlinks its children and
  frees those already ended, since nobody can wait for them now. `init`
  has no parent. This keeps the demo, whose `init` leaves right after
  spawning, exactly as it was.
- **The cost:** a program that spawns in a loop must now wait for its
  children, or a slot is lost with each one. Two tests spawned until a
  slot came round again; they now wait, which is also what their
  comments said they meant ("let this B finish, freeing its slot").
- **Deadlock detection is unchanged.** The plan was to count `ST_WAIT`
  beside `ST_RECV`, but it adds nothing: a wait only blocks on a live
  child, and a chain of waits ends in a process that is running, ready
  or in `recv`. So when nothing can run, someone is in `recv`, and the
  existing check finds it. A test covers a parent waiting on a child
  stuck in `recv`.

### 2026-11-21 · A shell, in a build of its own

Milestone 3's goal: a person types at trylobite. `shell.s` builds the
kernel with `sh` as program 0. It reads a line with `getc`, echoing it,
runs the program the first word names, `wait`s for it, and reports a
nonzero exit code or a fault. It stops at the end of input, so a
session is a file fed with `detrytus run --input`, the same every run.

- **A build of its own.** `demo.s` stays as it was, the multi-hart
  showcase the README describes; the owner chose that over making
  `init` start the shell everywhere. `pingpong` is the demo's `init`
  as a program the shell runs, except that it waits for ping and pong,
  so the prompt comes back once they are done.
- **`NPROG` belongs to the build**, like `RAM_PAGES`: the shell needs
  six programs and the demo three, and fixing six for both would take
  three pages from the demo's free memory for nothing. The kernel finds
  image `n` at page `P_PROG0 + n`, so the table of image pages went.
- **Names are looked up in `sh` itself**, in a table of name and program
  number. `spawn` takes a number, and there is no file system to look a
  name up in.
- **No arguments yet.** Only the first word counts. Passing the rest
  needs `spawn` to copy a string into the child's page.
- **Backspace and delete erase**, echoed as back, blank, back. The
  assembler has no `\b` escape and turns one into a plain `b` without a
  word, so the rubout string is written with `.tryte`; detrytus should
  refuse escapes it does not know.
- **Not tested:** the shell's report of a faulting program, since none
  of the six programs faults. The kernel side, `wait` returning
  `WAIT_FAULTED`, has its own test.

### 2026-11-21 · getc waits for input

detrytus now has an interrupt controller and tells "nothing yet"
(`CONSOLE_EMPTY`) from "nothing ever" (`CONSOLE_CLOSED`), the two things
the first `getc` lacked (see above). `getc` now sleeps on the first and
returns `GETC_NONE` only on the second.

- **A reader blocks as `ST_GETC`** and the console source is enabled; it
  is level-triggered, so input that came in between is not lost. The
  source is masked again once nobody waits, so a closed console (which
  stays pending) does not interrupt for ever.
- **Hart 0 serves every device source**, as it serves hot-plug events:
  the controller routes to hart 0 at reset, and hart 0 already takes the
  external interrupt, in user mode (`on_external`) and in `idle`. One
  place to look, and no routing to change when harts come and go.
- **On an interrupt, the reader goes to the ready queue** and the
  interrupted process carries on, as for hot-plug events. Each waiting
  reader gets one code point, in table order; once the console is
  closed, all of them get `GETC_NONE`.
- **Waiting readers are not a deadlock**, and not "all exited": while one
  waits, a hart with nothing to run idles for an interrupt. Under `run`
  this never happens, since the console is closed behind the input.
- **Tested in the debugger**, which keeps the console open: a session
  steps until the program waits, types with `input`, and ends with `eof`.
  `Run.words` reruns in the debugger, so it closes the console first, as
  `run` does.

### 2026-11-21 · A disk driver with a block window per process

detrytus's block device moves whole pages; a process has one page, which
holds its code and stack. The owner chose a **block window**: a second
page per process, at `V_BLOCK` (leaf entry +1, just above its own), made
on its first `bread` or `bwrite` and freed when it ends.

- **DMA straight into the process**, with no kernel copy: the window's
  physical page is the command's one list entry. Rejected: byte ranges
  copied through a kernel buffer (a copy on every call), and a
  kernel-only driver until the file system (nothing to test it with).
- **One command at a time.** A process asking while another's command is
  in flight sleeps as `ST_DISK` with its request in its saved a1 and a2;
  when a command finishes, `disk_irq` starts the next waiting one in table
  order after it, so nobody waits for ever. A single list word in kernel
  data serves every command.
- **Checked before the disk sees it.** A block outside the disk, or no
  disk at all, is `E_NOBLOCK` at once; `E_IO` stays for a command the
  device refuses anyway, which the checks make unreachable today.
- **One block per call for now.** The device can move a run of blocks in
  one command; calls for runs can come with a file system that wants
  them, along with a window that can hold more than one block.
- **`puts` reaches the window**, once there is one, so a program can
  print what it read.

### 2026-11-21 · kernel.s checks what it needs with `.assert`

detrytus gained `.assert E, "MESSAGE"` with `defined(NAME)`, so
`include/kernel.s` now says in its own words that it is included by a
build rather than run, instead of relying on the first undefined symbol
and the comment beside it. It also checks that `NPROG` is 1 to 6.

### 2026-11-21 · The kernel and programs are built with bundles

detrytus (ISA 0.10) runs compressed bundles and its assembler pairs
neighbouring instructions under `.compress`. Every code file now turns
it on; data and page tables stay out. Code in `shell.s` went from 1,261
words to 977 (22% smaller; the image from 1,598 words to 1,314), a
little better than the 21% detrytus' `asm --mix` had estimated.

The one kernel change it needed: a system call returned to `stpc + 3`,
which is wrong when the `sys` sits in a bundle, so it returns to
`stval`, which `sys` now sets to the instruction after it. One test
looked for the letter c in a debugger session to find echoed input;
the debugger's lines now show `c.` instructions, so it looks for a line
that starts with c.

### 2026-11-21 · Globals through gp

detrytus (ISA 0.11) gave `gp` a meaning: set once, then `la` is one
`addi` from it and a global is one `lw` or `sw`, each fitting a slot
(`c.lagp`, `c.lwgp`, `c.swgp`) within 363 trytes. Code in `shell.s`
went from 977 words to 880 (10% smaller).

The kernel points `gp` at `kgp`, 363 trytes above its first global,
and keeps its small globals ahead of the process table so that all of
them and the table's start are in a slot's reach; an `.assert` in
`kernel/data.s` holds the table there. `ktrap` saves the process's `gp`
before loading the kernel's, as it already saved the register.

A process starts with `gp` at `USER_GP` (its page's centre, where its
code begins), set by `spawn` in its saved registers, rather than each
program setting it: a program with one `la` would spend two words to
save one. Programs only say `.gp USER_GP`. The address-then-access
pairs on kernel globals became `lw rd, name` / `sw rs, name`, except
where the address is used again (the disk command's list, whose
physical address is computed from it).

### 2026-11-21 · A bootstrap filesystem: a FAT in block 0, in user space

The shell should list, read and write files on the disk. Three places
for the code were weighed: the kernel (open, read, write as system
calls), a file-server process, and the programs themselves over `bread`
and `bwrite`. The driver runs one command per call and cannot pause a
system call halfway through a multi-block operation, and messages are
one word with no sender, so the first two each need kernel work before
any filesystem. The programs' own code needs none, so that comes first.

The layout is the simplest that lets files grow: block 0 holds a
header, a flat directory of 64 entries and a FAT, one word per block,
chaining each file's blocks and marking free ones (docs/filesystem.md).
One block per file was simpler but capped a file at 19,683 trytes;
inodes and directories as files bring subdirectories at several times
the code. The owner chose to start simple and move to a POSIX-shaped
filesystem later, so this format is expected to be replaced, not
extended.

`tools/fs.py` builds and reads images on the host. It reads the format's
numbers from `include/layout.s`, and a test checks it agrees with the
assembler about each of them.

### 2026-11-21 · Ctrl-C and kill, rather than pre-emption

The owner asked for pre-emptive scheduling so that a runaway process
cannot freeze the others. The kernel had it already (`on_timer`, and a
test with a spinner that never makes a system call), so what a runaway
still froze was the shell, waiting for it with no way to end it. The
owner picked Ctrl-C from a short list (with fairer scheduling and
stopping there).

- **A killed process ends the next time the kernel would run it**:
  `kill_pid` sets `PCB_KILLED`, and `ktrap` and `resume` end a marked
  process (`on_kill`, then `release` as for a fault). A process running
  on another hart cannot be freed under it, and a timer slice bounds
  the wait. One blocked in `recv`, `wait` or `getc` is made ready so it
  gets there; one in the disk queue keeps its place, since the disk may
  be writing its block window. `wait` reports `WAIT_KILLED`.
- **Only a parent can kill**, the same rule as `wait`: no permissions
  exist yet, and a child is what a parent can name.
- **The console has a foreground process**, set by `foreground`, a
  child of the caller; the kernel clears it when that process ends. An
  ended child is not accepted: its number may come back as another
  process's before the foreground is cleared.
- **Input goes through a kernel buffer**, because the shell is in
  `wait`, not `getc`, while its program runs, and someone must read the
  console to see a Ctrl-C. The kernel reads only while there is a
  foreground process (all of it, looking for Ctrl-C) or readers wait (no
  more than they need). Reading eagerly would pull input queued with
  `--input` into the buffer before the program it was typed for starts,
  and a Ctrl-C with it.
- **Ctrl-C flushes what came before it**, as a terminal does, and is an
  ordinary code point with no foreground process: the shell uses that at
  its prompt to drop a line.

### 2026-11-21 · A timer slice starts when a process is resumed

`on_timer` used to be the only place that armed the next slice, so the
kernel's time between that interrupt and the next `resume` (other
processes' system calls on the same hart) came out of the next
process's slice. With a busy neighbour making a system call after every
step, a process could be resumed with its slice already over, take the
timer at once and never advance. `resume` now gives every process a
whole `QUANTUM` from the moment it runs.

### 2026-11-21 · Programs from files: spawnw and a magic word

The owner chose running programs from disk next, so that programs need
not all be built into the kernel image. The filesystem lives in user
space (the shell), so the kernel should not have to read it.

- **spawnw starts the block window.** A program finds the file, reads
  its first block into its window and calls `spawnw` (15), which copies
  the image into a fresh page. The kernel learns nothing about the FAT
  or the directory, which are expected to be replaced; the cost is one
  `bread` the caller does itself. Rejected: an `exec NAME` call that
  reads the filesystem in the kernel.
- **No relocation.** Every process runs from `V_USER`, so a program is
  assembled to run there, exactly like a built-in one, and its image is
  copied as it is. A relocatable format pays off only once programs
  load at different addresses. The image is limited to what fits from
  `V_USER` to the top of the page, `EXEC_MAX` trytes with its stack,
  the room a built-in program has too, so a program file is one block.
- **A magic word, checked by the kernel.** A program file starts with
  `EXEC_MAGIC`, whose first tryte is negative, which no text file's
  first tryte can be. Running a text file, or calling with no window,
  then fails with `E_NOPROG` instead of faulting in the new process. The
  word lives only in the file: images in memory are unchanged.
- **The rest of the page is cleared.** A built-in image is copied as a
  whole page; a program file brings only the upper half, so the lower
  half is zeroed rather than left with an old tenant's data.
- **`P_FREE` moved to `include/kernel.s`.** It needs `NPROG`, which only
  a kernel build defines, and `include/layout.s` must assemble on its
  own for a program built for the disk.

### 2026-11-21 · The shell runs files, and most programs moved to the disk

With `spawnw` in place, `sh` looks a word up on the disk once it is
neither a built-in nor in its table of image programs, and runs the
program file of that name. Unix shells find programs by searching for
a file too; an explicit `exec NAME` built-in was the alternative, but
typing the name is what a shell user expects.

- **hello, fail and spin moved to `bin/`**, as programs for the disk.
  Keeping them in the image as well would have meant two copies of
  each; the point of the change is that a program need not be built
  into the kernel. pingpong stays, since it spawns ping and pong by
  program number, and those can only be image programs. The shell build
  went from 7 programs to 4, which frees three pages.
- **The shell needs a disk to run them**: `tools/fs.py new disk.img 20
  bin/*.s`, which assembles each `.s` with `detrytus`. The tests build
  such a disk (`tests/kernel.py: bin_disk`).
- **Not a program, or not there.** No filesystem or no such file reads
  as `sh: no such program`, as before; a text or empty file is `sh: not
  a program`, from `spawnw`'s `E_NOPROG` (an empty file has no block to
  read, so the shell says so itself).

### 2026-11-22 · A POSIX-shaped filesystem, read in the kernel

The owner asked to move from the bootstrap filesystem to a POSIX-shaped
one: descriptors, paths, nested directories. Full POSIX is not the aim
(there is no C compiler to need it), but the shape is. Three places for
the code were weighed again: the kernel, a file-server process, and a
library in each program. The kernel was the recommendation, and is
what this change builds.

- **System calls that run again**, rather than a driver that can pause.
  The obstacle the bootstrap ran into was that a system call cannot
  wait halfway: one kernel stack, one disk command per call. So a file
  call reads blocks through a cache (`kernel/cache.s`), and a miss
  starts the read, sleeps the caller and abandons the call; once the
  block is in, `resume` runs the whole call again (`PCB_RETRY`), finding
  it and the earlier blocks in the cache. The price is a rule: a file
  call changes nothing before its last block read. Nothing in this
  first step writes, so the rule costs nothing yet; a call that writes
  will gather its blocks first and change them all at once, under the
  kernel lock, which also makes each change atomic.
- **Rejected: a file server.** It is the microkernel's way, but needed
  new IPC first (messages are one word with no sender), copying between
  address spaces, a way to hear that a client died, and the whole
  filesystem in one page beside its tables. **Rejected: a library** in
  each program: descriptors no other process could share or inherit,
  nothing stopping two writers, and its code in every program's page.
- **The cache is up to 8 pages, taken when first needed**, so a build
  that never touches files loses no memory, and tests that use up
  memory on purpose see no change. A call needs every block it touches
  in the cache at once, which bounds a path to `PATH_DEPTH` (6) names
  and a directory to one block for now. A call never evicts a block it
  used itself (`PCB_BSTART`): with too little memory it fails with
  `E_NOMEM` rather than evicting and refilling for ever, which the
  first version did. Two processes could still keep evicting each
  other's blocks with a tiny cache; with 8 pages and 6 processes that
  needs paths far deeper than anything uses.
- **Layout**: block 0 a header and a map of free blocks, one tryte per
  block (simplest to address); block 1 729 inodes of nine words (type,
  links, size, 5 direct blocks, one indirect); directories as files of
  21-tryte entries with `.` and `..`. Blocks are pages, so 5 direct
  blocks already hold 98,415 trytes, and one indirect block reaches
  6,566 blocks.
- **read stops at a block's end.** A short read is POSIX, and moving at
  most one block per call keeps each call to the blocks one cache fill
  at a time can give. Callers loop until 0, as POSIX callers must.
- **Descriptors live in the process record**, eight of them, lowest
  free first, so 0, 1 and 2 can become the console later, opened before
  a program starts, as Unix does it.
- **Errors are new names from −4 down**, so a call that both reads a
  path and spawns (`spawnf`) never gives one number two meanings.
  `E_IO` moved from −1 to −14 for the same reason: −1 is `E_NOSLOT`.
- **`spawnf(path)` starts a program file**, and the shell uses it,
  looking a bare word up in `/bin`, as a shell searches its `PATH`.
  `spawnw` stays for programs that read raw blocks.
- **The shell lost `write` and `rm`** for now: they wrote the old format
  through the block window. They come back over `write` and `unlink`
  system calls in the next step.

### 2026-11-22 · Messages for a file server: call, receive, reply

The filesystem moves out of the kernel into a server process, so the
kernel gains what a server needs, before the server itself:

- **Call and reply, synchronous.** `call` sends four words and sleeps
  until the reply's four words come back; `receive` says who called.
  This is the QNX and L4 shape: no queues to size, a caller can only
  have one call outstanding, and the server sees one call at a time.
  The one-word `send`/`recv` mailbox stays for what already uses it.
- **Copying, not bigger messages.** A path or a block of file data is
  far bigger than four words, so the server copies to and from the
  caller's memory with `copyin`/`copyout`, only while it holds that
  caller's call. The call names addresses; the kernel checks each range
  lies in the caller's page or a block window it has, and copies all or
  nothing. A caller trusts a server it calls with its whole memory for
  the length of the call, rather than granting one buffer: simpler, and
  the only server yet is the filesystem.
- **Notices of processes that end.** A process that has called
  `receive` is told of every process that ends, from `FROM_KERNEL`,
  before any later call, so a server drops a dead client's descriptors
  before a new process with the same number can reach it. A process
  that ends fails the calls made to it, so a client never waits for a
  dead server.
- **Waking a server reruns its receive** (`PCB_RETRY`, from the
  filesystem's cache), so the call and the notice paths share the code
  that finds work.
- **Nine block windows.** A server holds block 0, the inode table and a
  directory at once, and a few more as its cache; window `k` is a page
  at `V_BLOCK + PAGE × k`, made when first used. `bread` and `bwrite`
  take the window in `a2`.
- **A server asleep in `receive` does not count as deadlock**: with
  nothing else left, the machine powers off as when all have exited.

### 2026-11-22 · The filesystem moves into a file server

The in-kernel filesystem of #26 goes; a process, `user/fsd.s`, reads
the same on-disk format and answers calls (the messages of the entry
above). Eelco chose this over files in the kernel.

- **No library: a file call is a `call`.** The assembler has one symbol
  table per build and no macros, so a library included by two programs
  of one build would define its labels twice. A file call is instead
  `SYS_CALL` to `FS_PID` with an `FS_` operation in `a2`, written out
  where it is made, as system calls are.
- **The server is process 1 by convention**: init starts it first (the
  shell does, the test harness's `files=True` does), so nothing needs a
  name service yet.
- **The same operations, errors and limits**, so the shell's output and
  most tests did not change, except process numbers: every program the
  shell starts is one higher. `PATH_DEPTH` went with the kernel's cache,
  which needed every directory of a path at once; the server walks a
  path a block at a time, so a path is limited by length instead,
  `PATH_MAX` (243), the buffer it is copied into.
- **The server caches blocks in its nine windows**, least recently used
  going first, and blocks while it reads one: one call at a time is
  simple and nothing yet needs more.
- **Programs start through the server.** `FS_SPAWN` reads a program
  file's first block into a window and calls `spawnw(window, client)`,
  which makes the new process the client's child, not the server's, so
  the shell can still wait for it and give it the console.
- **The restartable-call machinery stays only for `receive`**, and the
  kernel's block cache, its dirty states and `ST_BUF` are gone.

### 2026-11-22 · The file server writes

The write side of #27, written for the kernel's cache, moves into the
server: `FS_WRITE`, `FS_UNLINK`, `FS_MKDIR` and `FS_RMDIR`, and `open`
with `O_CREAT`, `O_TRUNC` and `O_APPEND`, with the same errors and
flags as #27, and the shell's `write`, `rm`, `mkdir` and `rmdir`.

- **Write-through, before the reply.** A call marks the windows it
  changes dirty, and `fs_reply` writes them all with `bwrite` before
  it replies. #27's cache wrote back when the disk was idle and at
  power-off; the server cannot see power-off, and writing first means a
  caller that has its reply has its change on the disk.
- **Gather, then commit.** Each call reads every block it needs and
  checks what can fail (a free block, a free inode, the name, the
  copyin of the data) before changing any, so a failing call changes
  nothing and no call leaves the disk half done.
- **Open files cannot be removed**: `unlink` and `rmdir` of an inode
  some descriptor holds is `E_BUSY`, as in #27, rather than Unix's
  keeping it until the last close.

### 2026-11-22 · A current directory and relative paths

- **The server keeps each process's current directory**, next to its
  descriptors (`fs_cwd`, 0 meaning the root so a cleared slot is right),
  and forgets it with the process's end notice. New calls `FS_CHDIR`
  (11) and `FS_GETCWD` (12); a path not starting with `/` starts there.
  Before, every path started at the root; that is still so while a
  process's directory is `/`, so programs that never call `chdir` see
  no change.
- **Inherited through `spawnf` only.** The server knows the parent of a
  program it starts from a file, so it copies the parent's directory;
  the kernel's `spawn` knows nothing of directories, so those start at
  the root. A slot freed by another hart while `spawnf` runs can send
  the child to the root (the old holder's notice comes after); rare,
  since slots are handed out round the table, and harmless.
- **`getcwd` climbs `..`**, finding each directory's name in its
  parent, rather than the server storing path strings, which `rename`
  or a long path would make stale or overflow.
- **A current directory is busy**: `rmdir` of one is `E_BUSY`, as for
  an open file, so a current directory always exists.
- **`E_NOROOM` (-20)** is getcwd's Unix `ERANGE`: `E_RANGE` was already
  `puts`' -2, which a file call cannot use since -2 is `E_NOPROC` (no
  server).
- **An empty path is `E_NOENT`**, as in POSIX; it used to name the root.
  The shell's `ls` with no argument lists `.`.

### 2026-11-22 · Servers are found by name, in the kernel

The file server worked only because init started it first, as process
1. Before a second server (a disk or console driver), servers register
a name with a protocol version, and clients look the name up.

- **Kernel calls, not a naming server.** `register(name, version)` and
  `lookup(name, how)` are system calls over a table of `NSRV` (9)
  names (`kernel/names.s`). A naming server would itself need a fixed
  process number, the problem this removes; it would take one of the
  table's 6 slots; and every lookup would be a call and a reply. QNX
  keeps names in its process manager for much the same reasons; L4
  puts them in a server whose number is handed out at boot. If names
  grow policy (who may claim which), a server can take them over.
- **A name goes with its server.** `bury` drops the names of a process
  that ends, where the kernel already tells servers of it, so a name
  that is found is a live process: no notice to act on, no stale entry.
- **A version, no status.** A server registers once it is ready, so
  being there means ready; a client compares the version with the one
  it speaks (`FS_PROTOCOL`) and treats another as no server. A health
  field would only be work to keep current.
- **`LOOKUP_WAIT` sleeps until the name comes**, woken by every
  `register` to run the call again (`PCB_RETRY`), as `receive` is. The
  shell spawns the file server and waits for its name, so it no longer
  depends on the order processes run in. A lookup nobody will answer
  counts toward deadlock.
- **Names are strings of up to 8 code points**, compared whole, so a
  name reads as one in source (`.string "fs"`). A second process
  registering a taken name gets `E_EXIST`; a second file server leaves
  with it. `FS_PID` is gone.

### 2026-11-22 · The disk driver is a process

The kernel's disk code (`bread`, `bwrite`, a queue of processes in
`ST_DISK`) moved into the disk server, `user/diskd.s`, which registers
as `disk`. The kernel now offers drivers four generic calls instead:
`window` (block windows used to appear on the first `bread`), `drive`
(own a device source and have its register page mapped), `arm` (let it
interrupt once, as a `NOTE_IRQ` notice from `receive`) and `phys` (a
physical address, for DMA). The console stays in the kernel for now,
since `getc` and Ctrl-C are built on it; `drive` refuses it.

- **No detrytus change.** The block device takes physical page numbers
  and the interrupt controller masks per source, which is all a
  user-space driver needs. The price is trust: DMA can write any page,
  so a driver can too. Only programs from the kernel image may drive a
  device (`PCB_FILE`); a program file read from the disk may not. An
  IOMMU-like check in detrytus would remove that trust, if it is ever
  wanted.
- **Copy, not zero-copy.** The disk moves blocks into the server's own
  window, and the server copies them to or from the client with
  `copyout`/`copyin`. Letting the disk write straight into a client's
  window would save the copy, but a client killed mid-command would
  have its page freed while the disk still writes it. `copy_mem` moves
  nine words at a time when both sides are word-aligned, so a block
  costs about 16,000 steps; a shell session reading a few files takes
  roughly 40% more steps than with the kernel driver.
- **Arm, don't enable.** A source is masked again by each interrupt, and
  only armed while the driver expects one. That keeps the deadlock check
  honest: while a source is armed, `pick` waits rather than calling a
  client stuck whose server waits on the disk, and once it is not, a
  driver asleep in `receive` is just a server with nobody to serve.
- **One block per command.** The server could gather consecutive
  blocks into one command (the device allows a list); the file server
  asks for one at a time, so it would not help yet.
- Process slots: the shell build now starts two servers, leaving four
  slots for the shell and its programs.

### 2026-11-22 · The console is a process

The kernel's console input (`kernel/input.s`: a buffer, `getc`, the
foreground process and Ctrl-C) moved into the console server,
`user/consd.s`, which drives `SRC_CONSOLE` and registers as `console`.
`getc` (9) and `foreground` (14) are gone as system calls; programs call
the server with `CN_GETC`, `CN_WRITE` and `CN_FOREGROUND`. The input
policy is the kernel's old one, unchanged: read only what waiting
readers need, or everything while a foreground process runs, so input
typed ahead waits in the device for whoever comes to read it.

- **The kernel keeps its log.** Kernel messages ("process 3 exited",
  panics), `SYS_PUTC` and `SYS_PUTS` still write the console's output
  register directly. A kernel needs a way to speak that does not depend
  on a process being alive, and every test reads its results that way.
  The shell and `bin/hello` print through the server; retiring `putc`
  and `puts` for programs belongs with descriptors 0 to 2, later.
- **The foreground is the server's, the authority the shell's.** A
  terminal owns its foreground (POSIX `tcsetpgrp` is a terminal call),
  so `CN_FOREGROUND` is a console call. Ending the process at Ctrl-C is
  the namer's right, not the server's: `kill(pid, for)` lets a driver
  end a child of process `for`, which the server passes as whoever
  named the foreground. A driver could do worse already through DMA, so
  this adds no trust, and the server cannot end anything the shell could
  not. The shell gives the console back (`NO_FOREGROUND`) after `wait`,
  so a number that has ended and come back is never left named.
- **`KILL_ENDED`.** A child that has ended but not been waited for is
  still a child, so `kill` used to say 0 for it. It now says
  `KILL_ENDED` (1), so the server can tell that a Ctrl-C ended nothing:
  it keeps that Ctrl-C in its buffer, and the next process named the
  foreground gets it. Otherwise a Ctrl-C typed ahead while a quick
  program had just ended would throw away the next line instead.
- **The console's register page is mapped like the disk's**: `drive`
  takes either source and maps `dev_pages[s]` (`P_CONSOLE` −1, `P_DISK`
  −14) at `V_DEVICE + PAGE × (s − 1)`.
- **Nine process slots, not six.** The shell build now starts three
  servers; with six slots `pingpong` (itself, ping and pong) no longer
  fit beside the shell. `NPROC` is 9 (`PCB_NOTES` needs 9 trytes, so
  `PCB_TURN` and `PCB_SIZE` moved by a word), and the shell build's
  machine grew from 40 to 81 pages, since four processes of servers and
  the shell take 17 pages before any program runs. Test harness runs now
  take the build's `RAM_PAGES` unless told otherwise.
- **Each code point typed is a round trip** to the server, and so is
  each string the shell prints. Typing was never the hot path: a short
  session (hello, spin stopped with Ctrl-C, hello, exit) takes about 20%
  more steps than with the kernel's console (857,000 to 1,033,000).

### 2026-11-22 · Descriptors, and 0, 1 and 2 on the console

Programs had to look the console server up and speak its protocol to
print. Now each process has `NDESC` (9) descriptors in its record, each a
server and a handle; `read(fd, buf, n)` and `write(fd, buf, n)` are calls
to that server with `IO_READ`/`IO_WRITE`, and `desc(fd, server, handle)`
sets one. The shell points 0 to 2 at the console server, and children
inherit them, so `bin/hello` is one `write(STDOUT, ...)`.

- **The kernel routes, the servers decide.** A descriptor is not a
  capability the kernel checks: any process may point one anywhere with
  `desc`, and the call reaches the server as the process's own, which
  judges handle and caller as it would any call. That keeps the kernel
  out of each server's notion of an open object, as QNX's connections
  and Plan 9's channels do. Chosen over a console-only convention (fds
  0 to 2 mean "call the console"), which would need reworking for
  redirection.
- **Rewriting the call.** `read` and `write` rewrite the saved `a1`..`a5`
  into a call (server; op, handle, buffer, n) and jump to `sys_call`, so
  they block, fail and return exactly as a call does, `a1`..`a5`
  included. No second path through the IPC code.
- **Descriptor operations are negative** (`IO_READ` −1, `IO_WRITE` −2),
  so every server's own operation numbers, from 0, stay as they are.
- **Children copy the whole table** at spawn (`spawnw` included: the
  parent there is the file server's client, not the file server), as
  POSIX does. Closing (`desc(fd, NO_DESC)`) only clears the caller's
  entry and tells no server: the console keeps nothing per handle.
  A server that does (files) will need a close and a dup it is told of.
- **A console read gives what is there**, at least one code point and
  at most n, one to a tryte, with the same lazy policy as `getc`: raw
  mode, since the shell does its own echo and editing. A code point too
  big for a tryte needs `getc`.
- **Files keep the file server's numbers for now.** Moving them into the
  table needs the file server to hand out handles per open, close and
  dup notices, and inheritance of a handle the server keys by process.

### 2026-11-22 · Files in the kernel's descriptors, and redirection

Eelco asked for open files in the same table as 0, 1 and 2, then shell
redirection with `<`, `>` (and `>>`). Files were the file server's own
numbers, per process, so a child could not inherit one and the shell
could not hand one to a program.

- **Descriptors became capabilities.** With `desc`, any process could
  point a descriptor at any (server, handle). For the console that did
  not matter; for files, handle 4 would be somebody else's open file.
  Now only the server puts a descriptor in a table, with `give(pid,
  handle)`, and only into a process whose call it holds; `desc` is gone.
  A user `call` with a negative (`IO_`) operation is refused, so an
  `IO_` call always comes from a descriptor the server gave, and the
  handle in it is trusted. Copying (`dup2`) and closing stay the
  holder's. This is the Mach port / seL4 capability shape, kept as
  small as two words per descriptor.
- **The kernel says when a handle is free** (`NOTE_CLOSED`, a tryte
  per handle in the server's record, `PCB_CLOSED`), when the last
  descriptor naming it goes: close, `dup2` over it, or its process
  ending. The check scans all 81 descriptors; at this size that is
  cheaper than reference counts the kernel would have to keep right.
  So the file server keeps one record per open file (`fs_files`,
  `NFILE` 27, the handle its index), with no idea who holds it, and
  copies share the position, as after Unix's `dup`. `give` clears a
  notice not yet taken for the handle, since it is named again.
- **A server that ends takes its handles with it**: the kernel clears
  every descriptor naming it, so a later process with its number never
  sees calls for handles it did not give, and a holder gets `E_BADF`.
- **`open` with `O_CREAT` and no free descriptor** makes the file and
  then fails with `E_MFILE`: the server learns the descriptor only by
  giving it. Taking a descriptor first would need a way to take one
  back. Accepted as an edge. (Reversed 2026-12-03, a descriptor is
  reserved before the work it names: it was worse than an edge, as
  `O_TRUNC` emptied the file the same way.)
- **`FS_PROTOCOL` 2**: `close`, `read`, `lseek`, `readdir` and `write`
  left the file protocol for `close`, `read`, `write` and `iocall(fd,
  IO_LSEEK or IO_READDIR, x, y)`. The console server gained `CN_OPEN`;
  the shell opens it as 0 and `dup2`s it to 1 and 2.
- **Redirection in the shell.** A word after the command starting with
  `<` or `>` (path attached or next) is taken out of the line, its file
  opened and `dup2`ed onto 0 or 1, after keeping the shell's own in
  descriptors 7 and 8; the next prompt puts them back. It applies to
  built-ins as to programs, so `cat` without a path reads standard
  input. The shell's complaints go to standard error, so `cat nope >
  out` still says why on the console. `cat>out`, with no space after
  the command, is not split: the command is the first word.

### 2026-11-22 · Pipes

Eelco asked for pipes, on the descriptors of #35 and #36.

- **A pipe server, not a kernel pipe** (`user/piped.s`, "pipe"),
  following the microkernel direction: `PP_PIPE` gives two descriptors,
  read end 2k and write end 2k + 1, and reads and writes are descriptor
  calls held until they can be answered, one per process, as the
  console server holds readers. The kernel's `NOTE_CLOSED` gives the
  end of file (no write end left) and `E_PIPE` (no read end left) with
  no bookkeeping of holders. 13 pipes of 729 trytes.
- **A write waits until all of it is in**, rather than answering with a
  short count: the shell's `puts` and `bin/hello` write once and do not
  loop, and POSIX promises whole writes for small ones anyway. (Since
  2026-12-03, "A failed pipe read or write takes or adds nothing", a
  write whose buffer fails part way, or whose last reader goes after
  some of it went in, answers how much went in.)
- **`FD_NOINHERIT` (`fdflags`, 22)**, Unix's close-on-exec: without it
  every child inherits the shell's copies of the pipe ends, and a reader
  holding a write end itself never sees the end. Descriptors grew a
  flags word (`DESC` 9, `PCB_SIZE` 282). `dup2` makes an unmarked copy,
  as POSIX's does; the shell's saved 0 and 1 are marked too now.
- **The shell starts every program of a line before waiting**, waiting
  then in order with each as the console's foreground, so Ctrl-C ends
  them one at a time. A built-in runs in the shell, after the programs
  start, with its descriptors put aside (marked) meanwhile; only one per
  line, since two built-ins would run one after the other and the first
  could fill a pipe nobody reads. Up to four commands: the shell build
  has nine process slots, five of them the shell and its servers.
- **`bin/upper` and `bin/wc`** are filters to pipe into, since programs
  take no arguments yet.

### 2026-11-22 · Program arguments

Programs started from the disk took no arguments, so `wc` could only
count standard input. Now a program starts as a C program does, with
`a0` = argc and `a1` = argv.

- **The kernel copies them, at spawn.** `spawnw` takes a block of
  strings (`args`, `n`), at most `ARG_MAX` (243) trytes, and copies it
  into the child before it first runs, with the pointer list built
  beside it. Nobody else can write the new process's page: the file
  server holds its client's call, not the child's, and a library in
  the child would need the parent to keep the block until it had read
  it.
- **Read in the parent's memory, whoever calls.** The file server
  starts programs for its clients; were the block read in the caller's
  memory, the server would have to copy each block in first. The
  kernel already lets the server reach its client's memory while it
  holds the call, so `spawnw` reads there, and `spawnf(path, args, n)`
  passes its client's two words straight through. `FS_PROTOCOL` became
  3, since a client of 2 would leave garbage in `n`.
- **The lower half of the page.** A program's image starts at
  `V_USER − 1` and its stack is at the top, so the 9,841 trytes below
  `V_USER` were always zero and unused. The list sits at the page's
  first word (`V_ARGV`, `ARG_MAX` + 1 words, room for the most
  arguments a block can hold) and the strings after it (`V_ARGS`):
  fixed addresses, nothing for a program to make room for, and the
  page's zeros end the last string and the list whatever the block
  holds.
- **The shell splits at spaces** and gives the command first, as
  typed, without the redirections, which it takes out of the line
  before. No quoting yet, so no argument holds a space.
- **`wc FILE...`** opens each file through the file server, which it
  looks up itself, as Unix's `wc` names each and totals two or more;
  `echo` is new, the smallest use of argv. The test disks grew a block
  for it.

### 2026-11-22 · Quoting in the shell

- **Unix's three quotes, and no more.** `'...'` keeps everything, `"..."`
  everything but `\"` and `\\`, and `\` the one character after it, so
  an argument can hold a space and a quoted `|`, `<` or `>` neither
  pipes nor redirects. With no variables, globs or command substitution
  there is nothing else for `"..."` to let through. An unclosed quote is
  refused rather than read as more lines, since the shell reads one
  line at a time; a `\` at the line's end is itself.
- **One pass over the line, before anything splits it.** Quotes can span
  a `|`, so they are undone first, in place (nothing grows). What the
  splitting, pipe and redirection code look for is a space, `|`, `<` or
  `>`, so a quoted one is stored negated, which no typed character is,
  and that code is unchanged; `word`, which every built-in and argument
  goes through, negates it back, as do the redirection path and
  `write`'s text. A word of quotes alone becomes `SH_EMPTY` so that it is
  still a word, an empty argument, as `echo a "" b` gives in Unix.

### 2026-11-22 · The README is the front page; the reference is docs/kernel.md

The README had grown into the whole kernel manual, with the overview
lost in it. It now says what trylobite is (with a pointer for readers
who came looking for the Setun, and plainly that this is not Setun
software), how to try it, and how the pieces fit; the memory map, the
system calls and each server's description moved to `docs/kernel.md`,
which the comments in `include/layout.s` and `docs/filesystem.md` now
point to.

### 2026-11-22 · 27 process slots and up to 27 programs in the image

- **Room for an init and for networking.** A separate init (program 0,
  starting and restarting the servers) takes a slot of its own, which
  with 9 would leave 3 for programs, one fewer than a four-command
  pipeline. A network driver and a TCP/IP server are expected too, so
  `NPROC` went from 9 to 27, not to 12. A slot costs 300 trytes of
  kernel data (27 take 8,100 of the 19,683-tryte data page, which now
  asserts it leaves the stack 2,187) and a few words in each server;
  pages are only used by processes that run.
- **The image limit moved with it.** A driver has to come from the
  image, and with init the shell build would fill all 9 image pages.
  Program `n` was already at page `P_PROG0 + n`; the named pages
  `P_PROG1` to `P_PROG8` went and `NPROG_MAX` is 27.
- **Scans that grew with the table were trimmed.** `receive` looks for
  pending notices a word (three processes or handles) at a time and walks
  the table for callers by pointer. What remains linear in `NPROC` (the
  scheduler's pick, the console server's reader scans) costs a shell
  session about 3% more steps, and some IPC-heavy tests got larger step
  limits.

### 2026-11-22 · init starts the servers; the shell only runs commands

- **A separate program 0.** The shell used to be init and start the
  servers itself, so the boot order lived in shell code and nothing
  outlived a shell that faulted. `user/init.s` now starts them from a
  table (program, name, protocol version, the row it needs), waiting
  for each name with `LOOKUP_WAIT`, then the shell, and exits with the
  shell's code when the shell exits, which keeps "end of input powers
  off" and every session test as it was. Restarting what dies is the
  next step (design: restart the dead server and whatever needs it,
  the shell last, at most 3 times).
- **The table is assembled in.** Drivers have to come from the kernel
  image anyway; a startup file on disk can come later, for disk
  programs only.
- **Quiet unless something is wrong.** Init logs a server it could not
  bring up, and every row that needs it, on the kernel's log; when all
  is well it prints nothing, so sessions read as before.
- **The shell looks up, it does not wait.** Init starts it only once the
  servers are registered, so `LOOKUP_NOW` finds them, and a missing one
  leaves the shell running without it, as before.
- The demo's starter became `user/demo-init.s`, so `init` names one
  program.

### 2026-11-22 · init starts again what ends

- **What needs a server goes with it.** A server started again has a new
  process number and none of the old one's state, so its clients hold a
  dead number and dead handles. Rather than teach every client to look
  the name up again and reopen what it had, init ends whatever needs the
  server (the rows below it that name it, and the shell) and starts the
  lot again in table order. Open files are lost either way.
- **Three times each, then give up.** A server or shell that keeps
  ending would otherwise loop forever. The count never resets; there is
  no clock worth using for "too often" yet. A shell that exits (end of
  input, `exit`) is not restarted: init exits too, so sessions still
  power off.
- **A parent hears of its children from the start.** `receive` only told
  a process of endings once it had called `receive`, so a server that
  ended while init was still starting the others went unnoticed. The
  kernel now also notes a child's ending for its parent before that.
  Other parents (the shell) collect notes they never read, which costs
  nothing.
- **init's lines are one `puts` each**, so another hart's kernel line
  cannot land inside one. Its own tests use stand-in servers and a
  stand-in shell that print nothing, since output through the console
  server is not ordered against the kernel's log.
- Still open: a server that ends before it registers leaves init in
  `LOOKUP_WAIT`, and the kernel reports a deadlock if nothing else runs.

### 2026-11-22 · a boot report

- **The kernel says what it found, as BSD and Linux do.** Before it
  starts init, hart 0 prints the version, memory (pages, trytes, free),
  the harts present, each device with its page (the interrupt
  controller's source count and the disk's size read from the devices),
  and the process table (`kernel/boot.s`). It replaces the one line
  `trylobite: booting`. Every line starts `trylobite: `, so a reader can
  still strip the kernel's lines with one pattern.
- **Init is no longer quiet when all is well.** It says each server once
  it has registered, with its process number, and `starting sh` before
  each start of the shell: after the spawn the shell may already have
  printed its prompt on another hart, so the shell's line comes first.
  Restarts say the new process numbers the same way.
- **No quiet switch: tests take the boot as it is.** The machine has no
  boot command line, and a build constant would mean the tests no longer
  boot the way a person sees it. Tests that compare a session use
  `after_boot` (`tests/kernel.py`), which drops everything up to
  `trylobite: starting init` and, in the shell build, init's lines up to
  `init: starting sh`; `tests/test_boot.py` checks the report itself.
- **The version is written in `kernel/data.s`**, as `0.1.0`, the
  package's version in `pyproject.toml`; a test keeps the two equal.

### 2026-11-23 · system tools

- **ps, top, kill, free, uptime, uname, dmesg, sleep and df are disk
  programs; the kernel only reports.** Eelco asked for "basic tools: ps,
  df, top, dmesg or equivalents", and agreed to free, kill, uname and
  uptime alongside. Five small calls give them what they need
  (`SYS_LOG`, `SYS_INFO`, `SYS_PROC`, `SYS_NAME`, `SYS_SLEEP`), each
  filling a buffer or waiting; all formatting is in the programs. A
  "proc server" would only have relayed the same kernel data through
  one more call, so the process table stays the kernel's to describe.
  df asks the file server (`FS_STATFS`), as the disk is its business.
- **The log is a page of its own, kept as the kernel prints.** dmesg
  needs the boot report after the fact. Everything printed through the
  kernel (its lines, `putc`, `puts`) is kept, the last page's worth,
  read back by position so a reader can loop until it has all. The page
  is taken at boot before the report, so the report counts it (one page
  less free) and is in it. It is not cleared: `SYS_LOG` never reads past
  what was written, and clearing a page costs boot thirteen thousand
  steps, enough to move the hot-plug tests' timing.
- **A name per process, like Unix's comm.** spawnw names a child after
  the last part of its argv[0]; a program of the kernel image has no
  argv, so it names itself with `SYS_NAME` as it starts. `SYS_SPAWN`
  could have taken a name instead, but every caller of it (tests
  included) would then have to set an extra register.
- **CPU time is user-mode ticks of the `time` CSR**, added at each trap
  from when `resume` last ran the process, so time in the kernel is not
  counted. The machine has no seconds: one tick per step, and times are
  said in ticks.
- **sleep is absolute** (until a time, not for a while), so top's
  screens keep step however long each takes to draw. Sleepers are woken
  in `pick`, and an idle hart sets its timer for the earliest one; a
  sleeper is not a deadlock.
- **kill ends any process but init.** `kill(pid, FOR_SELF)` only ends a
  child, and the shell runs one command at a time, so a kill program
  could have ended nothing. With no users to tell apart, `KILL_ANY` is
  Unix's root; init is refused, since everything else depends on it. A
  server killed this way is started again by init, as when it faults.
- **Adding `FS_STATFS` did not move `FS_PROTOCOL`**: no older client
  sends it, so none can misread it. (Giving `open` and `mkdir` a mode
  did, to 5: see 2026-12-01.)
- **`bin_disk` and CI's disk grew to 27 blocks**: fifteen programs no
  longer fit in 13 or 20.

### 2026-11-22 · cp, mv, head, grep and touch

- **Programs on the disk, not built-ins.** Each is a `bin/` program over
  the file server, taking its operands as arguments, and `head` and
  `grep` read standard input when no file is named, so pipes and
  redirection work without the shell knowing them. The shell's
  built-ins stay the ones that must run in the shell (`cd`) or came
  before programs could have arguments.
- **`mv` is a rename in the file server** (`FS_RENAME`; like `FS_STATFS`
  it leaves `FS_PROTOCOL` alone, since an older client never sends it,
  and `mv` on an older server just fails), not a copy and an unlink: it moves directories too, nothing is
  copied, and like every call that changes the filesystem it gathers and
  checks every block before changing one, so a refused rename leaves the
  disk as it was. It keeps the server's rule of never pulling an open
  file from under a process (`E_BUSY` to replace one), and never
  replaces a directory, where Unix lets one replace an empty directory:
  `mv` into a directory is what people mean, and the program does that
  by joining the name itself.
- **`grep` matches a fixed string.** A regular-expression engine would be
  most of the program for little use yet; the name stays `grep`, as
  Unix's `grep -F` behaves, and `-v` was cheap. Lines longer than
  729 code points are looked at in pieces.
- **`touch` only makes files**: inodes have no times to bring up to
  date. It opens with `O_CREAT` for reading, which a directory allows,
  so `touch DIR` succeeds as on Unix.
- **No shared library for the programs.** Each repeats its few helpers
  (length, write to standard error, joining a directory and a name),
  since a disk program is assembled on its own and the tools have no
  linker yet.

### 2026-11-23 · a server that ends before it registers

- **The wait ends in the kernel, with `LOOKUP_WHILE`.** Init used
  `LOOKUP_WAIT` for each server it started, so one that ended before
  registering left init asleep for good, and the kernel halted with a
  deadlock. `lookup(name, LOOKUP_WHILE, pid)` waits only while `pid`
  lives and then fails with `E_NOPROC`. The alternatives were worse:
  init polling `LOOKUP_NOW` busy-waits, and waking every `LOOKUP_WAIT`
  sleeper with a failure when any child ends would change the call for
  clients such as the file server, which wait for a name with no
  process of their own to watch.
- **Every process that ends wakes the lookups**, as every register does,
  and each looks again; a `LOOKUP_WAIT` one just sleeps again. Ends are
  rare enough that tracking which sleeper watches which process is not
  worth a field in each record.
- **Ending before registering is ending.** Init reaps the server and
  counts a start against `INIT_RETRIES`, as for one that ends later, so
  a server that dies at once is tried four times and then given up on,
  with what needs it, instead of being given up on the first time.

### 2026-11-23 · The first program in Trice

- **`bin/echo` is Trice now** (`bin/echo.tc`), compiled by detrytus'
  `detrytus tc` (detrytus `docs/trice.md`): the first milestone of the
  compiler's design, chosen because the echo tests already pin its
  behaviour down, so they pass unchanged.
- **Start code is the OS's, not the compiler's.** `lib/start.s` opens
  the program's section at `V_USER`, says `gp` holds `USER_GP`, and
  turns spawnw's start (a0 = argc, a1 = argv) into `main(argc, argv)`,
  exiting with its result. A program imports `include/layout.s` and
  then it; the compiler knows no system call, and `sys(...)` is the
  only way out. There is no libc: helpers live in the programs, as for
  assembly ones, until a few are shared through `lib/`.
- **Size.** The compiled echo is about 80 words against the
  hand-written 21. The compiler's later register allocation is what
  shrinks it; a program still has the upper half of its page.
- **Building.** `tools/fs.py` and `bin_disk` compile `.tc` files as
  they assemble `.s` ones, so `bin/*.s bin/*.tc` is the disk's set.

### 2026-11-23 · Porting tools to Trice

- **wc, grep, head and upper are Trice now**, with echo: ports chosen
  because their tests already pin their behaviour, so they pass
  unchanged, and because they show which compiler features real
  programs need first.
- **Shared helpers, not a libc.** `lib/io.tc` holds what the programs
  repeated in assembly (length, put, read, open, close, decimal), and
  `lib/fs.s` the file server lookup, in assembly because `lookup`
  answers in two registers and `sys(...)` gives only `a0`. A program
  imports what it uses; the compiler builds the whole program.
- **A fresh `bool` is unknown.** `lib/io.tc` first wrote `bool
  fs_known;` and tested `!fs_known`, which is unknown and so never
  true: the flag needs `= false`. The language works as designed, but
  it is the first trap the third truth value set.
- **What the ports asked of the compiler**: dropping functions nothing
  calls (upper carries all of `lib/io.tc`), and smaller code in
  general (wc is 1,618 trytes against 659 hand-written). Structs,
  array initialisers and long argument lists were not needed yet.

### 2026-11-24 · Trice programs are linked

- **`tools/fs.py` links a `.tc` program** with the Trice files it
  imports, found by following `import "....tc"` lines, each compiled
  on its own (`detrytus link bin/wc.tc lib/io.tc`), instead of
  compiling the program whole. The program comes first, since it
  imports `lib/start.s`, which places it at `V_USER`. Assembly
  programs are unchanged, and `bin_disk` uses the same function.
- **Why**: a library compiled once, as programs written in other
  languages (a Rust target is planned) will need, and the linker now
  leaves out the library functions a program does not call, the cost
  the 2026-11-23 ports noted.
- **Size**: linked programs are 6 to 23% larger than whole ones (echo
  189 trytes against 154, wc 1,005 against 901, grep 1,776 against
  1,663), because calls between functions are finished by the linker
  and so are not put in compressed bundles. Relaxation in the linker
  would win that back; every program still fits its page.

### 2026-11-24 · lib/io.tc knows gp

- **`lib/gp.s` holds `.gp USER_GP`**, imported by `lib/io.tc`. Compiled
  on its own, the library did not see the `.gp` in `lib/start.s`, so
  every global it touched took a two-word `la` (`auipc` + `addi`)
  instead of one gp-relative instruction. spawnw sets gp for every
  process, so library code linked into any program can use it. Linked
  wc drops from 1,005 to 978 trytes.
- **With detrytus' relaxation** (detrytus#53, #54; pinned 2026-11-24),
  linked programs are close to whole ones and sometimes smaller: echo
  147 trytes (154 whole), upper 360 (375), wc 933 (901), grep 1,689
  (1,663), head 864 (851).

### 2026-11-24 · Programs in Rust

detrytus can now translate rustc's LLVM IR (`detrytus ll`, detrytus
`docs/rust.md`), so programs on the disk may be `no_std` Rust:
`bin/rhello.rs` and `bin/recho.rs` are the first. Choices:

- **A runtime in assembly, a module in Rust.** `lib/rust/start.s` is
  the start code and what LLVM and the programs call: `memcpy` and its
  kin, `strlen`, `abort`, and `write`, `read` and `exit` over the
  system calls. `lib/rust/sys.rs`, brought in with `#[path]`, declares
  them for Rust and wraps them, with the panic handler. No crate is
  published or vendored.
- **argv is copied.** spawnw's argument block is words, and Rust reads
  an array of 4-byte pointers, so the start code lays one out on the
  stack before calling `main`. The kernel is unchanged.
- **Errors keep their meaning.** A system call's negative error comes
  back as Rust's `isize`, held as its unsigned 32-bit value, so Rust
  sees the same negative number; a panic exits with 101, as Rust's do.
- **tools/fs.py builds with cargo.** One cargo project per program in
  the temporary directory, sharing a target directory so core is built
  once; `-Zbuild-std` and immediate-abort panics through
  `RUSTC_BOOTSTRAP=1` on stable, at opt-level "s" (half the size of
  "z" for recho). CI installs `rust-src` and the target.
- Sizes: rhello 370 trytes with its runtime, recho 671 against 147 for
  the Trice echo; the cost is bytes kept faithfully as four trytes per
  `u32` and a wrap after arithmetic.

### 2026-11-25 · println! in Rust programs

detrytus can now translate `core::fmt` (64-bit integers, long calls,
binary alignment: detrytus docs/rust.md), so `lib/rust/sys.rs` gives
Rust programs `print!`, `println!` and `eprintln!`, writing through
`core::fmt::Write` on a descriptor (`sys::Out`). `bin/rfact.rs` shows
it with a table of factorials up to 20!, the largest that fits a u64.
It was 5 715 trytes, against 668 for recho: formatting is the cost.
With detrytus's load and store helpers and the rest of its size work
(detrytus docs/rust.md, Size) it is 3 960, recho 596 and rhello 367.

### 2026-11-25 · 128-bit integers and floating point in Rust programs

detrytus's translator now handles atomics, 128-bit integers and
floating point (detrytus docs/rust.md). Here:

- **`rfact` goes to 34!**, the last factorial that fits a u128, so it
  shows 128-bit arithmetic and formatting. It grew from 3 960 to
  7 230 trytes: core formats a u128 with a 256-bit multiply.
- **`rmandel` draws the Mandelbrot set in `f32`.** Floating point is
  done in software, with compiler_builtins' routines, about 3 900
  trytes in all.
- **No demo prints a float with `{}`.** Core's float formatting
  (Grisu and Dragon) is about 20 000 trytes, and a program file holds
  at most `EXEC_MAX` (9 843): a program is one block. Lifting that
  limit (programs over several blocks and pages) is a kernel change
  of its own. An f64 demo that only used `+ - * /` and `sqrt` was
  still 11 000 trytes, as `__divdf3`, `__adddf3` and `__muldf3` are
  large on detrytus, so `rmandel` uses `f32` and no division in its
  loop.
- Atomics have no demo: a trylobite process has one thread.

### 2026-11-25 · The binary floating point coprocessor in every process

detrytus now has a binary floating point coprocessor, a device on page
−15 with a bank of registers per hart, and `detrytus ll` runs Rust's
`f32` and `f64` on it (detrytus platform.md, docs/rust.md). Here:

- **Mapped for every process, at its physical address.** The kernel's
  shared leaf table maps page −15 user-accessible, so one entry serves
  every address space and `detrytus ll` can use the physical address.
  Unlike the disk it moves no memory, so any process may use it; no
  `drive` is needed. Rejected: mapping it per process on first use,
  which would need a fault path and a table entry outside the shared
  region for little gain.
- **The bank is saved on every trap and restored when it changed
  hands.** A process can be interrupted between writing an operation
  and reading its result, and may resume on another hart, so `ktrap`
  saves the eight words into `PCB_FPU` each time (16 instructions).
  `resume` restores them only when `fpu_owner` says another process
  used this hart's bank since. `spawn` forgets a reused slot's
  ownership, so a new process never sees its predecessor's operands.
  Rejected: saving lazily, which cannot follow a process that moves to
  another hart, as a hart can read only its own bank.
- **`rmandel` went from 3 908 to 754 trytes**, its `f32` arithmetic
  now a few stores and loads instead of compiler_builtins calls.

### 2026-11-25 · The network server

detrytus has a network device (page −16, source 3): Ethernet frames,
octets one to a tryte, moved by DMA through a send and a receive
channel, with a loopback link and a UDP link to the outside. The first
step toward TCP/IP is its driver, `user/netd.s`, registered as `net`:

- **A server like the disk's.** It drives the source, has the device
  move frames through two windows of its own (one to send from, one to
  receive into) and copies them to and from callers, so the device
  never writes a page a client could free. Calls wait their turn one
  per process, as the disk server's do.
- **Frames, not packets.** `NT_SEND`, `NT_RECEIVE` and `NT_ADDRESS`
  are the whole protocol. ARP, IP and TCP go in a stack server above
  it, which will be netd's one real client; until then, readers are
  served in turn, and a frame waits in the server for the next one.
- **The interrupt is armed only while somebody waits on the device.**
  An armed source keeps the kernel waiting rather than stopping a
  machine whose processes all sleep, so a server that always listened
  would keep every run alive. A network stack keeps a receive waiting
  when it wants to listen.
- **Not in `shell.s` yet.** Starting it there renumbers the shell and
  every program after it, for a server nothing in the shell uses; it
  joins init's rows with the stack that needs it. `NSRC` is 3, which
  still fits `PCB_IRQS` in one word.

### 2026-11-25 · The IP server: ARP and ping

The second step toward TCP/IP is an IP server, `user/ipd.s`, registered
as `ip`, with ARP and ICMP echo; `bin/ping` and `sbin/ifconfig` use it.

- **A separate server, so the stack needed two kernel calls.** A
  server that both serves calls and waits for frames cannot block in
  the network server's `NT_RECEIVE`, as calls are synchronous. Rather
  than poll or fold the stack into the driver, the kernel gained
  `notify(pid)`, a nudge that does not wait and arrives in the target's
  `receive` as `NOTE_SIGNAL` (once, however often it came, as an seL4
  notification), and `alarm(until)`, a `NOTE_ALARM` from `receive` for
  timeouts. With both, every server still waits in one place only.
  Rejected: a `receive` with a timeout (the alarm is the same thing,
  and a later TCP needs one timer whatever it is waiting for); a thread
  in the stack (no threads yet).
- **`NT_LISTEN`.** The stack listens rather than reads: the network
  server notifies the listener once for each frame that waits with no
  reader, and the listener's `NT_RECEIVE` then takes it at once. One
  process listens; a reader waiting still gets frames first.
- **An armed device keeps the machine on only while somebody waits.**
  A listening stack keeps the network interrupt armed, and an armed
  source used to keep `pick` waiting for ever, so every run with the
  stack would never power off. Now `pick` waits for a device only if
  some process waits on something other than `receive` (a call, a
  child, a name): servers all asleep in `receive` have nobody to serve,
  whatever arrives. A process with an alarm set keeps the machine on as
  a sleeper does.
- **One ping at a time,** in two states (waiting for ARP, waiting for
  the echo), with the caller's process number as the ICMP identifier; a
  second caller gets `E_BUSY`. The ARP cache has eight entries,
  replaced oldest first, and never expires. Addresses are words, since
  2³² fits easily in 27 trits. Ticks are measured from the echo
  request, not the ARP, as Unix's ping does.
- **Its address is fixed at boot** (10.0.0.2/24, gateway 10.0.0.1) and
  set with `IP_CONFIG`; there is no DHCP or configuration file yet.
- **A round trip takes about 30,000 ticks** on a loopback link: two
  frames, each waiting up to 1,000 for the link, and the rest system
  calls (each frame passes the network server and the IP server, with
  copies) and checksums done an octet at a time.
- **Two machines over UDP need `--live`.** Without it the emulator
  skips idle time to the next deadline, so a ping's alarm goes off
  before the other machine, running in real time, could answer.
- **`shell.s` starts both now,** as init rows 4 and 5 after the file
  server, so the earlier servers keep their process numbers; the shell
  is process 7. 19 of 81 pages stay free in a session.

### 2026-11-25 · UDP

The IP server carries UDP, and `bin/nc` uses it.

- **One port per process,** bound with `IP_BIND`, so send and receive
  need not name it: three words of arguments is all a call has, and an
  address (32 bits) and a port (16) do not fit in one 27-trit word
  together. For the same reason the other end's address and port
  travel in the buffer, six octets before the data, both ways. Several
  ports, or sockets as descriptors, can come with TCP.
- **Datagrams wait in twelve slots of a block window,** shared by every
  process, oldest given first; with none free one is dropped, as UDP
  allows. A receive waits for ever or up to a time limit, and every time
  limit (the ping's, ARP's for a send, each receive's) shares the
  server's one alarm, set for the earliest (`ip_rearm`).
- **A send that needs ARP is held**, one at a time, and finished from
  the top of the server's loop once the cache knows the hop, as a ping
  waiting for ARP now is too.
- **An echo service on port 7** in the server, while nobody binds it:
  something to talk to on a loopback link, and between machines.
- **Checksums** are sent always and checked when present, with the
  pseudo-header's sum fed to `ip_sum` as its start.
- **No fragments**: a datagram fits one frame, 1,472 octets of data.

### 2026-11-25 · TCP

The IP server carries TCP, and `bin/nc` uses it by default.

- **A connection is a descriptor,** given by the IP server, so `read`,
  `write`, `close`, `dup2` and inheritance work on it as on a file or a
  pipe, and the shell can redirect a program onto one. The handle is
  the connection's number. Connect and accept answer with a descriptor;
  closing the last one closes the connection (`NOTE_CLOSED`).
- **`IO_SHUTDOWN` is a new descriptor operation** (−5, now `IO_FIRST`),
  for a half-close: `nc` sends its input, shuts down writing and reads
  the answer, which a request-and-reply peer such as the echo service
  needs. Other servers refuse it with `E_INVAL`.
- **Stop-and-wait, one segment in flight:** simple, and a receive
  window the size of one segment (1,460 octets, our MSS) keeps the
  buffers in two block windows, eight connections each way. A fixed
  retransmission time (300,000 ticks) and six tries; probing a closed
  window does not count as a try, or two peers waiting on each other
  would reset after six probes. Sliding windows and a measured RTT can
  come when throughput matters.
- **The handshake does not wait for accept,** as on Unix: a listener's
  connections queue in the eight records until accepted, and are reset
  if it ends first.
- **No TIME-WAIT**: a connection is forgotten once both FINs are
  acknowledged (or, after our FIN, a while later without theirs). A
  late copy of the other end's FIN then gets a reset, which harms
  nothing it was waiting for.
- **ip_tx and ip_rx moved to window 1,** beside the transmit buffers:
  the server's code and data had grown to two thirds of its page, and
  frames were 3,028 trytes of it.
- **Tested over loss:** two machines over UDP through a proxy that
  drops a quarter of the datagrams pass 4,000 octets through the echo
  service whole; that found the two retransmission bugs fixed before
  it went in (a SYN+ACK sent again after the handshake was
  answered with a SYN, and probes counting as tries).

### 2026-11-25 · Names: a resolver and `bin/host`

Eelco wanted name resolution. detrytus's `--net user` now plays a
name server at 10.0.0.3 that answers from the host's resolver.

- **The name server is a setting of the IP server** (`IP_NAMESERVER`,
  protocol 4), not a file such as `/etc/resolv.conf`: there is no
  `/etc` yet, and `ifconfig` already shows and sets what the network
  is. The IP server keeps the address and asks nothing itself.
- **The resolver is a library, `lib/dns.tc`, linked into each program,**
  as Unix's stub resolver is in libc: no server process, no cache. It
  asks for A records only, over UDP, three tries of 200,000 ticks, and
  reads any answer layout (compressed or written-out names, CNAMEs
  before the addresses).
- **Digits and dots alone are never a name** (`ping 10.0.0` is
  `E_INVAL`, "not a host name"), since no top-level domain is numeric;
  that keeps a mistyped address from becoming a query.
- **The test name server (`tests/dnsd.tc`) runs in the machine:** on a
  loopback link it serves on the machine's own address while the
  program after it in a pipe resolves (`dnsd | host example.test`).
  `bin_disk(programs=...)` puts test-only programs on the disk.

### 2026-11-25 · Programs of several blocks

A program file was one block, so a program had at most 9,843 trytes,
stack included, and core's float formatting (about 20,000) did not
fit. Now:

- **The image runs on into the pages above the process's own.**
  Programs are still assembled to run from `V_USER − 1` up, with no
  relocation; `spawnw` maps up to `NXPAGE` (9) more pages above
  `V_USER`'s, as many as the image reaches, recorded in the process
  record (`PCB_XPAGES`, followed by `PCB_WINS` so that `uva` reads both
  as one list). The block windows moved up past them, to
  `V_USER + PAGE × 10`, and the device registers with them; programs
  name both by `V_BLOCK` and `V_DEVICE`, so only a rebuild noticed.
- **The stack moved below `V_USER`.** It used to start at the top of
  the page, above the image; a larger image would run over it. `USER_SP`
  is now `V_USER`, and the stack grows down through the lower half of
  the page, which held only the arguments at its bottom: about 8,800
  trytes, for every program, built-in ones too, where a one-block
  program had what its image left.
- **The caller reads every block, into consecutive windows.** `spawnw`
  keeps its arguments: window `a1` holds the first block, and the
  following windows the rest. They are consecutive in the caller's
  memory, so the kernel copies the image with `copy_mem` as from any
  buffer and checks with `uva` that it is all there. The file server
  reads a program's blocks into consecutive windows, from the one its
  cache already read the first into when the rest fit after it (so a
  one-block program costs no extra read), else from window 0, dropping
  any other copy of the same block from its cache; it has no dirty window between
  calls, so nothing is lost. Nine windows make the limit: `EXEC_MAX`
  is 9 × `PAGE` less the header, 177,141 trytes. Rejected: a call per
  block into a process not yet started (more kernel states for no gain
  while nine blocks is plenty), and the kernel reading the filesystem
  itself (rejected for `spawnw` already).
- **The file says its size.** A program file is now `EXEC_MAGIC`, the
  image's size in trytes (`EXEC_SIZE`), then the image. The kernel
  copies exactly that much; the file server checks it against the
  file's size, so a file cannot make the kernel copy whatever else
  is in the server's windows. The magic word changed (−20261125), so
  a program file of the old format is refused rather than misread.
- **`rsqrt` prints floats with `{}`**: square roots by Newton's method
  in `f64`, each as Rust's shortest round-trip decimal and as an
  `f32`. It is 21,755 trytes, two blocks, and its image takes one
  page above the process's own.

### 2026-11-26 · A heap, and Rust's alloc

Eelco asked for a heap allocator, so that Rust programs can use
`Vec`, `String` and `Box`.

- **`brk` (41), Unix's oldest heap call, in whole pages.** The heap
  sits past the devices' pages, from `HEAP_START`, so nothing that is
  there now moves. It grows only: nothing a Rust allocator does needs
  pages back before the process ends, and unmapping would need every
  hart that ran the process to drop its translations. `mmap` can come
  if a program ever wants memory back.
- **The kernel keeps only a count** (`PCB_HEAP`, in the word the old
  `PCB_WINS` left free); the pages are in the leaf table, which `uva`
  and `release` read, so the record did not grow by `HEAP_MAX` words.
- **The allocator is Rust, in `lib/rust/heap.rs`, not the kernel's:**
  a free list in address order, first fit, merged on free, units of 8
  bytes (a free block's size and link), with `realloc` in place when
  the block ends the heap or a free block follows it, so a `Vec`
  growing at the top is never copied. A program brings it in with
  `#[path]`, as `sys.rs`; a program without it carries none of it.
- **`rsort`** is the demo: Unix's `sort` with `-r` and `-u`. On the
  81-page shell build it sorts 3,000 lines; past that the machine runs
  out of pages, and the file server cannot make a window to write the
  answer, which `rsort` now reports.
- **Two bugs it found on the way:** `memcmp` in `lib/rust/start.s`
  gave a negative `i32` as it was, so core's sort, which tests the
  sign bit, ran off the slice (detrytus's `bare.s` had it too); and
  `sys::put` wrote once, so a line that crossed a block's end in a file
  lost its tail. `put` now writes until all is taken.

### 2026-11-26 · A sliding TCP window

Eelco picked a sliding window as the next network step, after names.

- **Three segments each way per connection (4,380 octets).** The
  buffers moved to four block windows of their own (1 and 2 send, 3
  and 4 receive, four connections to a window); the frames moved into
  window 0 beside the UDP slots, which went from twelve to ten to make
  room. The IP server now has five windows, two pages more than before.
- **Go-back-N, not selective repeat.** The receiver still drops what
  comes out of order, so the sender sends everything from the oldest
  octet out again on a timeout. With a three-segment window that
  costs little, keeps the receiver simple, and matches detrytus's
  `--net user`, which does the same. No fast retransmit: three
  duplicate acknowledgements cannot happen in a window of three.
- **Measured timeouts (RFC 6298, Karn's rule).** The fixed 300,000
  ticks was shorter than a full window's round trip on the emulated
  link, where one segment costs the IP server about 50,000 rounds
  (checksums and copies in software), so a burst timed out before its
  acknowledgements came. Now 1,000,000 until measured, then SRTT +
  4 x RTTVAR, between 100,000 and 2,400,000, doubling on each timeout.
- **A persist timer instead of probing at once.** Probing a closed
  window the moment it closed raced the receiver's own window update:
  the receiver took the probe octet, the sender sent it again, and
  the receiver dropped the overlap as a repeat. Now the sender waits
  for the update and probes only after a timeout, a probe the other
  end did not take goes again with what follows it, and a segment
  that is partly a repeat keeps its new part.
- **Measured over `--net user --live`** against a host server: 60,000
  octets down took 11.5 s (22.8 s before), 32,000 up 2.2 s (2.9 s,
  where `cat` and the pipe are most of it). Through a proxy dropping a
  quarter of the frames between two machines, 11,400 octets through
  the echo service arrived whole. On the loopback link it is no
  faster, as one CPU plays both ends.

### 2026-11-26 · trystd, a system library in Rust

Eelco asked for std-style bindings for Rust programs, after the heap:
"the aim is to go rust-only once everything is fully bootstrapped".

- **Rust alone, no shared C library.** A libc that Trice and a future
  C compiler could share was the other choice; with userland meant to
  end up Rust, it would be a layer to keep and then throw away. trystd
  wraps the kernel's calls and servers directly. Trice keeps
  `lib/io.tc` for as long as it is used.
- **A crate, not a `#[path]` module.** `lib/rust/trystd` is a cargo
  package that `tools/fs.py` gives every Rust program as a dependency,
  and its IR goes to `detrytus ll` with the program's, core's and
  alloc's. `lib/rust/sys.rs` and `heap.rs` went into it, and the six
  Rust programs moved over.
- **std's names and shapes**, so a program reads as one for std does:
  `fs::File`, `OpenOptions`, `read_dir`, `metadata`; `io::Read`,
  `Write`, `BufRead`, `Seek`, `BufReader`, `stdin().lines()`;
  `env::args`, `current_dir`; `process::Command` with `Stdio::piped()`
  and files, `Child::wait`, `exit`; `net::TcpStream`, `TcpListener`,
  `UdpSocket`, `Ipv4Addr`. Where trylobite differs the item says so:
  `env::args` gives `&'static str` without copying; paths are any
  `AsRef<[u8]>`, as there is no `Path`; IPv4 only, one address from
  `ToSocketAddrs`; a UDP read timeout in ticks; the IP server's one
  UDP port and one listening port per process.
- **The kernel's numbers from `include/layout.s`.** trystd's `build.rs`
  reads each `.equ` it can work out and writes Rust constants
  (`trystd::sys::E_NOENT`), so nothing is repeated, as AGENTS.md
  asks. Errors are `io::Error`s holding the E_ number, with a kind and
  a message.
- **One entry for every call.** `sys(n, a..e)` in `lib/rust/start.s`
  takes each argument as a signed i32 (Rust holds an i32 as its
  unsigned value, so -1 would arrive as 2^32 - 1), `sysu` takes them
  unsigned for an IPv4 address of 2^31 or more, and both keep a1..a3
  for `sys_more`, for calls that answer in several registers.
- **`main!(run)`** makes the `main` start.s calls; `run` may return
  `()`, an exit code or a `Result`, whose error is said as
  "PROGRAM: ERROR" with exit code 1, as std's `Termination`. Standard
  output is line buffered and flushed when `run` returns, before a
  child starts and in `process::exit`.
- **Redirecting a child's standard I/O** keeps this program's
  descriptor in a spare one marked FD_NOINHERIT, `dup2`s the child's in
  its place, starts the child and puts it back. Whether a descriptor
  is open is asked with `dup2(fd, fd)`: `fdflags` would also clear its
  flags, which at first let a child inherit the parent's end of its
  own pipe and never see its input end.
- **Tools that prove it:** `tee` (files), `xargs` (processes, batches
  under ARG_MAX), `fetch` (HTTP/1.0 client, names through a resolver
  in Rust) and `httpd` (a TcpListener serving files and directories).
  `httpd -n 1 notes | fetch -` serves a file to itself: httpd says its
  URL and closes standard output, and `fetch -` reads it, as wget's
  `-i -`. That pair, not `httpd | xargs fetch`, because three Rust
  processes with heaps do not fit the 81-page machine's 15 free
  pages: a program with a heap takes six pages.
- **A translator bug it found:** `detrytus ll` loaded an `i24` as 4
  bytes, so collecting `io::Result<String>` lines saw a `String`'s
  capacity as an enum's niche and gave an empty `Vec`. Fixed in
  detrytus (store sizes), which `detrytus.rev` pins.
- **Sizes:** the library costs a small program about 3,000 trytes
  (`rhello` 442 to 3,261, mostly core's formatting and the stdio
  buffers); `fetch` and `httpd` take two blocks. The test disk grew
  from 40 blocks to 56.

### 2026-11-26 · RAM of any size: the machine says, the kernel listens

Eelco wanted the amount of memory to be arbitrary instead of the
shell build's 81 pages, which three Rust programs at once, or sorting
4,000 lines, ran out of. Three things fixed the size, none of them the
ISA's (a physical page number is 18 trits: every positive page up to
193,710,244 may be RAM):

- **`RAM_PAGES` was built in** (2026-11-19's "RAM size is a build
  parameter"), because the kernel could not ask. detrytus now has a
  read-only RAM size register beside power off (`V_POWER + POWER_RAM`),
  and `page_init` reads it. Builds no longer name a size; tests pass
  `ram_pages=` to the emulator, which is all they ever varied.
- **The direct map was one mid-level superpage**, physical pages
  −3,280 to 3,280, so the kernel could never have used more than 3,280
  pages whatever the build said. It is now four root-level superpages in
  root entries −4 to −1 (`DMAP = −4·3²⁵`), reaching page 150,663,523
  (`MEM_MAX`). Root entry 0 keeps the kernel (mid 0) and the process
  (mid +1), and mid −1 is free. RAM past `MEM_MAX` goes unused, said
  in docs/kernel.md: the negative half of the address space is no
  bigger than positive physical memory, so not all of it can be mapped
  at once. 150 million pages is about 6 TB of host memory in detrytus,
  so it is not a limit anyone will meet in the emulator.
- **`page_init` wrote every free page**, threading the free list
  through them, which in detrytus allocates each page's host memory at
  boot (40 KB a page). Free pages are now a counter of pages never used
  (`fresh_page`) plus the list of pages given back; `take_page` takes
  from the list first. Boot on 150 million pages is as quick as on 81.

`HEAP_MAX` grew from 243 to 3,259 pages, the rest of the process's leaf
table, since the machine's memory was the limit before and is not now.
A process bigger than that needs more leaf tables (mid entries +2 on),
a separate change. `make run` gives the shell 6,561 pages; there, a
pipeline of three Rust programs (`rsort < words | tee sorted | rsort -r
-u | wc`) over 10,000 lines works, which fails on 81 (about 837 million
steps, 4.5 minutes: the emulator's speed, not memory, is now what such
a job waits for).

### 2026-11-26 · The direct map moves within ±2³¹

The kernel is to be ported to Rust, and detrytus' Rust pointers are
signed 32-bit addresses (detrytus `ll --signed-pointers`), so every
address the kernel uses must lie within ±2³¹. Its code, data and device
pages already did (mid entry 0); the direct map, four root-level
superpages at −3.4 × 10¹², did not. It is now mid entries −16 to −1 of
root entry 0, sixteen mid-level superpages, `DMAP` = −16·3¹⁷.

That lowers `MEM_MAX` from 150,663,523 pages to 101,695 (about
2 × 10⁹ trytes): RAM past it goes unused, as before past the old limit.
Eelco chose this over pointers a whole word wide, which every Rust
program would pay for; reaching more RAM later means mapping it in on
demand. Spawn writes sixteen mid entries instead of four root ones.


### 2026-11-27 · The first Rust in the kernel

The port to Rust (stage 2 of its plan) starts with the plumbing and one
leaf: `log` and `info` (`kernel/info.s`) are now Rust, in
`kernel/rust/trykern`, and `kernel/info.s` keeps only their stubs.
What was decided along the way:

- **One crate, a module per subsystem** (Eelco): subsystems call each
  other in cycles, which crates cannot, and calls between crates are
  not inlined.
- **A word is an `i64`** in Rust (Eelco chose a word type), loaded and
  stored with detrytus' `lw`/`sw` builtins; pointers are signed 32-bit
  addresses (`ll --signed-pointers`, Eelco's option (c)), which reach
  everything the kernel uses since the direct map moved within ±2³¹.
- **The record layout stays in assembly.** Rust reads `PCB_` fields by
  offset, so the assembly and the tests keep using the same numbers
  while both languages share the record.
- **The Rust leaves the result in the record.** A stub passes `s0`,
  calls `rk_*` and jumps to `resume`, so no word has to cross back in
  two 32-bit halves.
- **`kernel/trykern.s` is built, not committed.** Its text depends on
  the rustc version (CI installs the latest stable), so a committed
  copy would go stale with every toolchain; `make kernel` and the tests
  build it, and building the kernel now needs the Rust toolchain the
  programs already did.
- **`uva` exists twice for now.** The assembly callers keep values in
  `t3`..`t5` across it, which a Rust function may change, so Rust has
  its own (`mem.rs`) until `ipc.s` is ported.
- **Small over fast** (`opt-level = "z"`): Rust code is about 17 times
  the size of the assembly it replaces (180 trytes became 3,100), and
  the kernel's code has one page; `include/kernel.s` now checks that it
  fits. No speed budget during the port (Eelco); the benchmark, which
  makes neither call, is unchanged at 810,004,668 steps.

### 2026-11-27 · Kernel code over several pages

Rust code is many times the size of the assembly it replaces, and the
kernel's code had one page, 9,000 of its 19,683 trytes already used
after the first module. The code now has `NKCODE` (3) physical pages
from `P_KCODE`, with the data page moved first (page 1), and `KOFF`
chosen so that they run just below the coprocessor's page: data at
virtual page −19, code at −18 to −16. The boot tables, the program
images and the free pages each start two pages later, so a 40-page
machine has 29 free pages instead of 31. Kernel addresses stay well
within ±2³¹ (code near −364,000). Three pages should hold the port for
a while; raising `NKCODE` later means remapping the kernel's leaf table,
which `kernel/pagetables.s` asserts.

### 2026-11-27 · Names and descriptors in Rust

Stage 3 of the port: `register` and `lookup` (`names.rs`) and the
descriptor calls (`desc.rs`: read, write, iocall, close, dup2, give,
fdflags, and what spawn and bury do with descriptors) are Rust;
`kernel/names.s` and `kernel/desc.s` keep stubs. Along the way:

- **Calls from assembly with their own rules get wrappers.** bury keeps
  `t4` and spawn most registers across `srv_ended`, `desc_ended` and
  `desc_inherit`, which Rust would change; each wrapper saves them and
  ends in `rk_restore`. A negative argument is tested in the wrapper,
  since Rust reads an `i32` held in a register as its unsigned value.
- **A call that does not resume says so.** `lookup` that sleeps returns
  1 and the stub jumps to `schedule`; `read`, `write` and `iocall`
  rewrite the saved registers and return 1 for the stub to go on as
  `sys_call`, which stays assembly until `ipc.s` is ported.
- **Names are trytes.** A name's code points go up to 9,841, which a Rust
  `u8` cannot hold, so names are copied and compared by `kernel/rt.s`'s
  `memcpy` and `memcmp`, which move trytes untouched, and a single tryte
  only through a volatile access, which `ll` makes one `lt` or `st`.
  `srv_key` in kernel/data.s went: the name is on the Rust stack.
- **`rouse` and `proc_of` exist twice**, as `uva` does, until `ipc.s`
  is ported (`Proc::retry_if`, `Proc::alive`).
- **No `match` on a word** at first: LLVM makes it a 64-bit `switch`,
  which `detrytus ll` did not translate, and `word::small` narrowed it.
  detrytus#78 taught `ll` wide switches, and stage 4 dropped `small`.

- **Plain loops over `flat_map`.** Written as
  `Proc::table().flat_map(Desc::all).any(...)`, the scan for a handle
  still named never found the server's notice due: closed files were
  never closed in the file server. The same scan as nested loops works.
  That points at a translation bug in `detrytus ll` for the flattening
  iterator, not yet found; until it is, kernel Rust avoids `flat_map`.
  (Later found to be wrong: see "flat_map was slow, not wrong".)

The kernel's code grew from about 9,000 trytes to 13,000. Descriptor
calls cost more steps: fifteen shell pipelines take 12.0 million steps
instead of 8.3 million (the test's budget went from 10 to 15 million),
and the benchmark 819.8 million instead of 810.0 million (+1.2%), left for the
speed pass after the port (Eelco).

## Scheduling, waiting and processes in Rust (2026-11-27)

Stage 4 of the port moved kernel/sched.s's pick, kernel/wait.s's
`wait`, `kill` and bury, and kernel/proc.s's `proc`, `name`, `sleep` and
`alarm` into trykern's `sched`, `wait` and `procinfo` modules.

- **Assembly keeps the shape of the path.** `pick` is still entered and
  left in assembly: the leaving check, the jump to `resume`, `idle` and
  `halt` stay there, and `rk_pick` only chooses the next process (or
  none). `rk_stuck` tells idle from all-done and deadlock, and the
  assembly prints the message and halts. bury still calls the IPC,
  server, driver and descriptor endings itself, then `rk_bury`.
- **Indices in `i32`, not words.** A pid times the PCB size, or a pointer
  divided back into a pid, is an `i64` multiply or divide in Rust, which
  `ll` makes a helper call over two limbs. In pick, called on every
  switch, that made a shell session take 6 to 14 times the steps. Table
  arithmetic is done in `i32` and widened at the end.
- **The sleepers are scanned only when one is due.** The assembly
  walked the table for sleepers and alarms on every switch, at about 8
  steps a slot. In Rust each slot's words are joined from limbs, and the
  walk on every switch took most of a 500-tick quantum: a spinning
  process got 35,000 of 300,000 ticks instead of 158,000. pick now walks
  only once `time` reaches `next_wake`, which `sleep` and `alarm` keep
  as the earliest time (`sched::sleeps_until`); it gets 129,000.
- **States are read as small words.** A word comes into Rust split into
  two limbs, five instructions, and every comparison looks at both.
  pick's walk of the table did that 27 times on every switch with
  nobody ready, and the benchmark took 1,105 million steps.
  `detrytus.lw32` (detrytus#78) reads a word known to fit an `i32` as one
  limb, and `Proc::is` compares a state with it: 1,012 million. pick
  then walked the table as two plain pointer loops, the records after
  the current one and those up to it, instead of one that wraps and
  counts: 870 million.
- **`proc_name` keeps registers.** ps's caller in assembly passes the
  process in `s1`; the wrapper moves the arguments, calls
  `rk_proc_name` and ends in `rk_restore`, like stage 3's wrappers.

The kernel's code grew from 13,000 trytes to 15,500. The benchmark
takes 870.3 million steps instead of stage 3's 819.8 million (+6.2%),
left for the speed pass after the port. Test sessions take about as
many steps as before: a shell session 1.84 million on one hart and 1.87
million on three, and no test budget changed.

## Messages in Rust (2026-11-27)

Stage 5 of the port moved kernel/ipc.s into trykern's `ipc` module:
`send` and `recv`, `call`, `receive`, `reply`, `copyin`, `copyout` and
`notify`, what servers hear when a process ends (`rk_ipc_ended`, which
bury now calls first), and copying between processes (`copy_mem`).

- **A descriptor call no longer goes back through the assembly.** read,
  write and iocall rewrite the saved registers and call `ipc::call`
  themselves; their stubs schedule when it says the caller sleeps.
- **What the assembly still calls stays where its callers are.** `uva`
  moved to kernel/mm.s (spawnw and phys use it) and `rouse` to
  kernel/devices.s (interrupts), each until its file is ported; `mem::uva`
  and `Proc::retry_if` are the Rust's. mm.s's `copy_mem` and syscall.s's
  `client_of` are now small wrappers around `rk_copy_mem` and
  `rk_client_of`.
- **The dispatch stays assembly.** syscall.s still chooses the routine
  for each number: most are stubs into Rust, and the rest (putc, puts,
  exit, spawn, spawnw, the device calls, brk) are mm, console and device
  work for the later stages. A Rust dispatch can come when every call
  is Rust.
- **Copies are the hot path.** The first version took a 15-command
  pipeline session from 7.0 million steps to 23.8 million. What fixed it:
  `memcpy` in kernel/rt.s copies nine words at a time when both ends are
  at a word's first tryte, as copy_mem did in assembly; a copy that fits
  in one page on each side is one look and one copy; `mem::user_at`
  returns only the address (an `Option` of an address and a length comes
  back through memory, a limb at a time), with `page_left` beside it and
  the process's own page found without a division; `client_of` compares
  records instead of dividing for a process number; receive's flag scans
  return an `i32` with NONE, not an `Option<Word>`, and walk pointers,
  as pick does.

The kernel's code grew from 15,500 trytes to 18,700. The benchmark takes
895.9 million steps instead of stage 4's 870.3 million (+2.9%). Reading
two files at once, which copies a few trytes at a time, takes 29.8
million steps instead of 25.0 million, under its test's 30 million; the
word copies of `reply` and `receive` are the rest of it, each word split
into limbs and joined again, for the speed pass after the port. No test
budget changed.

## Memory in Rust (2026-11-27)

Stage 6 of the port moved kernel/mm.s into trykern's `mm` module: the
page allocator (`page_init`, `take_page`, `alloc_page`, `free_page`),
`spawn` and `spawnw` with their arguments, `window`, `brk`, `phys`, and
giving a process's pages back when it ends (`rk_release`).

- **What stays assembly is small.** mm.s keeps the stubs, `release`
  (which leaves the dying process's address space before the Rust frees
  its root table, then buries it), `kva` for devices.s's `drive`, and
  `uva` for `puts`. syscall.s lost spawn, spawnw and the `client_of`
  wrapper; devices.s lost `phys` and `drives_any`; ipc.rs lost
  `rk_copy_mem` and `rk_client_of`, which only the assembly called.
- **NPROG is a word now.** It is each build's (demo.s 3, shell.s 8), so
  layout.rs cannot have it; kernel/data.s keeps it in `nprog` for
  spawn's range check and the first free page.
- **A 32-bit product that may wrap is ten instructions.** `ll` splits a
  wrapping `mul i32` into 16-bit halves unless a factor is below 2⁹, and
  page × `PAGE` is neither, which `mem::user_at` paid on every page it
  looked at. `mem::pages` multiplies with `unchecked_mul` on `u32`, which
  LLVM marks `nuw`, and `ll` makes that one `mul`.
- **Clearing goes a word at a time.** `memset` in kernel/rt.s clears nine
  words at a time from a word's first tryte, for pages and records.
- **Page-table entries cost limbs.** Entries are words and so i64s; the
  table-filling in `spawn` is most of its 600 instructions. A `sw32`
  builtin for words that fit an i32 is a candidate for the speed pass.

The kernel's code grew from 18,700 trytes to 22,700. The benchmark takes
892.6 million steps instead of stage 5's 895.9 million (−0.4%, the
cheaper `user_at`). No test budget changed.

## Devices, harts and boot in Rust (2026-11-27)

Stage 7 of the port, the last of its plan, moved kernel/devices.s,
kernel/harts.s and kernel/boot.s into trykern's `devices` (`drive`,
`arm`, passing interrupts to drivers, forgetting a driver that ends),
`harts` (starting harts, hot-plug events, `wake_one`) and `boot` (the
boot report) modules, with `console` for printing through
kernel/console.s.

- **What stays assembly is the machine's edge.** firmware, entry, the
  trap entry and exit, the dispatch, `schedule`/`idle`/`halt`, the lock,
  the console and log, `hart_leave` (which stops the hart), page tables,
  data, and a stub per system call. `putc`, `puts`, `getpid`, `hart`,
  `yield` and `exit` are still assembly in syscall.s; a Rust dispatch
  can come with the speed pass.
- **No `..=` loops.** An inclusive range is an iterator `ll` calls,
  through memory, for every step: `wake_one` over the nine harts made
  the benchmark 8% slower until it walked a pointer instead.
- **The device pages are constants.** Each source's leaf entry is worked
  out at compile time (`DEV_PTE`), as the pages are below 0 and
  `mem::pages` takes only pages from 0.
- **A hot-plug test was a race.** `test_a_leaving_hart_wakes_another_for_its_process`
  wanted the child on hart 1, which hart -1 wakes as it leaves. But hart
  0's slice ends at about the same moment (the harts' timers run in
  step), and hart 0 is already asleep on the lock while hart 1 is still
  waking, so hart 0 wins; the assembly's `wake_one` was a few steps
  shorter and let hart 1 get there first. The test now accepts either.
  A setup with hart 0 idle does not tell a wake-up apart either: the
  platform's removal event wakes hart 0 anyway.

The kernel's code grew from 22,700 trytes to 24,300. The benchmark takes
895.1 million steps instead of stage 6's 892.6 million (+0.3%). No step
budget changed.

## The speed pass (2026-11-27)

After the port, the remaining system calls (`putc`, `puts`, `getpid`,
`hart`, `yield`, `exit`) and the dispatch moved to trykern's `syscall`
module, and the hot paths the profile showed got cheaper. syscall.s is
now only the trap: it calls `rk_syscall`, whose result says resume,
schedule or release; the per-call stubs and the wrapper files (mm.s,
wait.s, ipc.s, names.s, desc.s, devices.s, info.s, proc.s) are gone.

- **The dispatch is a table of function pointers.** A `match` on the
  call number becomes a chain of comparisons in `ll`; a table indexed
  by number is one load (`ll$ldp`) and a call.
- **Counts instead of walks.** The profile (the benchmark's 300-line
  run, traced instruction by instruction) had the scheduler's pick and
  receive walking the 27-slot table on most switches. Now `nready`
  (ready processes) lets pick skip its walk when none is ready, or only
  the process that stopped; `PCB_CALLERS` (processes waiting in a call
  to a server) lets receive go to sleep without looking;
  `PCB_PENDING` (a notice may wait: `Proc::rouse` sets it) lets receive
  skip its notice scans; and `nidle` (harts waiting for work) lets
  `wake_one` skip its walk. Each count is kept where the state changes
  (`Proc::ready`, `schedule`, `call`, `receive`, `idle`); pick falls back
  to "none ready" if a walk ever finds nothing, which no test did.
- **memcpy moves 27 words a step**, then words, then trytes. Copies
  between processes (`copy_mem`) are about a fifth of all steps in the
  benchmark: the data a pipeline moves, each block copied by the file
  server, the pipe server and the kernel.
- **Smaller things.** The kernel globals' accessors are inlined (each
  was a call that split a word into halves); `unref` walks descriptors
  by pointer rather than through a `Map<Range>` iterator, comparing
  them as small numbers.

The benchmark takes 731.1 million steps instead of stage 7's 895.1
million (−18%), and below the 810 million of the assembly kernel
before the port. The kernel's code is 25,100 trytes (24,300 before).
No test budget changed.

## flat_map was slow, not wrong (2026-11-28)

Stage 3 blamed `detrytus ll` for a `flat_map` scan in `desc::unref` that
seemed never to find a handle closed. Rebuilding stage 3 with it, on
the `ll` it pinned and on today's, fails the same test,
`test_descriptors_go_with_their_process`. But the scan's answer matches
the nested loops on every call, and the run simply stops: the test ran
out of its 2 million steps. With a larger budget it passes, taking 2.46
million steps where the loops take 1.66 million (+49%), and each
`unref` scan costs tens of thousands of steps. The flattening iterator
keeps its inner range in memory, behind a pointer, so every step stores
two 32-bit halves through `ll$st4`, and stage 3 still multiplied indices
as 64-bit words. Today's kernel with the same `flat_map` passes all 712
tests and the benchmark moves by 0.07%, as `unref` is rare there. A new
`ll` test of a `flat_map` scan (records of descriptors, as here) also
gives the right answers. So there is no translation bug to find. The
lesson is to read a step-limit failure as one: "no power-off after N
steps" in the run, not a wrong result. Plain loops stay the rule on hot
paths for speed.

## init reads what to start from /etc/init (2026-11-28)

init's list of servers was a table in `user/init.s`; which ones run,
and any program to start at boot, is now a file on the disk.

- **Bootstrap rows stay built in.** Reading a file needs the console
  (to say what goes wrong), disk and file servers, so those three always
  start, first. That moved the pipe server after them: the boot is now
  console 1, disk 2, fs 3, pipe 4, net 5, ip 6, and the shell is still
  process 7 with the default list.
- **The file chooses among init's servers; it does not describe them.**
  A server line is just a name, `pipe`, `net` or `ip`: the program
  number, the protocol version to expect and what it needs stay in
  `init_rows`, since the servers are programs of the image and their
  protocol versions are `include/layout.s`'s numbers, which a text file
  would repeat and fall out of step with. A named server brings what it
  needs, and init's order holds whatever the file's order.
- **Programs from the disk too**, the way a Unix rc or inittab starts
  daemons: a line starting with `/` is a program file and its
  arguments, started by the file server as init's child after the
  servers. It gets the console as standard output and error and no
  standard input, which stays the shell's. One that exits is done (a
  one-off job); one that faults or is killed starts again, as a server
  does, up to `INIT_RETRIES`; and since it may hold servers' handles, it
  is ended and started again with any server that ends, as the shell
  is. When the shell exits, init ends the programs before it exits, so
  only servers asleep in `receive` are left and the machine still
  powers off.
- **No file is the old behaviour.** Without `/etc/init`, or without a
  file server (a machine with no disk), init starts every server, so
  test disks and old images boot as before. `make` puts the
  repository's `etc/init` on `disk.img`.
- Bounds: 729 characters read (`INIT_TAB`), 9 programs (`INIT_PROGS`),
  and `init_say` now cuts a line short instead of trusting its length,
  as names from the file can be any length. No quoting in arguments.
- Still in assembly: init is a program of the image, which the Rust
  toolchain does not build yet. Moving it to Rust over trystd fits the
  Rust-only direction once image programs can be Rust.

### 2026-11-28 · The kernel boots from the disk

detrytus gained a boot ROM: given a disk and no program, it reads a
boot record in block 0 (words 3 to 8), loads the blocks it names into
consecutive RAM pages and jumps to its entry (detrytus platform.md,
Booting from a disk). trylobite's side:

- **The firmware moved from page 0 into RAM**, to the last `FW_ROOM`
  (243) trytes of the kernel's last code page, labelled at their
  physical addresses (`FW_BOOT`). The ROM owns the boot page and cannot
  write it, so whatever it loads must live in RAM. Page 0 of the image
  keeps two instructions that jump to the firmware, so the same image
  still runs loaded as a file. A page of its own was tried first: one
  page fewer for programs made shell sessions on 81 pages run out of
  memory (xargs), and the code pages have room to spare.
- **The record lives in the filesystem's header**, in words the header
  left unused, and the kernel's blocks are a run of ordinary blocks the
  map marks used, owned by the record as a file's blocks are by its
  inode. The file server needs no change: it never frees a block it did
  not allocate, and `rm` cannot reach them. Rejected: the kernel as a
  file in `/boot`, which the ROM would have to find through inodes, or
  could lose to `rm`.
- **`make` puts `shell.s`'s pages 1 and up on `disk.img`** and `make
  run` boots it. Loading `shell.s` as a file stays for tests and the
  benchmark, so their step counts do not include the ROM's.

### 2026-11-28 · The time of day: a system call over the real-time clock

detrytus gained a real-time clock (platform.md, The real-time clock),
and the kernel passes it on with one call, `clock()`: seconds since
1970 in `a0`, microseconds in `a1`.

- **A system call, not a time server.** A microkernel moves drivers
  out, and Minix does keep its clock driver in user space, but there it
  only sets the kernel's time at boot; the kernel still answers "what
  time is it". Here there is nothing to drive: the clock is two loads
  from the power page the kernel already maps for RAM size and power
  off, it cannot block and keeps no state, and a server would cost every
  reader a call and a reply for it. Rejected: a "time" server (an IPC
  round trip per read, and one more process at boot), and mapping the
  power page into every process (it also holds power off).
- **Unix time, UTC.** Calendars and formats are the library's
  (`trystd::time::Utc`, Hinnant's day algorithms), as on Unix, and
  there are no time zones yet: `date` says UTC.
- **Ticks stay the clock for intervals.** `sleep`, `alarm`, `uptime`
  and CPU times keep counting the `time` CSR: it is steady and is what
  the scheduler runs on. So trystd has `SystemTime` and no `Instant`.
- **The seconds reach Rust whole.** Rust's `i32` results from
  `lib/rust/start.s` would end in 2038 (signed) or 2106 (unsigned), so
  the `clock` stub hands over the low 32 bits and the high part
  separately, and trystd joins them into an `i64`.
- **Later:** setting the clock (an offset the kernel keeps, for a
  `date -s`), file modification times in the filesystem, and time zones.

### 2026-11-28 · Setting the clock: a kernel offset, and ntpd

Eelco asked for an NTP service. The kernel gained `stepclock(seconds,
micros)`, and `sbin/ntpd`, a Rust SNTP client, uses it.

- **The offset is the kernel's.** detrytus' clock is read-only and
  follows the host's (platform.md: setting it is the operating system's
  business), so the kernel keeps seconds and microseconds to add, two
  words in `kernel/data.s`. Rejected: a writable clock in detrytus,
  which would only move the same offset into the emulator and need a
  pin bump, with nothing to keep it over power off either.
- **A step by, not a time to set.** ntpd measures an offset; handing the
  kernel that offset leaves no gap between reading the clock and
  setting it. A `date -s` takes the difference itself.
- **Init's children only.** trylobite has no users, so the line is
  drawn where the person configuring the machine draws it: the servers
  and the programs `/etc/init` names may step the clock, anything the
  shell runs may not (`E_PERM`). Rejected: anyone (any program could
  move every timestamp), and programs of the kernel image only, as
  `drive` (ntpd is Rust, so a disk program).
- **Steps, no slewing.** Unix's adjtime slews small offsets so time
  never goes back; that needs the kernel to stretch ticks against the
  clock. A step is enough until something depends on monotonic wall
  time (files keep no times yet), and ticks remain the clock for
  intervals.
- **SNTP, one server, plain polling** (RFC 4330): ask, check that the
  answer echoes the transmit time, the stratum is 1 to 15 (0 is a kiss
  of death) and the server is synchronised, step by ((t2 − t1) +
  (t3 − t4)) / 2, and ask again every 1,024 s. Rejected for now: full
  NTP's filtering and several servers.
- **Started by default**, from the repository's `etc/init`, now that
  machines have 59,049 pages (at 81, its 6 pages left too little for a
  three-program pipe). Without a network it only fails, so it reports a
  failure once three have come in a row, not in the middle of a
  session at boot.
- **Tests need no internet.** `tests/ntpsd.rs` answers on the
  machine's own address over a loop link with the machine's clock plus
  a fixed offset, and `--clock` fixes that clock.

### 2026-11-28 · Threads: slots of the process table that share a space

Rust programs wanted threads (std's `thread::spawn`) and the machine has
harts to run them on, so the kernel grew them.

- **A thread is a slot of the process table**, with a record of its
  own, not a second set of registers inside a process's record. All the
  per-run state (registers, state, `PCB_HART`, the coprocessor bank,
  IPC, alarms, sleeping) was already per record, and the scheduler,
  `call`, `receive` and `kill` already work on records, so threads get
  all of it unchanged; a thread's number is its slot's, so a server
  answers each thread's call to that thread. What is the process's is
  reached through `PCB_SPACE`. Rejected: a separate thread table (every
  wait, wake and switch would need a second kind of record), and copying
  the page fields into each thread (brk and window change them).
- **Each thread has its own ASID** (its slot's) over the shared page
  tables: nothing is ever unmapped while a process lives, so no other
  thread's translations go stale, and the epoch scheme stays as it is.
- **The whole process ends together**, as on Unix and as Rust's main
  returning expects: exit, a fault or a kill in any thread kills all of
  them, and the pages go back only once the last has gone (`ST_DYING`
  until then), since a thread may be running on another hart when the
  end begins. `thread_exit` and `join` are for threads that end alone.
- **futex for waiting**, the Linux shape: the lock is a Rust atomic in
  user memory, and the kernel only sleeps and wakes on its address.
  It reads the word as Rust's `u32`, four trytes low byte first.
- **trystd keeps per-thread words at `tp`** (what `sys` leaves in
  a1..a3), and locks its heap and standard I/O. A dropped `JoinHandle`
  lets its thread run on; its slot and stack are taken back at the next
  spawn or join (`JOIN_POLL`), so the kernel needs no detach.
- **Receive gives the caller's process in `a5`**, so the file server
  keys current directories by process: a thread's relative paths are
  its process's.
- **Later:** threads in `ps` marked as such (they show their process's
  name now, with no pages of their own), futex with a timeout (for
  `Condvar::wait_timeout`), thread-local storage beyond `tp`'s words.

### 2026-11-28 · top gets a modern header, and the kernel three more numbers

Eelco asked for a top header like modern BSD and GNU tops. The header
needs numbers the kernel did not keep, so it gained three, each the
smallest that serves:

- **Per-hart time, `hartinfo` (49, past the numbers NTP and kernel
  threads take).** Each hart counts the ticks it
  ran processes (`ktrap`, beside `PCB_CPU`) and waited in `idle`; the
  rest is kernel. A stretch under way is counted up to the reading, or
  a hart idle across two screens would put its whole wait in the second
  and show more than 100%. The reading carries its own time (`HI_TIME`),
  so shares do not depend on when the tool got round to asking. Rejected:
  a whole user/nice/system/interrupt split as Linux has (no nice, and
  interrupts are short and few), and putting the harts in `info` (its
  buffer would grow by nine records for every caller).
- **Load averages in `info`.** Unix's `calc_load`, rounding up while
  climbing, sampled in `pick` every 5,000,000 ticks, in `LOAD_ONE`
  (3^9) parts: the 15-minute product stays inside a word.
- **Boot time in `info` (`SI_BOOTED`).** Uptime in seconds from the
  real-time clock, the same clock as the time of day, rather than ticks
  read as microseconds, which they are only with `--clock` or a paced
  live console.

top itself moved to Rust over trystd, as userland is meant to. Its first
Rust version cost 25 times the assembly's steps a screen, and three
causes were worth knowing for any Rust program here: a 64-bit division
is a bit-at-a-time helper (`ll$sdiv64`, ~3,000 steps), a `u32` kept in a
struct is four trytes loaded and stored by helpers (`ll$ld4`, `ll$st4`)
on every use, and `String::push`/`core::fmt` cost ~150 steps a byte and
~1,000 a number. Written into one buffer, with the length read once a
call and 32-bit arithmetic, a screen costs about 70,000 steps, against
the assembly's 9,000 and the first version's 250,000. trystd gained
`sys::ticks`, `sys::sleep_until` and `Words::word_i64`/`tryte` for it:
a tick count passes 2^31 after half an hour of a live console.

### 2026-11-28 · vi, a screen editor, with no console changes

Eelco asked for a vi-like editor. `bin/vi.rs` is Rust over trystd: the
file is read whole into a `Vec` of lines and written back whole with
`:w`, through the file server as any program's files are. It has core
vi (normal, insert and `:` modes; hjkl and arrows, words, `gg`/`G`,
`x`, `dd`, `D`, `yy`/`p`, `J`, `r`, `i a I A o O`, a one-level `u`
that redoes when pressed again, counts, `:w [FILE]`, `:q`, `:q!`,
`:wq`, `:x`, `ZZ`, `:N`), not ex's ranges, searches or registers.

- **No raw mode was needed.** The console server already hands each
  key over as typed, without echo (the shell echoes for itself), and
  passes ANSI sequences out untouched; detrytus' live console puts the
  host terminal in raw mode. So the editor needs nothing new from the
  console server or the kernel.
- **Ctrl-C.** The shell makes each program the console's foreground,
  and Ctrl-C would kill the editor with its file unsaved. The editor
  names `NO_FOREGROUND` itself, which any process may, and reads Ctrl-C
  as a key that cancels. A dedicated "raw" call was rejected as more
  protocol for the same effect.
- **Keys are read a byte at a time.** Whatever the editor reads past
  `:wq` would be lost to the shell (tests type a whole session ahead).
  With no way to ask whether more input waits, an escape is the Escape
  key at once; if `[` or `O` follows, the bytes were an arrow's
  sequence, and the editor takes back what the Escape did (insert mode
  resumes where it was). Nothing in normal mode starts with `[`.
- **Size.** The console has no size to ask, so the screen is 24 by 80.
  Asking the terminal (ESC [ 6 n after moving to the far corner) would
  hang when input is a file, as in the tests.
- **Drawing.** Every key redraws the screen into one buffer, written at
  once, numbers formatted by hand, not with core::fmt (top's lesson).
- **Later:** search (`/`), `cw`/`dw` and other operator-motion pairs,
  multi-level undo, asking the terminal its size in a live session.

### 2026-11-28 · Line editing and Tab completion in the assembly shell

Eelco asked for a more usable console before more vi work, Tab
completion first. The shell (`user/sh.s`) now has a line editor: cursor
movement and editing in the middle, the Emacs-style Ctrl keys of bash's
default mode, a 16-line history and Tab completion of commands and
paths (docs/kernel.md, Line editing).

- **Extended in assembly, not rewritten in Rust.** The direction is
  Rust-only, but the shell is a program of the kernel image that init
  starts before any disk program, and its parsing, quoting, pipelines,
  redirections and built-ins are pinned down by its tests. A
  Rust shell is a step of its own, worth taking with the rest of the
  boot path; the editor is about 600 lines of assembly that would carry
  over to it as a design.
- **Only backspace and overprinting.** Moving left is a backspace and
  moving right prints the character there again; a change prints the
  line's tail again and backs up over it. No cursor-addressing
  sequences, so the echo is plain text the tests can read.
- **Tab is not a space any more.** It completes; a pasted tab rings
  the bell. Completion reads directories with `IO_READDIR` and asks
  `FS_STAT` only for the names it prints or completes, to put a slash
  after a directory. It leaves `.` and `..` out always, and other dot
  names unless the word starts with a dot; it does not look inside
  quotes.
- **Limits:** the line is still 60 characters; the list assumes 80
  columns; no reverse search (Ctrl-R) and no history kept across boots.

### 2026-11-28 · Every tool of bin/ in Rust

Eelco asked for the tools that were not Rust yet to be ported. The
assembly and Trice programs of `bin/` (`echo`, `upper`, `wc`, `head`,
`grep`, `cp`, `mv`, `touch`, `ps`, `free`, `uptime`, `uname`, `dmesg`,
`sleep`, `df`, `ping`, `ifconfig`, `host`, `nc`, and the test programs
`hello`, `fail`, `spin`) are now Rust over trystd, with the same
arguments, output and exit codes. `kill` stays assembly: the signals
work rewrites it, with a new `SYS_KILL`.

- **trystd grew what the tools needed, typed**, rather than tools
  calling `sys::call` themselves: `os` (the kernel's reports: `info`,
  `process`/`processes` with a `State` enum, `hart`, `read_log`/`log`),
  and in `net` the IP server's own calls (`config`, `set_config`,
  `set_nameserver`, `ping`). top keeps its own hand-tuned calls (its
  step budget).
- **Four pages, as before.** A process's image shares its page with its
  stack, so an image past about 9,800 trytes takes a fifth page, and a
  heap a sixth. Written the obvious way (`println!`, `Vec` of
  arguments, `&mut dyn Read`), the tools were 12,000 to 17,000 trytes
  and 5 or 6 pages against assembly's 4, and the 81-page test machine
  ran out of memory in three-program pipelines (`xargs < words | wc`,
  rstd's children). core::fmt alone is 6,000 trytes. trystd gained
  `io::Line`, a line put together on the stack with numbers written by
  hand and errors by `Error::description`, and the small tools use it,
  return exit codes, take readers generically and walk their arguments:
  `wc`, `head`, `grep` are about 8,000 trytes, `ps` 5,400, `echo` 3,000,
  all in four pages, and faster for skipping core::fmt's ~1,000 steps a
  number. Rejected: raising the test machine's RAM, which would have
  hidden the cost on every machine. `ping`, `host` and `nc` resolve
  names into a `Vec`, so they keep a heap and are 13,000 to 16,000.
- **Errors say the error.** Where the old tools said "cannot open" or
  "cannot make", the new ones say the `io::Error`, as Unix does: `wc:
  nope: no such file or directory`. Messages that say more than the
  error (`mv: d: cannot move there`, `ping`'s and `nc`'s network
  failures) are kept. A DNS server that ARP cannot find is "the name
  server did not answer", as lib/dns.tc said, not "timed out".
- **ps names the thread states** (futex, join, dying) the assembly
  showed as `?`.
- **`recho` and `rhello` went**: `echo` and `hello` are Rust now.
  `lib/dns.tc` went too, as trystd's `net::lookup_host` is the
  resolver; `lib/io.tc`, `lib/ip.tc` and `lib/start.s` stay for Trice
  test programs (`tests/dnsd.tc`).

### 2026-11-28 · The console's size, as a descriptor call

Eelco asked for the console to report its size. detrytus gained two
console registers, rows and columns (0 when unknown), kept the host
terminal's in a live session and set by `--console-size` in tests.

- **`IO_WINSIZE`, a descriptor call,** not a `CN_` call: a program has
  the console only as its descriptors, and Unix asks the same of a
  descriptor (`ioctl(fd, TIOCGWINSZ)`). Every other server answers an
  operation it does not know with `E_INVAL`, which makes it an
  `isatty` too: `stty size < file` says the size is not known.
- **Asked before each screen, no resize notice.** vi asks once a draw,
  one call, and clears the screen when the size changed; nothing needs
  a SIGWINCH yet.
- **trystd's `io::terminal_size()`** gives `(columns, rows)`, as the
  terminal_size crate does, so Rust code reads as it would elsewhere.
- **`bin/stty` knows only `size`.** The console server cooks nothing,
  so there are no modes to set.

## Signals (2026-11-28)

Signals came before environment variables and shell scripts, at Eelco's
asking, POSIX-shaped but small (docs/kernel.md, Signals). The choices:

- **The kernel keeps one entry point, not a handler per signal.** A
  process tells the kernel which signals it catches and where caught
  signals start; trystd keeps the table of handlers and calls the right
  one. That is three sets and a word per process rather than thirty
  words, and the trampoline is the entry itself, which ends with
  `sigreturn`. Delivery costs `resume` one load and a branch
  (`PCB_SIGNOTE`); everything else is off the hot path.
- **A signal goes to the process, a mask to each thread**, as POSIX has
  it: pending signals live in the process's record, each thread's mask
  in its own, and the first thread that lets a signal in takes it.
  There is no signal to one thread alone (no `pthread_kill`).
- **An interrupted call returns E_INTR, and trystd calls it again.**
  Restarting in the kernel was tried on paper: running a woken call
  again from its saved registers fails for `sleep`, which writes its
  result before it sleeps, and for descriptor calls, which rewrite their
  registers into a `SYS_CALL` that a user may not make. A cut-short call
  had not happened yet, so the library's system-call entry repeating it
  is always right, and gives `SA_RESTART` for every handler. A call a
  server has received (`ST_REPLY`) is not cut short: the server may be
  working on it, and a stale reply could land on the next call. The
  console server ends its own held reads with `E_INTR` at Ctrl-C.
- **kill gained the signal as a third argument** rather than a new call:
  "kill sends signals" is the POSIX shape, and the existing callers were
  few (init, the console server, bin/kill, tests). It answers
  `KILL_CAUGHT` for a process that lives on, which the console server
  needs: one that catches `SIGINT` keeps the console, where one that
  ended gives it back.
- **SIGPIPE is the pipe server's to send**, with the `E_PIPE` reply. The
  shell catches it with an empty handler, since its built-ins write into
  pipelines and a dead shell is worse than a failed write; catching, not
  ignoring, so children start with the default.
- **WAIT_KILLED carries the signal in a1** (was 0), as `WTERMSIG` does.
- **No SIGSTOP/SIGCONT and no signals for faults.** Job control waits for
  a shell that needs it, and a fault still ends the process as
  `WAIT_FAULTED`.

### 2026-11-28 · ntpd's status: a server of its own, and ntpctl

Eelco found ntpd too quiet to tell what it was doing and asked for a
client listing its sources and their latency. ntpd now asks up to four
addresses of its server each round and takes the time from the one
with the shortest round trip, and between rounds serves as `ntp`;
`sbin/ntpctl` asks it.

- **IPC, not a control socket or a status file.** Servers are found by
  name here, so ntpd registers one and waits in `receive` with an alarm
  for its next round, where it slept before. Rejected: a UDP control
  port, as ntpd and chronyd use (it needs the IP server to deliver to
  its own address, and a port to guard), and a file ntpd rewrites
  (stale after a crash or a reboot, and a disk write every round).
- **The answer is text, lines of words**, as chronyc's `-c` output:
  ntpctl and ntpd are separate programs with no shared crate between
  them, and a new field is a new word at the end of a line.
- **Several addresses, shortest round trip wins**, the simplest of
  NTP's selection rules: a pool name gives several servers, and one
  that stops answering no longer stalls the clock. Full NTP's filters
  and clustering stay out.
- trystd's `sys` gained what a Rust server needs, `register`,
  `receive`, `reply`, `copy_out` and `alarm_until`: ntpd is the first
  server written in Rust.

### 2026-11-28 · The shell in Rust, from the disk

Eelco asked for the shell to be rewritten in Rust, the last large
assembly program of userland, with what it does kept and room left for
variables and scripting next. `user/sh.s` is gone; the shell is
`bin/sh.rs`, with its parts in `bin/sh/` (the line editor, the lexer,
running a line, the built-ins), over trystd.

- **On the disk, not in the image.** A program of the kernel image has
  one page for its code, data and stack, and the shell is some 20,000
  trytes of Rust; embedding it would also have meant building Rust into
  every assembled kernel, with core's symbols clashing with the kernel's
  own Rust. Init already starts programs from the disk for `/etc/init`
  through the file server, and the kernel itself boots from the disk, so
  init now starts `/bin/sh` the same way, with "sh" as its argument for
  ps. Without a file server or `/bin/sh` there is no shell: init says
  `init: cannot start /bin/sh` and exits with 1. Before, a shell with no
  filesystem could only run pingpong. Tests that want a shell of their
  own give init a program of the image (`INIT_SH`, 0 for the disk).
- **Five pages, no heap.** The image is over half a page, so it takes a
  fifth page (assembly's took four); everything it keeps is in fixed
  buffers (the line, 16 history lines, tokens), so it never grows a
  sixth. The image's page that `sh.s` held is free RAM now, which pays
  for that, but the file server also maps two more block windows sooner,
  having read the shell's file, and `xargs < words | wc` (xargs with a
  heap, its echo, wc and the shell) no longer fit on 81 pages: on main
  it fitted only because the file server had not grown yet when the test
  ran. Eelco: "the test machine should have enough pages to do anything
  comfortably", so `SHELL_RAM_PAGES` is 243 (3^5) now, which reverses
  the earlier choice to keep it tight to show what costs memory; boot
  touches no free page, so a larger machine costs the tests nothing.
  `bin_disk` is 60 blocks, for the shell's two. trystd gained what that needed without the heap: `process::spawn_file`
  (FS_SPAWN with an argument block) and `spawn_image`, descriptors by
  number (`fs::dup2`, `close`, `is_open`, `set_inherit`),
  `File::read_name`, `env::current_dir_in`, and a `console` module (open,
  foreground).
- **Same keys, words and messages.** The tests of the assembly shell
  pass unchanged but for the disks they boot (they need `/bin/sh` now,
  and `ls /` shows `bin/`). One deliberate change: `|`, `<` and `>` are
  operators wherever they stand unquoted, as in a Unix shell, so
  `hello>out` redirects (the assembly shell only saw words starting with
  them), and a line of redirections alone makes its files.
- **Shaped for what comes next.** The lexer keeps tokens with their kind
  (word, |, <, >, >>) and the spaces before each, so `;`, `&&`, `||`
  and `&` are new kinds there; `Runner::line` runs one pipeline and
  waits, so lists and `if`/`for` call it per pipeline; expansion
  (variables, globbing) goes between lexing and running, and needs the
  lexer to remember which characters were quoted. A shell given
  standard input keeps it, where reading a script (`sh < script`) starts.
- **Still 60 characters a line**, as the tests pin; a longer line is a
  constant now (`LINE_MAX`).

### 2026-11-28 · One Rust for every machine: reproducible builds

`make benchmark` counted different steps on Eelco's Mac (735M) and in
the cloud (731M) for the same trylobite and detrytus: the programs and
the kernel's Rust were built with whatever rustc each machine had, and
a build also carried the machine's paths.

- **The release is pinned.** `rust-toolchain.toml` names 1.100.1 (the
  stable of the day), with `rust-src` and the target, which rustup
  installs on first use. The kernel's crate is in the repository, so
  rustup finds the file there; `tools/fs.py` builds each program in a
  project of its own under the temporary directory, so it copies the
  file in. A rustc that is not the pinned one (a Rust without rustup)
  gets a warning, not an error. CI installs what the file names instead
  of stable. Moving the pin changes the count (1.97.0 counted
  836,498,963, 1.100.1 841,405,340), so it moves in its own commit.
- **No paths of the machine.** rustc writes the source file of every
  place a panic could start into the IR (`Location`), and those strings
  land in the programs' data: `/home/…/trylobite/bin/cp.rs`, and with
  `-Zbuild-std` `~/.rustup/toolchains/<name>/lib/rustlib/src/rust/…`,
  whose toolchain name holds the host. Their lengths move the data, and
  so addresses and relaxation. `tools/toolchain.py` maps the repository
  to `/trylobite` and rust-src to `/rustc/COMMIT` (as rustc's own std
  has it) with `--remap-path-prefix`, in `CARGO_ENCODED_RUSTFLAGS` so a
  path with spaces stays whole. Crate hashes still differ between
  checkouts (cargo hashes the path), but they are only in symbol names
  and change nothing in the image: two checkouts, at different paths
  (one with a space) and with different temporary directories, build
  byte-identical disks.
- **One target directory per release.** Builds picked the newest
  `core-*.ll` by time, so going back to a toolchain whose core was built
  earlier took the other one's core (an undefined symbol). Each rustc
  release and commit builds in a directory of its own now.

### 2026-11-28 · DHCP, telnet and a remote shell

Eelco asked for networking extras: a telnet client, a simple remote
shell, and DHCP.

- **Broadcasts in ipd, UDP only.** DHCP needs a datagram to everyone
  out (255.255.255.255, ff:ff:ff:ff:ff:ff, no route, no ARP) and in.
  ipd takes UDP to 255.255.255.255 as if to its own address, checking
  the checksum over the address the packet carried (`ip_pseudoat`).
  Nothing else to everyone is taken, and the echo service never answers
  a broadcast, so two machines cannot echo each other forever.
- **The client asks from the address it has**, not 0.0.0.0 as RFC 2131
  says. Changing to 0.0.0.0 first would cut off ntpd and everything else
  for the length of the exchange, and with no server at all (loop and
  udp links, CI) the machine would have to put 10.0.0.2 back. Servers
  answer to everyone either way, and detrytus' does not look at the
  source. `dhcp -d` runs from `/etc/init`, which makes the shell pid 9.
- **telnetd connects the shell through pipes**, not by handing it the
  connection directly. Telnet needs CR LF going out and IAC negotiation
  coming in, and the shell should not have to know about either. A
  relay thread each way also lets Ctrl-C reach the remote shell's
  program as SIGINT (to the shell's children, found with `os::processes`),
  while a shell with no child gets the key, which drops the line.
  The shell only touches the console's foreground when its standard
  input is the console, so a remote session does not take local Ctrl-C.
- **Opt-in, since there is no login yet.** `/etc/init` has `/sbin/telnetd`
  commented out, and detrytus' `--forward` only listens on the host's
  127.0.0.1. Users and permissions will give it a login.

### 2026-11-28 · A monotonic clock, and trystd's Instant

trystd had `SystemTime` but no `Instant`: the kernel's only steady
clock was the time CSR, which counts steps, and how many a second
depends on the emulator and on whether the machine is idle. The time of
day is real time but jumps when ntpd steps it. detrytus gained a
monotonic clock (platform.md, The monotonic clock: seconds and
nanoseconds since the machine started, from the host's `Instant`), and
`monotonic()`, call 53, reads it.

- **A system call, not a server**, as `clock`: two loads from the power
  page, with nothing to keep. The kernel adds no offset: nothing may
  step it.
- **Nanoseconds**, as std's `Instant` counts, and Rust's `Duration`
  holds them as they come.
- **`thread::sleep(Duration)` waits real time** by sleeping a tick a
  microsecond, the live console's idle pace, and again for whatever the
  monotonic clock says is left. A kernel sleep on the monotonic clock
  would need a timer on it; the time CSR is the only timer there is.
  Without a live console idle ticks take no time and the loop spins,
  which is why ntpd's poll and top's period stay in ticks: they run in
  every test, where a real-time wait would burn the host's time.
- **`sleep TICKS` stays**; a unit (`2s`, `250ms`, `1.5s`, `us`) asks
  for real time. `ping` reports milliseconds, `uptime` and `top` count
  the uptime by the monotonic clock rather than `clock()` less
  `SI_BOOTED`, and ntpd keeps when it heard from each source as an
  `Instant` and measures round trips by it, so a step no longer needs
  them adjusted. NTP_STATUS still carries Unix seconds, worked out when
  asked.

### 2026-11-28 · Environment variables

Eelco asked for environment variables and shell scripting, the
environment first.

- **The kernel copies the environment at spawn, from where the parent
  says.** A process names its block with a new call, `environ(address)`
  (54), and every spawn copies that block from the parent's memory to
  `V_ENV` in the child, just after the arguments, and makes the copy the
  child's. The other way, an environment argument to `spawnw` and to the
  file server's `FS_SPAWN`, would have changed the file server's
  protocol while it is being rewritten, and every caller; this way the
  file server passes a client's environment on without knowing it
  exists (it already names its client as the parent), image programs
  get one too, and a program that never touches its environment passes
  on what it got, as on Unix.
- **729 trytes (`ENV_MAX`) at most**, a block of `NAME=value` strings
  and an empty one after them, so it needs no list of pointers. It
  shares the half page below the image with the arguments and the
  stack, which keeps some 8,100 trytes; more would cost every process
  stack, and this holds a few dozen variables. A block that runs past
  it is `E_2BIG` (−29), from `environ` and from a spawn.
- **trystd keeps the block on the heap.** `set_var` and `remove_var`
  build a new block and name it; they return `io::Result`, unlike
  std's, since the block can be full. `Command` gained `env` and
  `env_remove`, and looks names up in `$PATH` (`/bin` when it is not
  set, as for programs init starts, which have no environment).
- **The shell keeps its own variables and exports some**, as a Unix
  shell: `NAME=value`, `export`, `unset`, `env`, `set`, `$NAME`,
  `${NAME}`, `${NAME:-x}`, `${NAME-x}`, `${#NAME}`, `$?`, `$$`, `~`,
  `PATH` search and `HOME` for `cd`. An exported variable goes to the
  environment as it changes, so a spawn needs nothing extra. Words keep
  their quotes until a command runs, since a variable can change between
  lexing and running once there are scripts.
- **The shell uses the heap now**: words, arguments and variables are
  vectors, and the lines are 240 characters (`LINE_MAX`). Its image grew
  from some 20,000 to 44,000 trytes, two pages more; the test machine
  has room for that. Built-ins return a status, and `$?` follows Unix:
  127 not found, 126 not a program, 128 + the signal.
- **A new tool, `printenv`**, which says what a program was started
  with: the shell's `env` is a built-in and cannot show that.

### 2026-11-28 · Shell scripting

The second half of Eelco's env vars and scripting: the shell reads
POSIX sh, kept reasonable.

- **A parser and a tree.** `bin/sh/parse.rs` turns tokens into lists,
  and-or lists, pipelines and commands (simple, if, while, until, for,
  case, groups, functions), which `bin/sh/run.rs` walks. A script runs a
  command line at a time, as POSIX shells do, so a syntax error late in
  a file stops it there rather than before it starts.
- **No fork, so things run in the shell.** Built-ins, functions and
  compound commands run in the shell process; one may stand in a
  pipeline, after its programs start, as built-ins already did. `( )` is
  a group like `{ }`, not a subshell. Background jobs are pipelines of
  programs only. `$(...)` sends its output to a file the shell reads
  back (`/tmp/.shPID.N`, or `/` without `/tmp`): a pipe would fill and
  stall a built-in writing to it, with nobody reading yet.
- **Background jobs without a non-blocking wait.** The shell learns a
  job has ended from the process table (its programs are zombies)
  before each prompt, then waits for them, which cannot block. A
  `WNOHANG` for `wait` would be the kernel's way; this needed none.
- **A big stack, switched to in place.** A program's stack is the half
  page below its image, some 8,000 trytes; a recursive function through
  `$(...)` overran it within five levels. The shell first ran in a
  thread with a heap stack, but a thread takes a process slot, shows in
  `ps` and is not where Ctrl-C and the tests look. Now the first thread
  moves its own `sp` to 177,147 trytes of heap (`on_stack` in
  `lib/rust/start.s`, trystd's `thread::with_stack`) and comes back
  after. Functions, `.`, `eval` and `$(...)` nest at most 40 deep.
  trystd no longer zeroes a thread's stack either, only its own words.
- **A kernel bug the thread found.** `bury` handed a child's end only to
  its parent's first thread, so a parent waiting in another thread
  slept for ever once the child ended after its wait began. Any thread
  of the parent waiting for that child gets it now.
- **POSIX where the old shell refused.** An open quote, or a line
  ending in `|`, `&&` or `\`, asks for more with `> `; at the end of
  the input it says `sh: the input ends inside a command`. `$1` is a
  parameter, so `$1x` with none is `x`. The shell's bigger image loads
  more slowly, so test disks grew to 72 blocks and shell images get 4
  million steps by default.
- **Descriptors are few.** A process has nine. Redirections keep what a
  descriptor held in the highest spare one, on a stack, and put it
  back after; nesting runs out at some depth, which the shell says.
- **Quieter statuses.** The shell still says `sh: exit 3` for a command
  typed at the prompt, but not for one whose status is tested (an
  `if`'s or loop's condition, a side of `&&` or `||`, after `!`), nor in
  a script: there a non-zero status is how `grep` or `test` answers.
- **What it leaves out:** here-documents, `` `...` ``, `set -e` and
  other options, `local`, `trap`, `exec`, aliases, and job control
  beyond `&`, `jobs` and `wait`. `$((...))` has no `?:`. The image is
  some 99,000 trytes, five pages more than the environment's shell.

### 2026-11-28 · Timer slices of 10 ms, ended early for sleepers

`top` showed a process that only spins spending about a third of its
time in the kernel. A trace of `spin` (`detrytus run --trace --no-jit`,
PCs counted by label) put it at 352 kernel steps for every 500-tick
slice, 44% of the hart: `ktrap` and `resume` save and restore every
register (about 145 steps between them), and `rk_pick` takes some 150
even on its path for one ready process (the time, the sleeper and load
checks). Making that path shorter could save perhaps half; making the
slice longer saves nearly all of it.

- **`QUANTUM` is 10,000 ticks**, 10 ms at a microsecond a tick, the
  slice classic Unix used (HZ 100). A spinning process now spends 3.5%
  of its hart in the kernel, and `make benchmark` takes 505 million steps
  instead of 841 million (its three Rust programs are busy throughout).
  Interactivity does not suffer in practice: the emulator runs some 80
  million ticks a second, so a slice is well under a millisecond of real
  time, and the live console paces only idle time.
- **A slice ends no later than the earliest sleeper's time.** Only a
  pick wakes sleepers and alarms, so with long slices a busy hart would
  make them up to 10 ms late; `resume` arms `stimecmp` at the earlier of
  the slice's end and `next_wake` (while `sleepers` says one may wait).
  A stale `next_wake` (a sleeper killed early) costs one extra pick.
  `test_a_sleeper_wakes_on_time_beside_a_busy_process` pins it.
- **No fast path in `on_timer`.** Resuming the same process without a
  pick when nothing else is ready would save `rk_pick`'s 150 steps, but
  load sampling and hart leaving rely on a busy hart picking every
  slice; at 10,000 ticks the saving is under 1.5% and not worth the
  second path.
- **Tests that counted on short slices** now say how long they spin in
  terms of `QUANTUM`: pong spins `QUANTUM` rounds (three steps each) so
  the demo is still preempted, the kill test lets its child end first,
  the load test spins a slice past its last period, and the hart that
  comes back in the hot-plug test does so at time 250,000 (it leaves at
  its next pick, up to a slice after being asked) with work lasting past
  it.

### 2026-11-28 · less, find, diff, sort and tar

Eelco asked for a pager and more everyday tools. Each is a Rust program
of `bin/` over trystd, written as the others are (Unix's options in a
small way, `NAME: what: why` on standard error, io::Line, no core::fmt),
and each uses the heap, since each holds a whole input or a list of
paths: six pages while it runs.

- **less takes its keys from the console, not standard input,** when
  standard input is the text (`ps | less`), as Unix's opens /dev/tty: a
  descriptor of its own from `console::open` (`CN_OPEN`). To tell, it asks
  `io::is_terminal(fd)`, which asks IO_WINSIZE: only the console
  answers it, even when it does not know its size, while the file and
  pipe servers say `E_INVAL`. It reads its whole input first, then draws
  each screen as vi does (alternate screen, a buffer written at once),
  and takes the console's foreground so Ctrl-C is a key.
- **sort has its own merge sort.** The slice's `sort_by` (driftsort)
  inlines the comparison into a dozen parts and made sort 26,000 trytes;
  a bottom-up merge sort through a second buffer, also stable, made it
  15,000. `rsort` stays, as the heap's demonstration and the benchmark's
  program.
- **diff is Myers' O(ND)** after the lines both files start and end with
  are set aside, keeping each pass's furthest points for the way back:
  memory grows as the square of the number of changes, fine for the
  files this machine holds. Lines compare by an FNV hash first.
- **find and tar walk with a stack on the heap, not a recursion.** A
  first version recursed with each level's directory open and a
  512-tryte record in its frame; ten directories deep it faulted. A
  process has nine descriptors and the lower half of its page as stack,
  so each directory's names are now read whole and the directory closed,
  and the paths still to visit wait on a Vec.
- **tar writes ustar with a tryte for each byte.** An archive of text is
  then a real tar file once its trytes are bytes (the tests open it
  with Python's tarfile, and extract one Python made). Program files are
  archived raw, trytes beyond 255 and all, which only this tar reads
  back. Each member now carries its file's real mode, owner, group and
  time (a number octal cannot hold goes in base 256, below); find still
  has no -mtime or -perm.
- **tar writes a number octal cannot hold in base 256 (#262).** `octal`
  dropped the high digits of a uid or gid of 8**7 or more, or a size or
  time of 8**11 or more, and wrote the wrong number without a word. Such a field now has 0x80 in
  its first tryte and the number big-endian in the rest, as GNU tar and
  star write it; a number that fits stays octal, so today's archives are
  byte for byte the same. `read_octal` reads both. Only the positive
  form: a negative base-256 number (first tryte 0xff) is refused.
- `bin_disk` is 84 blocks now (70 on main, with dhcp, telnet and printenv) and CI's disk
  100: the five programs take seven blocks more.


## Job control (2026-11-28)

Eelco asked for full job control after the scripting PR gave the shell
background jobs: Ctrl-Z, `fg`, `bg`, `jobs` with `%N`, and the stop and
continue signals under them.

- **A stopped thread parks on its way to user mode.** `PCB_STOP` and
  each thread's note are set, and `rk_signal` (from `resume`) parks the
  thread as `ST_STOPPED` and picks another. Waking blocked threads to
  stop them, as Linux does, would hand assembly programs an `E_INTR`
  they never asked for; a blocked thread stays blocked and parks once
  its call ends. A stopped thread is not cut short by a caught signal
  either: its handler runs after `SIGCONT`. (Superseded 2026-12-04, see
  "Docs and harness fixes from the signalling audit": a caught signal does
  cut short a stopped process's queued call or wait.)
- **Process groups were needed after all.** Without them Ctrl-Z stops
  only the program the shell names, while the rest of a pipeline, or a
  script's children, run on; Ctrl-C had the same gap (it ended a
  pipeline's first program only). The console's foreground stays a
  process number, for compatibility, and stands for the group when it
  leads one. Init's group 0, which holds the servers, is never
  signalled whole: init naming itself would have killed the console
  server.
- **Children join a group from their first instruction.** POSIX shells
  call setpgid in both parent and child; a spawned image runs no shell
  code first, so the parent chooses the group of its next children
  (`setpgrp(PGRP_CHILDREN, ...)`) before spawning.
- **A foreground job starts held.** Even in its own group, a job's
  program could read the console before the shell gave the group the
  console, and be stopped by `SIGTTIN`. Starting them stopped and
  sending `SIGCONT` once the console was theirs lost a Ctrl-Z typed in
  between (the continue undid it), so held is its own flag
  (`PCB_HELD`), lifted by `setpgrp(PGRP_RELEASE, g)`, which leaves a real
  stop alone.
- **`waitpid` is a new call** rather than an option word on `wait`:
  init and many tests call `wait` with whatever `a2` holds. Each stop is
  reported once (`PCB_STOPWAIT`), as WUNTRACED does.
- **A stopped orphan gets `SIGHUP` and `SIGCONT`**, a small form of
  POSIX's orphaned process group rule: there are no sessions.
- **trystd's retry after `E_INTR` reused changed registers.** A
  descriptor call comes back with its registers made a `call`'s, so
  `read` and `sys` called again with garbage, which only showed once a
  stopped reader's read was answered `E_INTR`. Both keep the arguments
  in temporaries now.
- `SIGTTOU` is defined and stops, but nothing sends it: background
  writes to the console are allowed, as with TOSTOP off.

### 2026-11-28 · A B-tree filesystem with metadata

Eelco asked for file times, modes and owners. Porting FFS or ext4 was
weighed against a filesystem of our own after bcachefs (whose move from
C to Rust he pointed at), and he chose Route B: one copy-on-write
B-tree of every record, in Rust (docs/filesystem.md). The choices:

- **One tree, keyed [ino, kind, ...].** Inodes, directory entries and
  extents are items in the same tree, as in bcachefs and btrfs, so a
  file's records sit together, directories have no size limit, and
  there is no inode table or free map to size at format time. Balanced
  ternary keys compare word by word with no sign trickery, and a 6,561
  word block holds hundreds of items, so growth keeps the tree to one
  to three levels on any disk detrytus has. Churn can make four, not
  growth: `delete` never merges leaves, so nodes need not stay half
  full (2026-12-01, "A full disk stops writes, not reads").
- **Copy-on-write, committed by the superblock.** A call copies the
  nodes it changes to free blocks and writes the superblock last, so
  every call is a transaction and a crash leaves the old or the new
  tree, never half. That replaced the old server's "gather everything,
  then change" discipline, which every new call had to get right by
  hand. File data was still written in place, as in most Unix
  filesystems; it is copied on write and checksummed since 2026-12-02
  ("File data is copied on write and summed", below), and spare
  superblocks came with the root table.
- **No free map on the disk.** Mounting walks the tree and marks what it
  reaches. The walk reads each node once, and only nodes: data
  blocks are counted from the extents. A map that could disagree with the tree is gone, along
  with the code to keep it right. Blocks freed by a call stay in use
  until its commit.
- **One crate for the format, shared by the server and the host tool.**
  `lib/rust/tryfs` is `no_std` with a `Store` trait: the file server's
  store is its block windows, the host's a whole image in memory. The
  Python disk tool became a front end over a Rust program, so the
  format is implemented once and the tests read disks through the same
  code that wrote them, with an fsck (`check`) on every load.
- **The file server in Rust, in four pages.** `user/rust/fsd` replaced
  `user/fsd.s`'s logic, leaving that file as stubs. It needed a kernel
  image to hold programs of more than one page (`IMAGE_PAGES`), and a
  stack check in the build (`tools/server.py`), since an inlined call
  chain overflowed the stack below `V_USER` silently at first. It is
  slower per call than the assembly was, and that shows: a process
  busy for long is interrupted every `QUANTUM` (500 ticks then) at several
  hundred steps each, so a slow server pays twice. Caching the last
  inodes and extents, u32 division, fewer key copies, node sums and the
  leaf search in assembly (through hooks on the crate's `Store` trait,
  so the host keeps the Rust), names unpacked from a word's trytes, the
  server's state in its heap and same-sized records overwritten in place
  brought a small read from about 70,000 steps to about 11,000, a
  243-tryte write from 240,000 to about 140,000, a stat from 145,000 to
  54,000, and the server's share of booting the shell from 1.56 million
  to well under 675,000.
  With the longer timer slices (`QUANTUM` 10,000), booting the shell
  build takes about 1.43 million steps against 1.17 million with the
  assembly server, but `ls bin`, a readdir and a stat for each of some
  fifty programs, takes 5.5 million against 2.4: a stat is still
  slow. The tests' step budgets grew, and CI's shell session, which
  lists /bin, needs more than detrytus' default 10 million.
- **Relatime.** Reading moves the access time only when it is no later
  than the last change, as Linux's relatime does but with no 24-hour
  rule, and best effort on a full disk, so reads do not write the disk
  (2026-12-01, "A full disk stops writes, not reads").
- **No permission checks yet.** Mode, uid and gid are stored, shown and
  set (`chmod`, `chown`, `utimes`, FS_PROTOCOL 4), but there are no
  users to check them against.

### 2026-11-28 · fsck inside the machine, and /sbin

Eelco asked for an fsck that runs inside the machine, and for the
system's programs to start living apart from the user's.

- **fsck reads the disk itself, read-only, through the disk server.**
  The file server keeps the disk, so fsck could have been a call to it,
  but the checker (`tryfs::check`) needs a heap and `core::fmt`, and the
  file server is held to four pages. Reading blocks from `disk` into
  fsck's own block windows costs the server nothing. The checker moved
  from tryfs's `std` feature to a new `alloc` one, so `sbin/fsck.rs` runs
  the same code as `tools/fs.py check`.
- **A snapshot for free from copy-on-write.** Nothing a superblock's
  root reaches is written over until a newer superblock is on the disk,
  so if `SB_SEQ` is the same before and after the check, every node read
  was the committed tree's. If not, fsck checks again, up to three
  times. File data is copied on write too (2026-12-02), and the checker reads
  none.
- **No repair yet.** Repairs must go through the file server, which
  holds its own counts and free blocks in memory; that is a larger
  change, listed in docs/filesystem.md's Later.
- **fsck is about 58,000 trytes**, three pages, well past the
  ~9,800-tryte guide for tools: it is run alone, by hand, never in a
  pipeline, so its size costs little.
- **/sbin.** `sbin/` holds the daemons `/etc/init` starts (`dhcp`,
  `ntpd`, `telnetd`, `httpd`) and the machine's admin tools (`fsck`,
  `ifconfig`, `ntpctl`); `tools/fs.py put` and the tests put a program
  from a directory named `sbin` in `/sbin`. With no users, everyone is
  the administrator, so the default `PATH` is `/bin:/sbin`, in the shell
  and in trystd's `Command`, and Tab completes from every `$PATH`
  directory.
### 2026-11-28 · Users in the kernel

Eelco asked for Unix users and permissions. The first part is the
kernel's: who each process is.

- **Unix's three ids, not one.** Each process has a real, an effective
  and a saved user id and the same for groups, with setresuid's rules
  (`setuid(r, e, s)`, `setgid`), so that a setuid program can drop to
  the user who ran it and come back, and a login program running as
  root can become anyone for good. A single id would have done for
  login alone, and made `passwd` (setuid root) impossible.
- **Supplementary groups, a fixed nine.** In the record, as the
  descriptors are: no allocation in the kernel, and nine is plenty for
  a machine with a handful of users.
- **The kernel checks only kill.** Files are the file server's, so it
  asks the kernel who a caller is (`getcred`, which reads any living
  process, as ps on Unix may) and decides itself; the kernel's own
  rules are Unix's for signals (`KILL_ANY` reaches your own processes,
  or any for root) and root for `setgroups` and a setuid start.
- **Setuid through spawnw.** The file server starts every program file
  for its client with `spawnw`, so a run-as user in its spare `a5` is
  where the setuid bit takes effect, with no window in which the child
  runs as the wrong user, since the call holds the kernel lock until
  the child is set up. Only a root caller may pass one.
- **Root by default.** Init's record starts zeroed, so it and all it
  starts are root, and the shell on the console stays a root shell, as
  before: tests need no login. Names live in /etc/passwd and
  /etc/group, which the kernel never reads, and `ps` shows a number
  where there is no name.

### 2026-11-28 · The file server checks permissions

The second part of users: the mode, owner and group every inode has
had since the B-tree are now enforced, by the file server, as Unix
does (docs/filesystem.md, Permissions).

- **The server asks the kernel each call.** A `getcred` per file call
  is a few hundred steps against tens of thousands for the call
  itself, and it is never stale: a process that changes its ids is
  checked by the new ones at once. Descriptor calls ask nothing, since
  the check was at `open`, as on Unix; that is also what lets a
  setuid program hand a file it opened to its child.
- **The walk checks each directory.** `tryfs`'s `walk_path_with`
  takes a test for each directory it searches, so search permission
  is checked where the names are looked up, with no second walk; the
  host tool keeps the plain walk and checks nothing.
- **What is made is the caller's.** `Fs::owner`, set per call, stamps
  new inodes; the mode is still the fixed 0o644 or 0o755, as there is
  no umask yet.
- **Programs need an x now.** The host tool makes program files 0o755
  (`MODE_PROGRAM`), and `cp` keeps a file's permissions, so a copied
  program still runs; root needs any x bit to run a file, as on Unix.
- **Sticky directories** cost a few lines and make a shared `/tmp`
  safe, so they are in; setgid directories and programs are not yet.

### 2026-11-28 · ssh, sshd and a library of audited crypto

- **No crypto of our own.** `lib/rust/trycrypto` re-exports crates.io
  crates with audits behind them, all `no_std` with default features
  off: RustCrypto's sha2, chacha20 (`legacy`, for OpenSSH's 64-bit
  nonce), poly1305, hmac, pbkdf2, base64ct and subtle, and dalek's
  curve25519, x25519 and ed25519. Its `Cargo.lock` pins all 36
  packages, which `tools/fs.py` copies into each program that names a
  library, and the build stays reproducible with the pinned rustc and
  the cargo home remapped. compiler_builtins' IR stays out, as before.
- **One modern suite**: curve25519-sha256, ssh-ed25519,
  chacha20-poly1305@openssh.com, with OpenSSH's strict key exchange
  (sequence numbers reset at NEWKEYS, against Terrapin). No RSA, no
  NIST curves, no CBC or CTR modes, no separate MAC: less to get wrong
  and less to fit in nine blocks.
- **Size.** A program image is at most 177,141 trytes; sshd is about
  161,000 and ssh 159,000. sha2's compact backend
  (`--cfg sha2_backend_soft="compact"`, unrolled SHA-512 was 84,000
  trytes alone) and opt-level z for the crates made it fit. Most of the
  rest is curve25519's scalar code (`Scalar29::mul`, `reduce`,
  `montgomery_mul`); a cheaper 64-bit multiply in `detrytus ll` is the
  next place to win room.
- **Entropy from the host.** detrytus' entropy CSR became a uniform word
  from the host's `/dev/urandom` (detrytus#88; `run --seed N` keeps the
  old repeatable stream), and `random()`, call 63, gives 32 bits of it
  by rejection. A kernel pool that mixes it with other noise is a
  thread of its own; it can change `sys_random`'s body without
  touching the call.
- **A process per connection.** A process has nine descriptors, and a
  session with its pipes, the connection and the waiter's needs used
  them up, so sshd's listener starts `sshd -i` with the accepted
  connection as standard input (made inheritable first: ipd marks
  accepted connections not to be). For the same reason a session's
  standard output and error share one pipe. Both ends catch SIGPIPE.
- **OpenSSH's sshd gives a session no window until its program
  starts**, and sends the window adjustment before saying the shell
  started; the client takes window adjustments wherever they come.
- **root only, by key**, until the users thread brings accounts and
  passwords; the client already offers a typed password to servers that
  take one, such as the host's.

### 2026-11-28 · Logging in

The third part of users: passwords, login, passwd and su, and telnetd
asking who is there.

- **No crypto of our own.** Eelco: "you should not roll your own
  crypto". The hash is PBKDF2-HMAC-SHA-256 from the RustCrypto crates
  (`pbkdf2`, `hmac`, `sha2`) that trycrypto, the ssh work's library,
  locks; trycrypto::password only formats it, as passlib's
  pbkdf2_sha256 does, so the host's Python hashlib makes the same
  hashes for tools/fs.py and the tests. Argon2 would be the modern
  choice, but its memory cost is the point of it and a page-poor
  ternary machine is the wrong place for it; PBKDF2 needed nothing new.
- **2,000 rounds.** Each round is two SHA-256 compressions in an
  emulated ternary machine; the rounds are stored in each hash, so a
  faster machine can raise the default without old hashes going bad.
- **/etc/shadow, mode 600.** The hashes are kept from /etc/passwd,
  which everyone reads, as on Unix; passwd and su are setuid root
  (4755, set by tools/fs.py for a fixed list) to read and write it.
- **A session in a process of its own.** A child inherits all three
  ids, the saved one too, so a login that set its effective id and
  spawned the shell would hand the shell a way back to root. At the
  console, where login stays root to ask again, it starts
  `login -s NAME`, which becomes the user for good and runs the shell;
  over telnet login does that itself, being done with the session.
- **The console stays root's shell by default.** An /etc/init line
  `login` switches it, so the tests and a new disk behave as before.
  Root has no password on a new disk, and login refuses passwordless
  users over telnet, so enabling telnetd in etc/init lets no one in
  until someone runs passwd.

### 2026-11-28 · A kernel entropy pool

Eelco asked for the "defense in depth" route to randomness: not
programs reading the entropy CSR through the kernel, but a pool as
Linux keeps one, so that keys stay good even if the hardware source is
weak or seeded.

- **In the kernel, not a server** (Eelco's choice). Only ring 0 reads
  the `entropy` CSR and sees when interrupts come, and randomness must
  work from boot and survive any server dying. Zircon keeps its CPRNG in
  the kernel for the same reasons.
- **No cryptography of our own.** ChaCha20 and SHA-256 are RustCrypto's
  `chacha20` and `sha2` crates, the releases lib/rust/trycrypto locks;
  `tools/kernel.py` now passes the IR of the kernel crate's
  dependencies to `ll`. The design is Linux's: fast key erasure for the
  generator, reseeds at 1, 2, 4 ... 64 second intervals from the old
  key, the events and fresh CSR words. It costs some 5,000 trytes of
  kernel code.
- **Events are xored into a ring, not hashed.** The first version
  hashed each batch of eight interrupts into a SHA-256 input pool from
  the interrupt path: some 80,000 steps with interrupts off, enough
  to make a ping to the machine's own address time out. The ring only
  collects; the hash at the reseed mixes. Xoring in values an attacker
  knows takes nothing from what the ring already holds.
- **Seeded at the first draw, not at boot.** A reseed is five SHA-256
  blocks, some 100,000 steps; at boot it pushed the hot-plug tests'
  events to a point where boot had not finished.
- **The CSR is where real hardware plugs in.** On an FPGA a noise
  source sits behind the same CSR; a second source would call
  `random::stir`.
- **Tests repeat with `--seed` and `--clock`** and a fresh copy of the
  disk (a run writes to it, and another disk is other disk interrupts).

### 2026-11-29 · sshd for every user, by key or password

sshd took root alone, by key. Now any user of `/etc/passwd` signs in.

- **Passwords are login's.** sshd checks them with trycrypto::password
  against `/etc/shadow`, as login and su do; nothing new under it.
  Like `login -r`, a user with no password cannot sign in with one.
- **Root by key only**, OpenSSH's default (`PermitRootLogin
  prohibit-password`): a remote root password guess never helps.
- **No account oracle.** A name that is no user's, root's password
  and an empty hash all run PBKDF2 against a fixed hash of zeros, so
  each refusal costs about as long as a wrong password (~95M steps).
- **Per-user authorized_keys**, `%h/.ssh/authorized_keys` by default;
  `-a` takes OpenSSH's AuthorizedKeysFile tokens. The file must be the
  user's or root's and not group or world writable (StrictModes), or
  it counts for nothing and sshd says why on its standard error.
- **The connection's process becomes the user.** `sshd -i` already
  ran one process per connection, so after authentication it drops to
  the user (groups, gid, uid, all three of each) before the session
  starts: nothing the client sends after that reaches a root process.
  The listener stays root. The shell is the user's, from `/etc/passwd`,
  with USER, LOGNAME, HOME and SHELL, in their home.
- **Size.** sshd is now 176,387 trytes of the 177,141 a program may
  be: pbkdf2/hmac and the passwd reader cost ~14,700. The next change
  to sshd needs room first: a cheaper 64-bit multiply in `detrytus ll`
  (curve25519's scalar code is most of it), or a larger program limit.
### 2026-11-29 · Programs of any size

Eelco: trylobite should be modern, and its limits felt self-imposed.
The first to go was the program size: nine blocks (177,141 trytes),
what the file server's nine windows held at once, which `sshd` had
nearly reached.

- **Loaded in rounds, not through more windows.** `spawnw` takes what
  the caller's windows hold and leaves the process `ST_LOADING`; the
  caller reads the next blocks into the same windows and hands them over
  with `loadw` (64) until the image is in, and the process starts. RAM
  for the file is never held twice, the windows stay the file server's
  cache, and the caller needs no more windows for a larger program. The
  model is Fuchsia's: make the process, fill its memory, start it. A
  process that is still loading cannot run, is not woken by signals
  (`interruptible`), can be killed, and ends if its loader does
  (`loader_ended`, from `wait::bury`).
- **The heap starts after the image**, as Unix's break follows the
  program's data, so an image may take any number of pages; `brk`
  checks against the top of the leaf table (`USER_TOP`) only, and
  `brk(BRK_QUERY)` is how a program finds the start (the file server
  did not ask before). The block windows and device pages moved to the
  bottom of the leaf table (`V_BLOCK` = leaf entry `-LEAF_HALF`), out of
  the image's and heap's way.
- **The leaf table is the record of a process's pages.** `PCB_XPAGES`
  and `PCB_WINS` are gone: `user_at` reads the leaf entry for any
  address in the process's half of the mid table, `release` walks the
  image, heap and window entries, and `PCB_MAPPED` counts pages for
  `ps`. The record is 18 words smaller.
- **The limit is now the address space**: `LEAF_HALF` (3,280) pages
  above `V_USER` for image and heap together, some 64.6 million trytes
  (`E_2BIG` past it). More would mean a process with several leaf
  tables, which is a larger change.
- `detrytus ll` emitted an `addi` with an offset past 16 trits once
  `user_at` subtracted the address space's base (detrytus#89).

### 2026-11-29 · A stack that grows, and room for arguments

The stack shared the lower half of a process's own page with its
arguments (`ARG_MAX` 243 trytes) and environment (`ENV_MAX` 729): some
4,000 trytes, and a deep recursion or a large local array ran into
them.

- **Laid out as Unix's exec does.** The environment goes at the very
  top of the stack (just below `USER_SP`, the image's first tryte), the
  argument strings below it, `argv` below those, and `sp` starts below
  `argv`, a multiple of `SP_ALIGN` under `USER_SP`. A process starts
  with `a2` = its environment, which trystd's start code keeps (there
  is no `V_ENV` or `V_ARGV` any more).
- **Pages come as the stack reaches them.** Leaf entries -1 down to
  `STACK_LEAF` are the stack's reach (some 3,260 pages, above the block
  windows and device pages and an unmapped guard page). A load or store
  page fault there maps every page from the lowest the process has down
  to the faulting one and the instruction runs again (`rk_fault`); so
  does a kernel copy (`user_at`), so a `read` into a large buffer on the
  stack works as a store would. `PCB_STACK` counts them; they go back
  with the rest.
- **No `ulimit -s`.** Linux limits growth to `RLIMIT_STACK` and only
  near `sp`; here the reach itself is the limit, and a wild pointer into
  it costs pages, not a fault. The machine's RAM and the free count
  check bound it.
- **`ARG_MAX` and `ENV_MAX` are 59,049** (3¹⁰) each: the strings are no
  longer squeezed into half a page, and spawnw reads the parent's block
  across pages. `xargs` now runs a command once for most inputs.

### 2026-11-29 · Bigger kernel tables

The process table lived in the kernel's one data page, so `NPROC` was
27, and the records' fixed offsets held `NDESC` 9 descriptors and
`NHANDLE` 27 handles; the file server kept `NFILE` 27 files open. A
modern system runs hundreds of processes and lets each open many
files.

- **The table has pages of its own.** `rk_page_init` takes them right
  after the program images, one run of the direct map, clears them and
  leaves `procs_at`, `epochs_at` and `seen_at` in the data page saying
  where the table, each slot's epoch and each hart's seen epochs are.
  243 records of 2,535 trytes and the epochs take 32 pages.
- **243 processes, 81 descriptors, 243 handles, 243 open files.** Fixed
  sizes still, as Eelco chose over tables that grow: a table that grows
  needs a kernel allocator for records and everything that walks the
  table to follow it, for a limit few will reach. `PCB_NOTES` moved
  from its fixed place below `PCB_TURN` to after `PCB_SIGNALS`, where
  it may be `NPROC` trytes long.
- **Handles are counted, not searched for.** Closing a descriptor used
  to walk every descriptor of every process to see whether its handle
  was still named, and a process's end walked them all again: with
  243 × 81 descriptors that was some two million steps per process
  ended. Now each server's record counts the descriptors naming each
  of its handles (`PCB_REFS`) and in all (`PCB_NAMED`), as Unix counts
  references to an open file; at 0 the server gets `NOTE_CLOSED`, and
  a server's end looks for descriptors naming it only if some do.
  `rk_page_init` does not clear the table's pages either: RAM is zero
  from reset, and clearing 32 pages cost boot millions of steps.
- **A run queue and a sleepers' list.** `rk_pick` walked the table from
  the last process to the next ready one, and the clock walked it for
  sleepers and alarms, on every switch: with 243 slots a sleeper woke
  thousands of steps late. Now the ready wait in a ring in turn
  (`PCB_QUEUED`; a preempted process goes to the back, after any
  sleeper whose time has come) and those that sleep or have an alarm
  are on a list (`PCB_LISTED`), both in the table's pages.
- **An idle hart leaves the last address space.** A hart waiting for
  work kept the page tables of the process it ran last; once that
  process ended on another hart, its tables were free pages, and the
  hart's next walk faulted in the kernel. The process table in the
  kernel's own page always hit the TLB and hid it; in pages of its own
  it showed on three harts. `idle` now switches to `PTBR_BOOT` first.
- **The servers stop walking every slot on every event.** The network
  server counts the sends and receives it holds, and the IP server
  notes whether any receive or connection call waits, so neither looks
  through `NPROC` entries when nothing waits there.
- **The pipe server's buffers are its heap.** With `NHANDLE` 243 it
  has 121 pipes of 729 trytes, too many for its image's page; it asks
  `brk` for them as it starts. So does the IP server for its
  per-process tables; the others' still fit their pages, and each
  server now asserts that its image does (the IP server, the build's
  last section, had overflowed its page without a word).
- **Tests.** Machines get the table's pages on top (`TABLE_PAGES` in
  tests/kernel.py; `Run.procs()` finds the table), `run` allows 20
  million steps, and tests that filled the old tables (every slot,
  descriptor, handle or file) now fill the new ones.

### 2026-11-29 · Tests that keep every worker busy

CI took 25 minutes for a suite whose work, spread evenly, takes six.
`--dist load` gave one worker all twelve `test_ssh.py` tests in one
chunk, and the other three idled for most of its 575 seconds.

- **`--dist worksteal`**, passed by CI (`pytest -n auto --dist worksteal`;
  not in `addopts`, which would make `pytest -p no:xdist` fail on an
  unknown option): a worker that runs dry takes tests from the tail of
  another's queue.
- **The slow modules start first** (`SLOW_FIRST` in `tests/conftest.py`,
  `test_ssh`, `test_login`, `test_harts`, `test_boot`; refreshed at detrytus
  f31c9b6, whose 3-hart fix took telnet and crypto out of the slow set),
  and only under
  xdist (the worker's `workerinput`), so a plain `pytest -x` keeps the
  files' order. What happens: worksteal gives each worker a contiguous
  slice of the collected order and steals from the tail of the others',
  so the slow tests head the first workers' slices, and the short tests
  behind them are what the rest steal. It is not an even spread of the
  slow ones (that was measured and was worse), and slow tests still
  start late in a run; it evens out the end, 657 s against 710 s in
  review's measurement. A short list kept by hand, rather than a marker
  on each test or recorded timings, because a marker would have to be
  added to every new slow test and timings need a cache CI does not
  keep; the cost of a stale list is only the old order, and
  `tests/test_ordering.py` fails if a name is not a module any more.
  Refresh it from `--durations`.
- Nothing is skipped or loosened: the same tests run, in another order,
  and they were already independent of order under xdist.

### 2026-11-29 · CI keeps the detrytus it built

"Install detrytus" built it with cargo on every run, 55 to 94 seconds.

- **It is cached** (`actions/cache`), in `~/.detrytus` (`tools/install-detrytus
  --root`), keyed on the runner's OS, `detrytus.rev`, `rust-toolchain.toml`
  (the Rust it is built with) and the install script. A new pin is a new
  key, and there are no `restore-keys`, which would restore another
  pin's binary: moving the pin always rebuilds.
- **The binary the tests use is the one cached**: the directory is put
  first on `PATH`, and "Check detrytus" fails the job unless cargo's own
  record of the install (`~/.detrytus/.crates.toml`, which a hit restores
  with the binary, `?rev=<sha>#<sha>`) names `detrytus.rev`, and
  `command -v detrytus` is that directory's. The record is cargo's, not
  something the workflow writes from `detrytus.rev`, so a wrong
  restore does fail it. The program cache's keys already hash the binary
  (`tools/fs.py`).
- Not testable from here: the first run after this change builds and
  saves, the next on the same pin shows "Cache hit" and a skipped
  "Install detrytus".

### 2026-11-29 · `make` and the tests share one program cache

CI's "Use files from the shell" step spent 72 of its 75 seconds in
`tools/fs.py new ... bin/*.rs`, building all 61 programs again, minutes
after the tests had built and kept the same ones (`~/.cache/trylobite`).

- **The digest and the cache moved to `tools/fs.py`** (`build_key`,
  `built`, `CACHE`), where the build they describe is, and
  `tests/kernel.py` imports `built` from there: one decision, one place.
  Their keys change once, because `tools/fs.py` is one of the inputs.
- **`put` uses `built` for the files of `bin/` and `sbin/` only.** The
  key hashes the source, its directory of parts, `lib/`, `include/`, the
  toolchain pin and `detrytus.rev`, and the detrytus binary. That covers
  everything those programs include; an arbitrary file given to
  `tools/fs.py put` may include others, and is built each time, as
  before. A stale program is therefore never used: a changed source,
  library, pin or detrytus is another key (`tests/test_program_cache.py`
  changes each and checks the program is built again). The key is taken
  again after the build, and a program whose inputs changed meanwhile is
  returned but not kept: an edit that landed mid-build would otherwise
  be cached under the old source's key.
- **CI's "Programs built before" key** also hashes `tests/*.rs`, `*.s` and
  `*.tc`, which the tests build into the same cache now.

### 2026-11-29 · Every program is built before the workers start, in parallel

The controller built the 61 programs of `bin/` and `sbin/` one at a
time (70 seconds cold), and left the test-only ones (`tests/*.rs`,
`dnsd.tc`, `crash.s`) to the first test that used one: 20 to 40 seconds
of cargo inside that test's timing, and two workers could build the same
one at once.

- **`prebuild(sources, jobs)`** (`tests/kernel.py`) builds `bin_sources()`
  and `own_sources()` (every source directly in `tests/`: a glob, so a
  new test program is covered without a list to keep) through `built`,
  so the cache keys and its atomic write are unchanged. The crypto
  programs go first, since they take longest.
- **A pool of processes, not threads, each with its own
  `TRYLOBITE_RUST_DIR`** (`build0`...), because builds that share a
  target directory clean each other's IR away (`rust_ir`). The cost is
  that each directory builds core once; the directories stay between
  runs, as a worker's did. Workers now build no Rust, so theirs stay
  unused when everything is prebuilt.
- **At most `PREBUILD_MAX_JOBS` (4) processes**, however many workers:
  each slot's directory is 270 to 295 MB kept for good (core and alloc
  built for the target) and runs a rustc with threads of its own, so more
  of them on a large machine cost disk and memory for little time.
- With one process (`-n 1`) it builds serially in the controller, as
  before; without `-n` nothing is prebuilt, as before.
- A program that does not build stops the run with its error, before
  any test (`pytest.exit`), rather than failing the first test that
  needs it.

### 2026-11-29 · bin_disk starts from a copy

`bin_disk` cost 0.9 to 1.1 seconds a call, about 519 calls a run (16% of
the suite's summed time): a `tryfs` process for each of the 61 programs
and the directories, every time.

- **The /bin and /sbin image is made once per process for each disk size
  asked for** (`_system_image`, keyed on `blocks`, since the filesystem's
  size is fixed when it is made) and each call starts from a copy of its
  bytes; its texts, programs, `/etc` and users are still written per
  call. A warm call dropped to a few milliseconds, 0.13 s with users
  (their password hashing).
- **Nothing read the timestamps this changes.** The image's files are
  stamped when the template is made, not when each disk is. A grep of the
  tests found none that look at the time of a file in /bin or /sbin:
  `ls -l` tests strip the time or match the mode only, and tests that
  need a time set it (`utimes`).
- `tests/test_bin_disk.py` pins the result against the file-by-file
  construction (every path's type, mode, owner, contents and the free
  blocks, three shapes), and that one disk's changes do not reach the
  next; it fails if the template ignores the size.

### 2026-11-29 · Rust is built in a directory for each checkout

The Rust work directories (`rust_ir`) were named by user and slot
(`trylobite-rust-<uid>`, `-gwN`, `-buildN`), and the `Cargo.toml` in
them names one checkout's sources by absolute path. Two checkouts of
the repository on one machine (agents' worktrees) building at once could
compile each other's source and keep it under their own key, and the
fallback to the newest `<crate>-*.ll` by time could pick another build's
IR.

- **`fs.rust_work_dir(slot)`** puts a digest of the checkout's path in
  every name (`$TRYLOBITE_RUST_DIR` still overrides, as the tests' slots
  do through it). Old directories in the temporary directory are
  orphaned: delete `trylobite-rust-<uid>*` without the digest.
- **`rust_lock`** holds the directory from `cargo clean` to the end of
  `detrytus ll` (an `flock`), so a second build in it, another run of the
  same checkout, waits instead of cleaning the IR away.
- **`find_ir`**: a crate cargo named by hash gets only that hash's IR, or
  none. The program itself has no hash (its staticlib's file has none),
  so it still takes the newest IR of its name, but only one written since
  this build started. The same six programs build to the same bytes with
  the old and new lookup.
- **The kernel's and file server's builds too**: `tools/kernel.py` and
  `tools/server.py` built in `trylobite-kernel-<uid>` and
  `trylobite-fsd-<uid>`, with the same problem. The naming and the lock
  are one helper now, `toolchain.work_dir(kind, slot, root)` and
  `toolchain.locked(dir)`, which `fs.rust_work_dir`, the kernel's and the
  server's `work_dir` use; both builds hold the lock from `cargo clean`
  to the end of `detrytus ll`. `trykern.s` and `fsd-rust.s` built in the
  new directories are byte-identical to the old ones.

### 2026-11-29 · Removing the per-checkout Rust directories

The directories `work_dir` names (the programs', the kernel's, the file
server's, a slot each for test workers and prebuild processes) are about
1.9 GB for a checkout and are never removed. `make clean-rust`
(`tools/clean-rust`, over `toolchain.checkout_dirs`) removes every one
of this checkout's and no one else's, and AGENTS.md says to run it
before removing a worktree. The older directories without a digest in
the name are unused and can be deleted by hand; nothing here deletes
them.

### 2026-11-30 · /etc/init starts sshd, not telnetd

A new `disk.img` started `sbin/telnetd` on port 23 and had `sbin/sshd`
commented out, so the remote login on by default sent passwords as
typed. `etc/init` now starts sshd and has telnetd commented out. sshd
takes process 9, as telnetd did, so the shell is still 10. On a disk's
first boot sshd makes its host key, `/etc/ssh/ssh_host_ed25519_key`,
in the background; the console is not held up by it.

Started at every boot, the listening sshd showed what it cost: it read
the host key only to drop it, and reading one derives the public key, a
scalar multiplication of some 6.6 million steps. On one hart that
starved the rest long enough for `ping` to time out in CI's loop-link
step. The listener now only makes the key when there is none; each
connection's `sshd -i` reads and checks it as before. sshd's work at
boot is some 21,000 instructions. CI's shell step, the disk's first
boot, gets `--max-steps 200000000` for the key (about 62 million steps
in all), and the loop-link step, already at 9.9 of its default 10
million, gets room too.

### 2026-11-30 · The heap merges freed blocks in batches

`heap::give` walked the address-ordered free list from its head to put
each block back. rsort drops its 10,000 strings in sorted order, which
is scattered in memory, so the list grew to thousands of pieces and
each free walked them: about 218M of the 656M rounds of `make
benchmark` on 3 harts (a Sherlock census), and nothing overlaps it,
since the next stage sees end of input only when rsort exits.

A freed block now goes on a second list, `PENDING`, at no cost. The
next `take` or `take_at` sorts it by address (a merge sort of the links,
no memory) and merges it into the list in one pass that stops after its
last block, joining touching neighbours. The list that pass leaves is
the one eager merging would have left (the free intervals, each as
large as it can be), so where an allocation lands is unchanged; only
the cost moves. Freeing N blocks together is N log N; a free followed
by an allocation walks as far as before. Size classes or a tree would
also have done it, but would have changed where blocks land and the
memory a program uses. `tests/test_heap.py` checks both properties;
before, twice the blocks cost 5.6 times the steps.

`make benchmark`: 830,352,027 → 645,811,971 steps on 1 hart (−22%),
655,932,476 → 436,648,514 on 3 (−33%); instructions 810.2M → 613.2M on
3. Host time on 1 hart −15%. On 3 harts host time rose about 10%: the
rounds removed were rsort running alone, which detrytus batches, and
the rest overlaps more (1.40 instructions a round, from 1.24), and a
round with two harts running costs the host about 3x.

### 2026-11-30 · sshd makes its host key for its first client

Making the host key at boot, as the entry above had it, cost some 60
million steps on a new disk's first boot, and a scripted session (the
README's first example, `detrytus run --input`, capped at 10 million
steps) ran out before the shell got through it on one hart. The
listening sshd now makes the key when its first client connects, before
starting that client's `sshd -i`, so two first clients cannot make two;
the client waits for it once. Boot does no key work at all, and CI's
shell step is back to its 50 million.

### 2026-12-01 · umask kept by the file server

- **In the file server, not the kernel.** The file server already keeps
  each process's current directory, learns of a process's end, and is
  where `spawnf` makes a child, so the umask rides on all of that. The
  kernel would have needed a process-record field, a system call and a
  register for a value only the file server reads. It is the same
  per-process state as the cwd, with the same lifetime.
- **0o022 for a process the server never saw.** A child of `spawn` (the
  kernel's, from an image) or of a `spawnw` caller other than the server
  has no inherited mask, and an empty slot must mean something safe:
  0o022, Unix's usual default, so such a process does not make
  group-writable files. A server restart resets everyone to it, as it
  resets every current directory to the root.
- **`KEEP_ID` is the read.** `umask(KEEP_ID)` returns the mask and
  changes nothing, as `chown` uses it for "leave this one", so a
  caller need not set a mask to read it (Unix's set-and-restore, which
  races with anything else making files in the process).
- **A program makes its own-use files with the mode it wants.** Any
  program inherits its caller's umask, setuid or not, so a file it
  makes for its own use (passwd's `/etc/shadow.new`, an ssh key, the
  shell's `$(...)` file) is created with that mode, 0o600 for a private
  one, not chmodded to it afterwards: a chmod leaves a window, and a
  descriptor taken in it is checked only at open, so it outlives the
  chmod. A public own-use file (`known_hosts`, a `.pub`) asks for 0o644,
  a cap, so a caller whose umask is 0o002 does not get a group-writable
  one.
  The same holds for any copy of a file: `cp` and `tar x` open the new
  file with the source's (or member's) permission bits, `& 0o777`, so
  setuid, setgid and sticky are dropped at creation. A chmod follows the
  data: for cp it restores the bits whole (the umask took a share at
  creation) and still drops those three, as Unix's cp does; only `tar x`
  adds them back there. They had created at the default mode and chmodded
  after the data, so a copy of a 0o600 key was readable, at umask 0
  writable, by anyone for the whole copy (tests/modegrab.rs races it).
  `tar x` makes a directory member with its bits too, or another user
  could plant a file in it and have a private member written into
  theirs (tests/dirgrab.rs); parents the archive does not name stay at
  the default mode, as in GNU tar.
- **The mode is validated only when a name is made.** `open` of an
  existing file ignores a mode a caller had no reason to set, so one
  that leaves junk in the register still opens what exists; only a
  create can be refused for it (`E_INVAL`).
- **`FS_PROTOCOL` moved to 5**, where adding `FS_STATFS` did not: that
  was a new operation no old client sends, but `open` and `mkdir` now
  read a register (a5, a4) an old caller leaves as whatever was in it,
  so an old client against a new server would create files with junk
  modes, or fail with `E_INVAL`. A changed meaning of an existing call
  moves the number.

### 2026-12-01 · Workers run the tryfs the first process built

A parallel run failed now and then with no file at
`tools/rust/tryfs/target/release/tryfs`. Each worker ran `cargo build
--release` for the host tool once, and cargo, even with nothing to
rebuild, removes that file and links it again from `deps/` (a new inode
each time, the same mtime): polling the path through 200 such builds
found it missing in 8,658 of 2.16 million looks. A worker running the
tool in that gap got ENOENT. The first process now builds it before its
workers start and hands them the path as `$TRYFS`, which
`tools/fs.py` already honours, so no worker runs cargo for it
(`tests/test_workers.py`). A plain `pytest` or `tools/fs.py` on its own
still builds it, once, in its one process.

### 2026-12-01 · Two superblocks and a root table

The first of the filesystem robustness pull requests: the last commit
should survive one damaged block (docs/filesystem.md, The superblocks).
Format 4 has two superblocks written in turn, a root table in each with
one live entry, and each inner node recording its children's sums. The
choices, and what was turned down:

- **The commit orders the writes, not the store.** Each store used to
  write block 0 last in its flush. With two superblocks a store would
  have to know which block is this commit's, so `Fs::commit` seals,
  flushes the tree, writes the superblock and flushes again, in one
  place; the file server's flush lost its block 0 case.
- **The hold is rebuilt at mount, not kept in memory only.** Freed
  blocks stay in use one commit longer, so the older superblock's tree
  is whole when a mount falls back to it. The spec's second freed set,
  in memory alone, would be empty after a reboot, and the first call
  after it could write over that tree. The mount walks the older tree
  past every block the mounted one shares (copy-on-write makes those
  the same nodes), so it visits only the nodes that differ, and holds
  the blocks the older boot record alone names.
- **The boot record is in both superblocks, not block 0 only.** The boot
  ROM reads block 0, but a mount from block 1 must still know the
  kernel's blocks, or it hands them out. `Fs` keeps the record it mounted
  with and writes it into every superblock, so a damaged block 0 mounts
  from block 1 and the next commit, to block 0, makes the disk boot
  again; until then `check` says it may not.
- **The sum covers the whole table, not the entries in use.** A mount
  refuses a superblock holding an entry of a kind it does not know, and
  that scan reads all `ROOT_MAX` entries; only a sum over them lets it
  trust an unused entry's zero kind. Summing `SB_WORDS` words (2,362 in
  this version) is a few thousand steps in the assembly loop per commit
  and per mount.
- **An unknown kind refuses the mount, with no fallback.** A newer
  version wrote it; falling back to the older superblock and committing
  would write over what that version meant. `E_NOFS`, as for another
  `FS_VERSION`.
- **A torn superblock write is ruled by outcome, not by length.** The
  plan expected a damaged block at fixed tear lengths, but a torn block
  keeps the rest of the commit before last, so a short tear leaves that
  commit sound and a long one may complete the new one. The test tears
  every length up to the end of entry 0 in nine operations and asserts
  each gives exactly the state before or after, never a mixture
  (`every_torn_superblock_length_is_before_or_after`).
- **The live root is compared with `RT_SUM` after the mount too.**
  Review found that reads after the mount went through the root with
  no sum to compare, and that a commit keeping the root recorded the sum
  read from its block, so a lost write of the root would have become
  permanent and invisible. Descents now start from the recorded sum, and
  an unchanged root keeps it.
- **Accepted limits.** A fresh node written early to free a window, and
  then lost by the disk, is never compared: its sum is filled in at the
  commit from what comes back. That needs a call changing more nodes
  than the server has windows (`NWIN`) and emptying none, so a tree of
  three levels: the test that reaches the early write
  (`tests/test_files_windows.py`) needed 26,000 directories in each of
  two, every name `NAME_MAX` − 1 code points long (measured 2026-12-01:
  14,000 each was not enough). The hold walk does not compare sums on
  the blocks it shares with the mounted tree, whose own walk compared
  them. A root that `delete` gave way to is sealed from the sum it
  loaded with, compared with its parent's record when it took over. A
  commit needed one more free block, since what it frees is held, so on
  a disk within about two blocks of full the first read of a file just
  written failed with `E_NOSPC`: its access-time commit copies the leaf
  while the old one is held. Resolved by a block reserve and a
  best-effort access time (2026-12-01, "A full disk stops writes, not
  reads").
- **The file server takes five pages.** Its image crossed four pages'
  68,890 trytes at the two superblocks (69,870), and the plan said not
  to shrink unrelated code to dodge it, so `FS_PAGES`, which
  `user/fsd.s` works out, became 5, two more pages of RAM. Measured
  2026-12-01: the image 66,864 trytes before the branch, 73,344 after it
  and the umask work it was rebased on (88,573 fit five pages); the
  stack 8,529 before, 8,553 after, of 9,597; the state in its heap one
  bit set larger (+2,472), 65,784 with the umasks.
- **The benchmark cannot show this.** `make benchmark` (about 616M
  steps) moves by about 16M between the pipe server's scheduling modes
  on every build, so the server's own ticks from `ps` were measured
  instead, with a fixed seed and clock. The child sums, with the live
  root compared after the mount, cost about +329,000 per `wc` of the
  benchmark's words file (1.4% of the run: the benchmark's clock makes
  every read due an access time, so each `wc` commits about 860 times (until P1, 2026-12-02),
  each paying the seal's fixed cost), about +61,000 per `ls -l /bin`
  (1.7%: one sum read and compare per level), and about +18,200 at the
  mount's walk. Those add Task 7's two rounds, both measured 2026-12-01:
  the child sums (+309,000, +52,000, +16,476) and the live-root
  comparison (+20,000, +9,000, +1,744). The hold, measured 2026-12-01
  in Task 8, costs +8,161 at a mount whose older tree differs by one
  node and +3,408 over a session of writes. Tasks 8 to 12 did not
  measure `wc` and `ls` again, so the later changes' share of them is
  unmeasured.

### 2026-12-01 · spawnas, and one rule for setgid

- **`spawnas` as a new call, 65.** `spawnw` already uses all five
  argument registers (window, for, args, n, and the user id in a5), and
  a Rust helper has no sixth. A setgid program needs a group as well.
  Three ways to fit it in lost: packing the two ids into a5 caps both
  at half a word, while `setuid`, `setgid` and `chown` take any
  non-negative word, so a file owned by a larger id could not run as
  its owner; packing `window` and `for` into one register is bounded
  but makes a call nobody can read; and a pending "run the next child
  as" on the caller is hidden state, which a second thread could
  interleave with. So a5 of `spawnas` is the address of an `RA_` record
  in the caller's memory, as `getcred` writes its buffer.
- **`spawnw` is unchanged.** Its a5 stays the user id, so its docs and
  tests stay true. Both calls share `spawn_file`, which checks the
  record and every id in it after the arguments and before anything
  starts, so all of it changes or none. Reading the record is not free of
  effects: it can grow the caller's stack, as `getcred` does, which is
  harmless.
- **`spawnas` names the real ids too**, at the service-users work's
  request. A root supervisor, svcd, starts each daemon as its
  own user. With only effective and saved ids in the record, the child
  kept real id 0 and could setuid back to root; the workaround, svcd
  setting its own real id to the daemon's around each spawn, opened a
  window in which the daemon could SIGKILL svcd, since the signal rule
  matches the target's real and saved ids, and a review reproduced it.
  With `RA_RUID` and `RA_RGID` the kernel sets the child's real ids and
  svcd's never change, so the window is gone. All four fields share one
  check, before anything starts. No supplementary-group field: the
  signal rule matches user ids only, so a supervisor calling setgroups
  on itself opens no window. For `FS_SPAWN` the file server writes
  `KEEP_ID` there, so setuid and setgid programs keep their caller's
  real ids, as on Unix; `FS_SPAWNAS` passes on the real ids its root
  caller names (below).
- **The server always uses `spawnas`.** Each id is `KEEP_ID` for a bit
  that is clear, so one call serves every program file. The ids sit in
  a word-aligned buffer the server keeps for the purpose, since the
  buffer every stat and node sum fills could be overwritten between
  filling it and the call.
- **One predicate for creation and for `chmod`.** `Who::keeps_setgid`
  decides both whether a new file keeps a setgid bit it asked for and
  whether `chmod` leaves one: root, a caller in the file's group, or a
  directory. Two copies of that rule would drift, and the gap would be a
  way to get a program that runs in a group its maker is not in (make it
  in another group's setgid directory, or chmod the bit onto a file
  given to a group the owner is outside).
- **Directories keep the bit by design.** A setgid directory only
  passes its group to what is made in it, so keeping it gives no one a
  group they are not in. Linux clears it on `chmod` by a non-member as
  well; here it is kept, so a directory made in a setgid one stays setgid
  whatever its maker's groups. A setgid file with no group x bit is not
  special-cased: the x check is the caller's, as for any program.
- **A write by anyone but root clears setuid and setgid**, Linux's rule,
  decided 2026-12-01. A setuid or setgid program that someone other than
  root may write is an escalation waiting for a mistake: they replace its
  contents, the bit stays, and their code runs as the file's owner or
  group. It only matters once a wrong `chmod` or a group-writable
  program already exists, so it is defence in depth. The test is the
  caller's effective uid not being 0, taken from the call being served
  (`Who`), not from whoever opened the descriptor or called last: a
  descriptor a child inherits is written by the child, and a process
  that drops root after opening writes as the user it now is. That
  needs `serve` to refresh `Who` for `IO_WRITE` too; it did not at
  first, and a write then saw whoever made the last file call. `write`
  clears the bits in the inode it already rewrites for the size and
  times (no extra commit work), and `open` with `O_TRUNC` on a non-empty
  file does the same (an empty one cannot run, and any later non-root
  write clears the bits); root keeps them, since `install` may rewrite
  a setuid program on purpose. Linux also keeps setgid on a file whose
  group has no execute bit, because that combination means mandatory
  locking; trylobite has none, so it clears the bit regardless.
  Contents change in no other way: `rename` and `unlink` move names,
  `spawnf` reads, and the host's disk tool is a tool of the person who
  owns the disk image.

### 2026-12-01 · A full disk stops writes, not reads

Eelco hit it twice on the site's disk: a read of a file, and the start of
a program, each committed an access time and failed with `E_NOSPC` on a
full disk, so nothing could even be looked at; and `rm` needed a block
to free blocks, so the disk could not be emptied. Both come from the
copy-on-write rule that every change, deletes included, copies its path
before it frees anything. He decided on 2026-12-01 that a full disk
should stop writes and nothing else.

- **A reserve of free blocks that ordinary allocations leave alone.**
  `Fs::reserve` is `min(RESERVE_BLOCKS, blocks / RESERVE_SHARE)`, 27 and
  27 (`include/layout.s` has the comment). Once only the reserve is
  free, a data or node allocation fails with `E_NOSPC`, and the calls
  that free space may take it: `unlink`, `rmdir`, `open` with `O_TRUNC`
  of a non-empty file, a `rename` that replaces a file, and the access
  time. Sizing: the worst such call is the replacing rename, 7 records
  (both directories' inodes and entries, the replaced inode and its
  extents, the moved inode) with the extents over 2 leaves, so 8
  leaves' paths. At four levels that is 8 x 3 + the shared root = 25
  blocks, rounded up to 3^3 = 27; five levels need far more churn than
  a disk's life gives. Measured 2026-12-02 by a test that re-runs it,
  `every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree`
  in `lib/rust/tryfs/src/reserve_tests.rs`, which asserts each peak is
  at most `RESERVE_BLOCKS` and prints them with `--nocapture`. A peak is
  the fewest free blocks the call succeeds with, every other free block
  taken: what its copies allocate before the commit gives back what it
  frees. Re-measured on format 5 (2026-12-02), on 7,000 blocks (the
  full reserve) and a three-level tree of
  59-code-point names in two directories: a rename replacing a file of
  1,000 one-block extents, which span two leaves, from the other
  directory 9, and one replacing a file of 400 full extents (12 blocks
  each), which span 3 leaves, 9; an unlink of an empty file 6, of a file
  of 400 one-block extents 6, of the 400 full extents 6; rmdir 5; a
  truncation of the 1,000-extent file 4 and of the full-extent one 4; an
  access time 3. The format 4 figures were the same but for the
  400-extent unlink, 5 then, but they were taken on a smaller disk (2,187
  blocks) without the full-extent file, so the comparison is not like
  for like.
  A third leaf of extents did not raise the
  worst call. The first measurement, 2026-12-01, was in a scratch
  copy that was not kept, so nothing could re-run it; the final review
  found that, and its figures are dropped rather than carried. The
  review's own probe used files of 400 extents, which fit one leaf then
  (6,552 words at 7 an extent), so it never met the two-leaf case.
- **The cap, and why the minimum disk keeps none.** A disk gives up at
  most a 27th of itself: 243 blocks keep 9, a two-level tree's worst
  call (8 leaves and the root); below 27 blocks it keeps none, so the
  3-block minimum fills to its last block. The share is a u32
  division, the machine's own, so `statfs` and the host tool agree with
  the server.
- **The flag is scoped per operation, not per call.** The server does
  not open the reserve for a whole call, because one transaction can
  free and then write: the host's `put` truncates a file and then
  writes its new data, and with the flag open for the call that data
  would take the reserve instead of stopping at it. So `with_reserve`
  wraps only the freeing operation inside the crate (`unlink`, `rmdir`,
  a replacing `rename`, `truncate`, `accessed`), puts the flag back as
  it was whether the operation worked or not, and so nests. A replacing
  rename writes its entry over the old one rather than deleting and
  putting `to`: a put into an emptied leaf could land in a full
  neighbour and split, which the sizing above does not allow.
- **Access times are best effort, in the crate.** `Fs::accessed` may
  take the reserve, and when it finds no block the update is skipped and
  the read is served with the old time, as Linux does. As first built,
  only a lone `E_NOSPC` was skipped, and `E_IO` still failed the read;
  since 2026-12-02 ("Answers that tell the truth") any failure drops the
  time, in `Fs::note_read`, which the server's `read` and `spawn` reach
  through `Server::accessed`. A related change (P1, approved 2026-12-02): an
  access time is not written when `now` is not past the file's
  modification and change times, since the file would still be due and
  every read would write one; one predicate, `past_changes`, decides
  both whether a file is due and whether the new time ends it. Under
  the benchmark's clock, which makes every read due, that cut the
  commits of `make benchmark` from 1,314 to 1,002 and its steps from
  630.0M to 588.0M (587,971,099), both without `ps` (with `ps`: 1,317
  and 1,002 commits).
- **The release commit.** Without more, a full disk still could not be
  emptied: a delete holds its old path and the file's data until the
  next commit, and the hold, not the data, fills the disk. After a
  commit that holds more than is free beyond the reserve (free <
  reserve + held), a commit of nothing follows (since 2026-12-02 written
  by the next changing call, `Fs::settle`: "Answers that tell the truth"), so
  both superblocks name the tree and nothing is held, and the freed
  blocks are free for the next call. The condition is not `free <=
  reserve`: a full disk settles with the reserve plus the last commit's
  old path free and as many held, so that would never be true after a
  commit. A fill (held equal to what is free beyond the reserve) and a
  commit freeing less than that do not fire it, and keep the fallback.
- **`statfs` is `f_bavail`.** `SF_BFREE` is the free blocks less the
  reserve, floored at 0, held blocks not among them, and `SF_IFREE` is
  worked from that. `bin/df`'s Used is `SF_BLOCKS` less `SF_BFREE`, so it
  counts the reserve, and its Free is the host tool's `info` `free`,
  less `held`, less `reserve`, floored at 0. `info` gains `reserve`, and
  the host tool's `boot` says `E_NOSPC` rather than `E_IO` when the
  reserve refuses a block of the run it found.
- **A refused commit forgets its call, in the crate and in the
  server.** Found in the final review (2026-12-02); older than the
  branch, which brought it to light. `write_commit` on a refused write
  put back only the live root and marked the filesystem unmounted, and
  the file server, which commits after every call that returns Ok, did
  nothing more on a commit error. lseek with `SEEK_SET` or `SEEK_CUR`
  returns Ok without mounting again, so its commit sealed the refused
  call's fresh blocks, which held nothing it had written and older
  sealed nodes on the disk, and named that tree in a new superblock over
  the fallback: files lost, the inode count wrong. Now `write_commit`'s
  failure arm calls `Fs::abort` after restoring the live root, and
  `Server::serve` also aborts on a commit error, so the all-or-nothing
  does not rest on the crate alone. Abort restores `root`, `next_ino`,
  `inodes` and `boot` from the committed state and empties `fresh` and
  `freed`, so `changed()` is false after it by construction, and any
  later commit before a mount writes nothing. A refused release has
  nothing to forget (its commit had none fresh or freed) and keeps its
  hold, which the older superblock still names. Tests:
  `a_commit_after_a_refused_one_writes_nothing` (red before the fix) and
  `a_commit_after_a_refused_release_writes_nothing`, in `power.rs`.
  The server's arm had no runnable check then, since no test disk
  refused writes; `tests/test_files_refused.py` (2026-12-02) makes one.
- **No `FS_VERSION` bump and no `FS_PROTOCOL` bump.** The reserve is
  policy, not format: a disk made before it mounts, and is read and
  refused writes by the same rule. One already filled into the reserve
  (free at or below it) reads, refuses every write and create with
  `E_NOSPC`, and can free space only while its free blocks cover the
  copies of the deleting call (a probe with 2 free blocks and a
  three-level tree could not unlink its big file). Such a disk is
  rebuilt: its files are read off and put on a new disk, as for a format
  change (nothing carries over, 2026-12-01). No commit leaves free at or
  below the reserve in memory, but a disk made with the reserve can come
  up there after power is lost between a delete's commit and its release
  commit, since the mount holds what the delete freed while the older
  superblock names it. Its first commit frees that hold (since
  2026-12-02 its first changing call, which settles first), so any call
  that may take the reserve (an `rm` of another file, a read whose
  access time is due) recovers it; an ordinary write is refused until
  then. `a_cut_before_a_release_comes_up_at_the_reserve_and_recovers`
  (`power.rs`) cuts there for each of 40 files of a full 243-block disk:
  18 came up at the reserve exactly, and all 40 recovered (2026-12-02,
  found in the final review). That holds for deletes: a cut before a
  replacing rename's release came up one block below the reserve in the
  reviewer's probe, all 40 recovered, and recovery from there is not
  measured beyond it; a disk that does not recover is rebuilt. An old
  client reading `SF_BFREE` sees less free space, never a wrong
  register.
- **Measured, 2026-12-01 and 2026-12-02.** The file server's image, in
  trytes: 74,238 at the branch's start (Task 0) and 77,055 at 43d861a,
  of 88,573 for five pages. Its stack, in trytes: 8,553 and 9,096, of
  9,597, which leaves 501 spare (it was 1,044), so the next addition to
  the server may meet the build's stack check. The smallest disk `make`
  builds went from 132 to 137 blocks (1c3822d against
  1b3e185). It is 144 at 7c230dc, main before the format 5 branch, and
  144 on format 5, so format 5 did not move it (2026-12-02, building
  with 137 to 144: 143 fails and 144 builds at both); the 7 blocks came
  with other changes on main, not bisected. Two tests that fill a disk
  close to full, `tests/test_ssh.py` and `tests/test_text_tools.py`,
  needed 120 and then 128 blocks, and any like them needs the reserve in
  its arithmetic.
  What the guards cost a write, in fsd ticks from `ps`, measured
  2026-12-02: 1 hart, seed 1958, the clock at 2027-01-01, `cp` of a
  243-tryte file n times, per write (n = 25 less n = 5) / 20. At 243
  and 6,561 blocks: 414,641 and 445,646 before the branch (1c3822d);
  423,368 and 470,786 at 43d861a, and the same at 8a8749f, because the
  release check walked the held set on every commit and a hold spans
  the disk (nodes at its end, data at its start), so the cost grew with
  the disk; 415,990 and 442,061 once `Bits` keeps a count of its set
  bits (70e50b9), +1,349 and -3,585 against 1c3822d. The second is
  below the base, probably because `remove_all` and `add_all` now skip
  the words where nothing changes (not isolated by measurement). The
  guard, `statfs` and the release read that one count,
  `Fs::free_blocks`, so they cannot disagree on what is free, and none
  of them walks the bitmap, full disk or not.
- **Accepted limits.**
  - The release fires on any commit that holds more than is free beyond
    the reserve, so after any delete bigger than the free space beyond
    it, not only near full. The cost: until the next commit, the older
    superblock names the same tree as the newer, so a damaged newest
    tree has no older one to fall back to. Eelco chose on 2026-12-02 to
    keep it as it is. Turned down: freeing the hold in the middle of the
    call by writing a superblock of the last commit, which is more code
    in the hot path for the same loss.
  - A tree past four levels (churn, since `delete` never merges) could
    make a freeing call need more than 27 blocks; it then fails cleanly
    with `E_NOSPC`, aborted, and the disk is as it was.
  - A disk below 243 blocks keeps less than a two-level tree's worst
    call: 8 leaves and the root, 9 blocks.

### 2026-12-01 · FS_SPAWNAS: the ids for a program file

`svcd` (docs/superpowers/specs/2026-12-01-service-users-design.md)
starts each daemon wholly as its own user, so the file server's spawn
needed ids that only root may name. `FS_SPAWN` had no word for them: a
call carries the operation and three words, and `spawnf(path, args, n)`
uses all three. Packing an id beside `n` would have limited ids, which
`setuid` and `chown` take whole (the packing the kernel's `spawnas`
rejected, above), and changing `FS_SPAWN` to take a record would have
changed every caller for one that needs it. So a new operation,
`FS_SPAWNAS`, takes a record: the arguments, their length, and the
kernel's `RA_` record, read with `copyin` as `utimes` reads its times.
`FS_SPAWN` is unchanged and `FS_PROTOCOL` stays 5: adding an operation
does not move it (FS_STATFS, FS_RENAME above; the umask entry says when
it does).

- **The file server checks the caller, not the kernel.** The server is
  root to the kernel, so the kernel's `spawnas` would take any id from
  it; whether its client may name one is the server's question, asked
  before the path is looked up, so a refused call starts nothing.
- **The kernel's record, inside the server's.** The ids sit at
  `SA_RUNAS` in the order `spawnas` reads them, so the order is defined
  once. The server copies the caller's record whole into its run-as
  buffer and hands the kernel the `RA_` record inside it, copying no
  field; `FS_SPAWN` fills the same buffer with its arguments and
  `KEEP_ID`s, so one `spawn` serves both, taking no arguments. It is
  also the smaller shape. On the tree before format 4, when four pages
  (68,890 trytes) were the server's limit, a version that read the ids
  into an array and wrote them back measured 69,384 trytes, and this one
  68,775 (2026-12-01, `fs_end - V_USER` in a `shell.s` listing). Format
  4 (#145) took the server to five pages (`FS_PAGES`, 88,573 trytes);
  with this design, after the full-disk reserve (#148), it measures
  77,343 (2026-12-02, the same way). The array version was not measured
  there.
- **A setuid or setgid file has the last word** on the effective and
  saved ids, as a Unix exec after `setresuid` would; the real ids are
  what was named.
- **Real ids, so that svcd changes none of its own.** The first version
  named only the user, and svcd set its own real user id to the
  service's around each spawn, so that the service would not keep a
  real id of 0 to `setuid` back to. While it did, the service's user
  could SIGKILL svcd, since the signal rule matches the target's real
  and saved ids, and a review reproduced it (tests/test_svcd_review.py).
  With the real ids in the record (the kernel's `RA_RUID` and
  `RA_RGID`), svcd lends only its supplementary groups, which the
  signal rule does not look at.
- **No arguments at all.** The server's `spawn` first took `(args, n,
  uid)` as three `i64`s: each takes two registers on the 32-bit target,
  the machine has six for arguments, and what did not fit arrived wrong
  (every spawn failed with `E_FAULT`). It takes none now: what it starts
  with waits in the run-as buffer. Keep a Rust function of the server
  or kernel to a few words of arguments.

### 2026-12-01 · svcd: daemons as their own users

Daemons that need no right of root's run as users of their own (`_dhcp`,
`_httpd`), so that a fault in one cannot touch another's files or
processes. They moved out of `/etc/init` into `/etc/svc.d`, a file
each, which `sbin/svcd`, a Rust supervisor that `/etc/init` starts,
reads (docs/kernel.md, Services). init stays assembly and keeps the
servers it needs; supervising daemons with settings of their own is a
program's job, easier in Rust, and later answers `svctl`.

- **ntpd stays in `/etc/init`, as root.** `stepclock` is for init's
  children only. Letting `_ntpd` set the clock would have meant giving
  the kernel a group number to trust; Eelco chose to leave ntpd where it
  is, as root, until the clock right is settled otherwise.
- **`svc.` keys are svcd's, the rest the service's.** The prefix keeps
  a daemon's own `user` or `cmd` from colliding with svcd's, and an
  unknown `svc.` key is said and left out, so a newer key breaks no
  older file. Service keys become its environment with `PATH` and
  `HOME`, and nothing of svcd's own: a service sees what its file says.
- **svcd lends only its supplementary groups.** There is no `exec`: a
  child takes its parent's ids, so svcd sets its environment and
  supplementary groups to the service's, has the file server start the
  program with the service's user and group ids, real ones included
  (`FS_SPAWNAS`), and puts its own back, which its effective id, root
  throughout, allows. Its user and group ids never change, so there is
  no moment in which a service may signal it. A service so has all its
  ids its user's and cannot become root.
- **A service file is root's, in its user's group, mode 640 or less.**
  It says what root starts, so nobody else may change it, and others
  may not read it, since a later `secrets=` key will name a file of the
  same mode. A file that is not so is said and skipped, not fatal. Its
  owner and mode are checked before it is read, and nothing it says is
  repeated on the console until its group has passed too (review,
  2026-12-01): a file someone else could write must not get its words
  onto root's console.
- **The disk tool reads `/etc/passwd` as trystd does** (tools/fs.py
  `text_lines`, `_id`): lines split at \n only, ids as Rust's u32 reads
  them, a line whose ids do not read skipped. `make` and svcd then agree
  on a service's group even for an odd file.
- **Service users have a home that is not there.** Root's home is `/`,
  so a service user with home `/` would let root's
  `/.ssh/authorized_keys` sign in as it through sshd. `/var/empty` does
  not exist, and their shell is `/sbin/nologin`, as on BSD.
- **init ends a program with its process group.** It killed a program
  by its pid, which `svcd` cannot catch, and the kernel lets orphans run
  on: svcd's services survived it, so the machine did not power off
  cleanly at the shell's exit, and a restarted svcd started every
  service twice. Each program line now leads a group, and init ends the
  group (`killpg` with `KILL_ANY`, since by then the services may be
  orphans) at shutdown, when a server it needs ends, and when the
  program ends, before reaping it, while its zombie still holds the
  group's number. A process that makes a group of its own, as an
  interactive shell does, escapes that; ending a remote session's group
  belongs with the remote logins.
- **svcd's boot, measured** (2026-12-02, again after #148). On format 4
  a scripted session that ended under detrytus' default 10 million steps
  no longer did. Method: exact instruction counts from detrytus
  `--stats`, one hart, the init test's disk (the repository's
  `/etc/init` and `/etc/svc.d`), the shell asleep until svcd was done
  (idle costs nothing: 6 s of sleep against 1 s, 5,889 steps), and a
  scratch copy of svcd that exits after a chosen stage, each figure the
  difference from the stage before:

  | | steps |
  |---|---|
  | init spawning svcd (any program: 432,444, `/bin/echo`) | 507,043 |
  | listing `/etc/svc.d` (4 names) | 266,828 |
  | a stat of each file | 359,410 |
  | reading each file, the first time | 1,095,706 |
  | (reading each again: 401,520) | |
  | `/etc/passwd` and `/etc/group`, read once | 623,052 |
  | parsing, `String` and `Vec` | about 102,000 |
  | all of loading | 2,446,933 |
  | starting dhcp and sshd through `FS_SPAWNAS` | 1,569,438 |

  The start costs what init's own start of the same two does (1,592,215),
  so the cost is in svcd's file operations: a first read about 274,000
  steps, a later read of the same file about 100,000, a stat about
  90,000. The difference is the relatime access-time commit of a first
  read, which the filesystem work measured at about 204,000 steps.
  Since #148 (P1) no access time is written when the clock is not past
  the file's modification and change times, but under the test harness
  the clock is past them (the disk is written before the machine boots),
  so every first read still commits and svcd's boot cost the same after
  #148 as before. Before svcd read `/etc/passwd` and `/etc/group` once
  per load they were read for each service, 8 reads, 1,246,000 steps;
  a full boot is now 8,605,347 steps. The rest is the price of a
  directory of service files, accepted: the tests and AGENTS.md's
  example that boot it name a measured budget (tests/test_init.py,
  `SESSION_STEPS`). CI's loopback ping step waits for svcd before
  pinging: read once, svcd started dhcp and sshd inside the ping's
  window on one hart and both pings went unanswered (four runs of four,
  against none with the svcd before; the host clock times a ping, so
  this is load-dependent too). The first ping is lost whenever dhcp and
  sshd run, as on main, so the step checks the second. Making svcd's
  start cheaper would mean fewer files, which is the spec's design.
- **svcd's size.** Its program file is 35,361 trytes (2026-12-02, the length
  of `tools/fs.py`'s `built` for it, reading /etc/passwd and /etc/group
  once; 34,845 before that, 35,242 while it switched its own ids): reading `/etc/passwd`,
  `/etc/group` and each service file with trystd's `String` and `Vec`
  costs what it costs, but it has no `core::fmt`, and its directory is
  put in order as it is read, which saved some 6,000 trytes of the
  library's sort.

### 2026-12-02 · Answers that tell the truth

The full-disk work (#148) made a refused commit leave nothing behind on
the disk; the file server's answers still lied about what had happened
in three ways found in its review, and a fourth (readdir) found here. The rule now: a call that reports an
error did not happen, and one that happened reports success. What the
server keeps in memory follows the disk, not the call.

- **A write moves the position only once its commit lands.** `write`
  set `files[h].pos` before `serve` committed, so a refused commit
  answered `E_IO` and left the position past trytes that were never
  written. It now leaves the new position in `Server::moved`, which
  `serve` applies after `Fs::commit` returns Ok. `read` keeps setting
  its own: its reply no longer depends on a commit (below). `lseek`
  changes nothing on the disk.
- **A listing moves on only once the name is out.** `readdir` stored
  its cursor's key before copying the name to the caller, so a listing
  that answered `E_FAULT` skipped that entry at the next call. Same
  class, no disk involved.
- **An access time never fails a read.** A read copied its trytes out,
  then updated the access time, then `serve` committed, so a disk that
  refused the commit, or a damaged node on the way, turned a delivered
  read into `E_IO` (and moved the position anyway). `Fs::note_read` now
  makes the access time its own transaction: due, stamped with the time
  a closure gives (the server's clock call, made only then), committed;
  on any failure it aborts and the read answers its count. `accessed`
  lost its own skip of a lone `E_NOSPC`, so the one policy is in one
  place. It does nothing when the call has other changes: it commits on
  its own, so it must neither carry them to the disk nor throw them
  away (fsd's `read` and `spawn` have none). A refused commit leaves the
  filesystem to be mounted again, so the next call meets the disk's
  trouble rather than this read.
- **A call writes one commit: the release is the next call's.** After
  a delete bigger than the free space beyond the reserve, `Fs::commit`
  wrote the delete's commit and then the release commit; a refused
  release answered `E_IO` although the delete was on the disk, so an
  `rm` could report failure and have happened, and a retried `O_EXCL`
  create meet `EEXIST`. Ruling 13 of #148 had kept `E_IO` so the caller
  heard the disk was failing. Eelco ruled on 2026-12-02 that answers
  must be truthful at all times, and both choices then on offer broke
  that: `E_IO` lies about the delete, and Ok with the refusal swallowed
  hides a failed write from everyone. So the second write moved out of
  the call. `Fs::commit` writes one commit; `Fs::settle` writes the
  release, under the same condition (free < reserve + held), and fsd's
  `enter` calls it at the start of every call that is not read-only,
  before the call changes anything. A delete whose commit lands answers
  Ok; a refused release fails the next changing call, which has done
  nothing, so the disk's trouble is still told, to a call it is true
  for. Reads do not settle, so a full or failing disk still serves them.
  The purpose stands: the freed blocks are free before the next call
  needs one. A side effect: a disk that comes up held at the reserve
  after a cut before a release now recovers at its first changing call,
  an ordinary write included, not only at a call that may take the
  reserve. The host tool ends every change with `commit_both`, two
  commits, so it needs no settle. Tests: `power.rs`
  `a_delete_whose_commit_lands_is_ok_and_the_next_call_releases` (red
  before: the delete's call wrote two superblocks), seven release tests
  moved to settle, and `test_full_disk` (rm, then a write on the full
  disk) seen red with fsd's settle removed.
- **A disk that refuses writes, for tests.** `tests/test_files_refused.py`
  runs on a device smaller than the filesystem it holds (`--disk-blocks`,
  past the last block in use and short of the filesystem's last block):
  nodes come from the highest free block (`Fs::alloc_node`), which is
  past the device, so every commit fails, `E_IO`, while every block in
  use reads. The first such check of the server's refused-commit arm.
  Each test was seen red before the fix: the write's position 5 for 0,
  the read `E_IO` for its count, the listing `b` skipped.
- **Measured, 2026-12-02** (the stack by `tools/server.py`'s
  `stack_depth`, the image as `fs_end - V_USER`, the same script for
  both). At ac6ca89: image 77,343 of 88,573 trytes, stack 9,096 of
  9,597. With this change: image 77,199 and stack 9,114, 483 spare.
  Step counts of reads are not re-measured: the commits are the same
  ones, made inside `note_read` instead of `serve`.

### 2026-12-02 · File data is copied on write and summed

Until format 5 a data block was written over where it lay, so a power cut
could leave a file with a half-new block under a tree that said nothing
had changed, and a block the disk damaged was found by nobody until a
program printed garbage. The tree already copied nodes and summed them;
the data now follows the same rules (docs/filesystem.md, File data).
`FS_VERSION` 5 with no converter, `FS_PROTOCOL` still 5: a disk of format
4 is rebuilt, its files read off and put on a new disk, as for earlier
changes of format.

- **An extent is `[start, len, birth, sum per block]`.** The sums have to
  live where the block's other facts do, the extent, so that one tree
  update records a block and its sum together. The birth is the
  commit the extent's first block was written in; it is there for the
  freeing rule of the snapshot work (PR 4, not built), which must never
  take a block for older than it is. A block added to an extent keeps its
  birth, so it may look older, never younger. Mount refuses a birth after
  the commit that wrote the leaf (one predicate, `extent_ok`, for mount
  and for the checker).
- **At most `EXT_MAX` (12) blocks an extent.** The value is then
  `EX_SUMS + 12` = 15 words, `tree::Item`'s size, and that lives on the
  file server's stack, which has 372 trytes spare (9,225 of 9,597 at
  83,745 trytes of image, measured 2026-12-02). A longer extent would
  have needed the stack or a second kind of item. A file written from the
  start has one extent every 12 blocks; a compile-time assert pins the
  sizes together.
- **A write copies a committed block, and nothing else is written over.**
  The copy is the point: the old data stays under the old tree until the
  commit. The old block is checked against its sum first, unless the
  write covers the whole block, because copying bad data would give it a
  good sum. The block is filled and summed before the tree changes, so
  one update of the extent carries the sum (before, a second walk, a seek
  and a put, did that). A block made fresh in the same call is written in
  place, since nothing points to it.
- **A read sums a block once per window load, not per call.** The window
  remembers it checked the slot (`Store::checked`); a block already in a
  window and good costs no lookup while its extent is cached (the
  4-entry `ecache`). A failure is `E_IO`, and the server
  names the disk block on the console (`fsd: bad sum in block N`), reset
  after every call so a stale one is never named later. A program load
  sums each block of the program once a load; `spawn` checks the first
  before it believes the header's size and magic.
- **A loader may abandon the child it is loading.** `loadw(pid,
  LOADW_ABANDON)`. A damaged block fails the sum but stays unchecked, so
  each retry of a spawn whose second lot was bad made another child that
  waited for blocks that would never come, until spawns answered
  `E_NOMEM`; found in review, and the test
  `test_a_damaged_long_program_leaves_no_half_loaded_child` was red
  without the kernel call and again without the server's use of it. The
  kernel ends it as killed, as when its loader exits, but as nobody's
  child: the server answers the spawn's caller `E_IO`, never the child's
  number, so the caller could not wait for it, and while it stayed the
  caller's child it was a zombie holding one of the `NPROC` slots until
  the caller ended, one for each failed spawn of a shell or a daemon
  (found in the whole-branch review;
  `test_an_abandoned_spawn_leaves_the_caller_no_child_it_cannot_name` was
  red without it). With no parent, `bury` frees the slot as soon as it
  ends, and `wait` on it is `E_NOCHILD` (docs/kernel.md, System calls). A
  loader that ends mid-load still leaves its children their parents, as
  before; the caller of a file server that ends mid-spawn is in the same
  position, and that case is left as it was. A spawn whose damaged
  extent follows a hole now answers `E_IO`, not `E_NOEXEC`.
- **`fs_sum` moved to `user/fs_sum.s`, at 5 steps a word (it was 7).**
  Summing a block is 6,561 words, so the loop is the cost of every
  load. It has a test of its own against the crate's sum on the machine
  (`tests/test_fs_sum.py`), including skipped words.
- **Mount judges an extent by its head.** It used to decode every sum of
  every extent to ask three things; `ExtentHead` reads the first words
  only, and `extent_ok` takes it, so the rule still lives in one place.

**What it costs**, measured 2026-12-02 against main (7c230dc, built in a
separate worktree), 1 hart, seed 1958, the clock at 2027-01-01. Ticks are
fsd's user ticks from `ps`, per command, (n = 25 less n = 5) / 20, the
disk of 243 or 6,561 blocks, a 243-tryte file `f` of `x`s:

| per command | 243, main | 243, now | 6,561, main | 6,561, now |
|---|---|---|---|---|
| `cp f g` onto an existing file | 422,563 | 455,156 | 448,628 | 481,221 |
| `echo 123456789 >> g` (committed block) | 132,356 | 189,294 | 132,356 | 215,359 |
| `echo 123456789` (no file; the load alone) | 31,026 | 42,424 | 31,026 | 42,424 |
| `cat f`, later reads (n = 25 less 5) | 25,708 | 25,637 | | |
| `cat` of an empty file, the same | 19,042 | 18,863 | | |

The first `cat f` after boot less the first `cat` of an empty file (two
runs): 87,759 on main, 115,490 now. Each command includes its program's
spawn, which is why the `echo` row is there: it is the cost of loading
`echo` (the load sums its blocks), and what is left of the append
without it is 101,330 on main and 146,870 and 172,935 now. The append
now grows with the disk, about 4 steps a disk block (184,630, 210,480
and 264,278 fsd steps at 243, 6,561 and 19,683 blocks, against 129,121
at each on main, measured 2026-12-02 at 055e1ed): each commit walks its
fresh, freed and held sets word by word from their lowest block to
their highest, and an overwrite now takes a data block near the start
while nodes come from the end, so the walks span the disk. Main pays
the same on any call that allocates a data block. A per-word summary in
`Bits` ends it, in its own change (Eelco, 2026-12-02), since a missing
summary bit could let a committed block be written in place (A set
walks only the words it marks, below). The
"mostly the block's sum" of the first read is an
inference, not a measurement of the sum alone. Steps by `detrytus
--stats`, 1 hart, of each test's run with its step limit lifted by a
scratch pytest plugin (not in the repository): cp 24,025,103 on main,
28,017,092 now (budget 25M, raised to 31M with its measurement in the
test); redirected files 18,049,340 and 19,652,201 (20M, which leaves
1.7%); daemons 8,602,347 and 9,526,607 (10M); two writers 10,515,129 and
16,569,465 (20M). `make benchmark`: 589,287,301 steps on main,
585,713,925 now, the sorting pipeline's count; its commits, read as the
superblock's `SB_SEQ` before and after the run on a copy of the disk,
1,002 on main and 763 now: `tee` makes fewer, larger writes (75.7
trytes a write on main, 99.3 now), since the slower write lets more
lines gather in the pipe between its reads (an inference from the write
sizes); every write still commits and the sorted output is the same,
byte for byte, so this count, and the step count's drop with it,
follows the write path's speed and measures neither commit behaviour
nor the read path (investigated 2026-12-02 at 055e1ed). The server's
image: 77,199 trytes on main, 83,745 now, of 88,573; its stack 9,114 and
9,225 of 9,597. The reserve's worst call is 9 blocks of 27 now
(`reserve_tests`, rerun 2026-12-02, with 400 full extents over three
leaves); the earlier figure it is compared with, also 9, is Task 5's and
not rerun on main. The smallest disk `make` builds is 144 blocks on main
and 144 now: format 5 did not move it (the 137 of the full-disk entry
above became 144 on main before this branch; the cause of that is not
bisected).

An investigation on 2026-12-02 found a write call at about 23.6k steps
on main (7c230dc) and about 98k with sums and copies (d8e636c), taken by
a step trace of the `cp` test at 1 hart, before the speed-ups of the
branch's later tasks. Its harness is not in the repository, and the
per-call figures were not remeasured after the speed-ups. `cp` writes
256-tryte chunks (`trystd` `io::CHUNK`), so a block of 19,683 trytes
takes about 77 write calls, each copying and summing the block. Raising
`CHUNK` would cut this for every writer and is a follow-up outside this
change.

- **Accepted limits.**
  - A write that copies a block pays the copy and the sum on every call,
    not once per block; large writes help by writing whole blocks, which
    skip the check and the read.
  - Mounting and `check` do not verify data blocks, so a damaged one is
    found at its first read, not at mount.
  - The birth is the commit of an extent's first block, so after growth
    it overstates the age of its later blocks.
  - Three tests sit close to their budgets: redirected files at 98%,
    daemons at 95% and cp at 90% of theirs, measured above.

### 2026-12-02 · io::copy writes a third of a block at a time

Since file data is copied on write, every write call into a committed
block copies that block and sums it whole, and `io::copy` wrote 256
trytes a call: some 77 copies and sums for each 19,683-tryte block `cp`
wrote.

- **`COPY_CHUNK` is 6,561 (3⁸), for `copy` alone.** A file write stops
  at the end of its block, so a divisor of the block keeps each call in
  one block: three calls a block. `CHUNK` stays 256 for
  `read_to_end`, `BufReader` and standard input and output, whose
  buffers are static (in every program's image) or need no more; a
  read call does not copy a block as a write does.
- **Not a whole block.** One call a block would also skip the read and
  check of the old data, but the buffer is on the caller's stack. A
  main stack grows as it is reached; a thread's is a fixed heap block,
  `thread::DEFAULT_STACK` 16,384 trytes, which a 19,683-tryte buffer
  would overrun with nothing to catch it. A heap buffer would cost the
  small tools a page they now do without. 6,561 leaves a default
  thread some 9,800 trytes. Only `cp` (and `fs::copy`, which `cp` does
  not use) calls `copy` today.
- **Measured** (`detrytus --stats`, one hart, step limit lifted,
  2026-12-02): `cp`'s test 28,016,930 steps at 8803633 and 10,403,075
  now, under the 24,025,103 of before copy on write; its budget is
  11.5M, down from 31M. The redirected-files (19,652,197), daemons
  (9,526,581) and two-writers (16,569,465) tests do not call `copy` and
  did not move. `tests/rstd.rs` counts the write calls of a one-block
  copy: 3, and 77 with the old chunk.

### 2026-12-02 · A set walks only the words it marks

`Bits` kept one range of words, from its lowest bit to its highest, and
`empty`, `remove_all`, `add_all` and `count` walked all of it. Since
data is copied on write, an overwrite takes a data block near the start
of the disk while nodes come from the end, so each commit's walks over
`fresh`, `freed`, `held` and `used` spanned the disk: about 4 fsd steps
a disk block on every append (the entry on copied and summed file
data). A change of its own (Eelco), since its failure mode is data
loss.

- **Two levels of marks.** `sum` has a bit for each word (20 words at
  19,683 blocks) and `top` a bit for each `sum` word; `set` and
  `add_all` set them, the walks visit only marked words, `is_empty` is
  `top == 0`, and only `empty` clears them. Every nonzero word must be
  marked at both levels: a word the walks miss is a block `empty`
  leaves in `fresh` (a committed block written in place) or one
  `remove_all` leaves in `used` (leaked until the next mount). A mark
  over a word that is zero again costs a visit, nothing more.
- **`top` because one level was not enough.** With `sum` alone, the
  20-word scan in every `is_empty` and walk cost an append at 243
  blocks about 10,000 steps (194,814 against 184,630); `top` takes that
  back to 186,039.
- **No `trailing_zeros`.** The file server's build cannot use it
  (detrytus does not translate LLVM's `cttz`), so the walks shift, a
  byte at a time over a clear byte.
- **Tested against a model.** `three_sets_against_a_model` makes 20,000
  random changes to three sets, blocks from both ends of 19,683, and
  compares each with a plain array of flags, the running count
  included; it fails on each of six planted marking bugs.

**What it costs and saves**, fsd user steps per append (`echo 123456789
>> g`, (n = 25 less n = 5) / 20, a step trace at 1 hart, seed 1958, the
method of that entry's investigation), measured 2026-12-02:

| per append | 243 | 6,561 | 19,683 |
|---|---|---|---|
| before (8803633) | 184,630 | 210,480 | 264,278 |
| 8803633 and this change | 186,039 | 187,003 | 187,012 |

`Bits` itself now costs 2,100 to 3,000 steps of an append at every size
(1,400 to 52,000 before); the walks still grow a little with where the
marked words lie, within the bound of 20 `top` bits and 32 `sum` bits a
marked word. The server's image: 83,745 trytes before, 84,483 after, of
88,573; its stack 9,225 both, of 9,597.

### 2026-12-02 · Small files live in the tree

A file of a few hundred trytes took a whole block of 19,683, and every
first read of one loaded and summed that block. Format 6 keeps a
regular file of at most `INLINE_MAX` trytes as the value of a
`[ino, K_INLINE]` item, in its leaf (docs/filesystem.md, Small files).
`FS_VERSION` 6, no converter: a disk of format 5 is rebuilt, as for
earlier formats.

- **Inline or extents, never both.** A write to a file with no extents
  that ends within `INLINE_MAX` goes inline; any other write to an
  inline file moves it to block 0, fresh and summed, and deletes the
  item, in the same transaction. One rule, checked by `goes`, so no
  file is ever read from two places, and the checker refuses one that
  has both. A truncation deletes whichever the file has and does not
  move a file back, which keeps the rule simple (Eelco's call); an
  emptied file has nothing to move, so its next small write goes
  inline.
- **2,187 trytes (3^7).** The value is then 729 words, so an inline
  item is under an eighth of a leaf and a leaf holds at least eight:
  a full leaf splits as it would for any item. The aim is a web site's
  small HTML, CSS and icon files; what was measured is a `make
  BLOCKS=243` disk, where it covers 10 of the 71 files, every file of
  `/etc` and two small programs, most programs being larger (2026-12-02).
- **No sum of its own.** The leaf's sum covers the value, so damage is
  found as a node's is, and `E_IO`, never wrong trytes.
- **In place, never through an Item.** `size_value` sizes the item in
  its leaf and returns where its words are; the caller reads or writes
  them there. `tree::Item` (15 words) and `VALUE_MAX` stay as they were,
  since a value-sized buffer would not fit the file server's stack.
- **One call for every reader and writer.** `read_at` and `write_at`
  hide which a file is, so the host tool and the file server share them,
  and a program's header is read from a window whatever holds it
  (`spawn` copies an inline program's value into one).
- **The size decides which lookup.** A file past `INLINE_MAX` cannot
  be inline (a size lags its data within a call, never leads it), so
  `write_at` and `read_at` go to its blocks without asking the tree;
  a file within it is nearly always inline, so `read_at` asks for its
  value first. The spec's anti-goal is a slower read path, since httpd
  reads on every request: the first version looked for an extent before
  the value and asked on every write whether a file was inline, one
  load more each, which in fsd ticks was about 12,000 a block file's
  append and 11,900 an inline file's later read (measured at 52f2b92).
  The inode the caller has just read is cached, so the size costs no
  lookup.
- **A repeat read of an inline file loads its leaf alone.** `read_at`
  remembers where it found a value (`vcache`, CACHED places like
  `icache` and `ecache`), each with the tree's generation, a count that
  every change to the tree moves on (`forget_for`, where put,
  size_value and delete start, so the splits and copies they make are
  inside it); an abort, a mount or a reset empties the cache. A place is
  used only at its own generation, so its validity never rests on
  reasoning about which keys a change moved. It is used only while the
  leaf's slot is still checked: a leaf read again from the disk takes
  the lookup, which also asks the parent whether it is the node written
  there, as `read_block` takes a lookup for a block not checked. In fsd
  ticks a later read of a 243-tryte inline file went from 11,729 to
  7,201 over an empty file's (6,640 for a cached block on main).
- **What the block rows' excess is** (a step trace, fsd's user steps by
  function and caller, 2026-12-02). Of an append's 6,235 more steps
  than main, 4,620 is a node's sum: a node's sum covers its used words,
  and the leaf holding a file's records also holds the inline files'
  values (924 words more there, five steps each). That is the price of
  small files in the tree. Of a later block read's 4,224 more, about
  1,760 is the size check's `iget` (a copy of the inode's record) and a
  second position split (+1,254 and +506, by step trace); the rest
  moves with the build: fsd's `memcpy`
  copies word by word only when its two ends fall alike against the
  three-tryte words, about 270 against 770 steps for an inode, and
  where they fall shifts with the image, so a change that runs on
  neither path moved a block read by 6,040 steps. Reading the size from
  the inode cache without the copy made the compiler stop inlining
  `iget` and cost more everywhere, which is why an earlier try at it
  measured worse. Taking the second `iget` out cleanly means the caller passing
  the inode it already holds (a signature change to `read_at` and
  `write_at`); left, since the build's own movement is larger than what
  it would save.
- **The file server took a sixth page.** Its image grew from 84,483 to
  92,859 trytes (2026-12-02, against e227af2, `fs_end - V_USER`; 92,802
  before `read_at`'s size check on an inline value, 91,755 before the
  place cache), past
  the 88,573 five pages hold, after cuts in the same change (one
  `write_block` body through `&mut dyn`, `up` never inlined) took back
  what they could; `user/fsd.s` works out `FS_PAGES` from the image's
  end, so it became 6 by itself, two more pages of RAM. Its stack is
  9,504 of 9,597 (9,225 before), 93 spare, which is now the tighter of
  the two limits.

**What it saves and costs**, measured 2026-12-02 against main (e227af2,
in a worktree of its own), one hart; docs/filesystem.md, Small files,
has the table. A `make BLOCKS=243` disk has 9 more free blocks (114
against 105: 10 files' blocks, less one boot block for the bigger
kernel), the smallest disk `make` builds is 134 blocks against 144, and
100 files of 500 trytes take 5 blocks, not 100 (the host tool). In fsd
ticks from `ps` ((n = 25 less n = 5) / 20, seed 1958, a 243-block disk),
the first read of a 243-tryte file after boot is 26,765 cheaper, a
`cp` onto one 52,840 cheaper and an append to one 30,721 cheaper; an
append that moves a file to a block costs 137,645 more than an append
into a committed block that it reads first. A later read of an inline
file costs 561 more than one of a block in a window, over an empty
file's. An append to a file in blocks is 7,203 above main and a later
read of one 10,373, with no lookup more (counted in loads by the
crate's tests); see "What the block rows' excess is" above, and the
empty file's `cat`, a path no build of this change touched, moved by up
to 1,601 between five builds. `make benchmark` takes 597,599,307 steps
against 586,390,825, with 738 commits against 762 (588,700,257 at
7f078eb, with the same 738 commits; not traced).

The step budgets did not move: the four that write much all fell (one
hart, `detrytus --stats`, step limit lifted): `cp` 10,434,827 to
10,187,434, redirected files 19,690,451 to 17,858,837, daemons
9,543,136 to 9,211,945, two writers 16,613,669 to 9,075,575 (at
7f078eb, before the place cache, not measured again). The
reserve's peaks with an inline file at `INLINE_MAX` (`reserve_tests`):
an unlink 5, a truncation 3, a rename replacing it 8, the worst call
still 9 of 27.

- **Limits.**
  - A truncation never moves a file back inline, so a file that grew
    past `INLINE_MAX` once keeps a block until it is emptied.
  - A first read of an inline file, or one after any change to the
    tree, is one lookup, where a block in a window with its extent
    cached is none.

### 2026-12-03 · The file server maps its stack at boot

`tools/server.py` refused a build whose deepest chain of calls passed
`STACK = 9840 - 243` (9,597), and the server's chain had reached 9,504,
so the next change to it would have met the check. The limit was stale.
It came in with dbcf5ad (2026-11-28), when a process's stack was the
lower half of its page with `V_ARGV`'s area at its bottom and nothing
mapped below, so a deeper chain overwrote memory silently. A day later
3c16960 gave every stack growth (`rk_fault`, `grow_stack`) and removed
`V_ARGV`, and did not touch `tools/server.py`. From then on the file
server's stack grew like any other, and the check guarded nothing at
run time while still deciding the build. Later entries quoting "of
9,597" (the five pages, the full disk, small files) record the check as
it stood, not a limit the machine enforced.

What a growing stack does risk is the page itself: `grow_stack` takes
it from the kernel's free list, and with none left the fault ends the
process. For the file server that is a call half done, with every
client then without files. So `fs_main` stores a zero into the lowest
word of leaf page `-FS_STACK_PAGES` before the Rust starts, which maps
pages -1 to -N in one fault at boot; they are never given back while it
lives. A machine too small for them loses the server at boot, loudly.
`FS_STACK_PAGES` is 1: three times the old room (29,520 trytes), for a
page of RAM out of 59,049 on a default machine. The tests' RAM formulas
add it for a build with the file server.

The check now means the frame walk against what boot mapped: down to
the lowest word fs_main's store maps, `V_USER - 9840 - FS_STACK_PAGES *
PAGE` (frames are whole words, so 9,840 of the half page's 9,841 trytes
count), less the largest frame of the assembly in `user/fsd.s` and
`user/fs_sum.s` (`ASM_LEAF`, read from those files the way the
translation is read: 3 trytes, `fs_find`'s word), which the walk over
the translation cannot see. A call through a pointer counts as a call
to every function whose address the translation stores as data: the
one there is, tryfs's `Fs::fill_block` calling a `&mut dyn FnMut`,
reaches the write closures of `inline::to_blocks` and `Server::write`,
which appear only in vtables, and the bound stays 9,504 with them.
Before this, a call through a pointer was not followed at all. What
the check guarantees is that no page is taken while the server serves
a call, not that memory is safe: past the budget the stack would still
grow.
System calls use none of the user stack (`kernel/trap.s` switches to
the process record) and the server catches no signals, so nothing else
needs room; a signal handler in it would.

Rejected: raising `STACK` to 9,838 with no runtime change (one more
change's worth of room, and the page still allocated mid-call past it),
and a fixed stack in the heap (directly above the image with no guard,
so an overflow would write code).

- **Measured, 2026-12-03.** Image 92,859 trytes, the same as before:
  the start code grew by 6 trytes and the translation's alignment took
  them. Deepest chain 9,504 of 29,520, the rename that replaces a file
  with extents (`Server::rename`, `rename_into`, `drop_link`,
  `free_data`, then the tree's `put`, `up` and `insert_at`). That figure
  is the walk's bound; the real rename of
  `test_the_deepest_call_takes_no_page` reaches between 6,530 and
  8,833 trytes (with `sp` started 1,008 lower it took no page, 3,312
  lower it took one).
- **`EXT_MAX`** (12, "File data is copied on write and summed") was
  sized against the stale limit. The room is there now for a longer
  extent if it is wanted; nothing here changes it.

### 2026-12-03 · svctl, and svcd's control channel

Step 3 of the service-users design (docs/superpowers/specs/
2026-12-02-svctl-design.md). An admin manages the daemons from the shell
with `svctl`, rcctl's verbs over `/etc/svc.d`, instead of editing files
and rebooting.

- **`svctl` edits the files, `svcd` runs the services.** Giving svcd
  the file verbs would put file writing, copying and key editing in the
  process root pages in at every boot, for a tool run rarely, and a bad
  call could do more to root. So svcd never writes a file: `enable`,
  `disable`, `set` and `get` are `svctl`'s, as root, under the file's own
  mode (a service file is 640 and may hold a secret, so `get` is root's
  too, with no check of svctl's), and each write is followed by a reread
  call. The price is two programs that know the file format, which is why
  `lib/rust/trysvc` exists. `tools/fs.py` is a third reader and stays
  Python; a test runs the same sample files through it and the crate and
  checks they agree.
- **One refusal, in the shared reader.** An `svc.cmd` of no words made
  svcd leave a file out but svctl write it. It is refused by `trysvc::parse`,
  on any line, so svcd, svctl and `put_services` cannot disagree about
  what a file says, and svctl does not write a file svcd would drop.
- **Process state and the file's word are two fields.** One state
  cannot say both how the process is and what the file says: a service
  started by hand whose file says off that then fails is failed and off,
  and one disabled while running is running and off. The line is
  `NAME STATE LISTED PID RESTARTS LAST`: STATE is the process
  (`disabled` is only a service that is off and has not been started
  since the files were read), LISTED what the files say. Rogue is
  derived by svctl, so svcd has no state for it, and `svctl ls on|off`
  answer from LISTED, not from a state that a failure would change.
- **Stop is a signal and an alarm, not a held call.** SIGTERM, SIGKILL
  after `GRACE` (3,000,000 ticks), from svcd's one alarm, always set to
  the earliest deadline. svcd keeps no list of waiting callers, so
  `svctl stop` and `restart` poll the status and say so when the service
  is still stopping after `GRACE` and 2,000,000 more. A second stop, or a
  reread, changes nothing about a stop in progress. A stopped service is
  not started again until asked; a restart always starts it, a rogue too.
- **A start's answer says whether it started.** svcd answered 0 to a
  start whatever `start()` did, so `svctl start` of a program that is not
  there exited 0 and said nothing, and a start of a stopping service (which
  ends stopped) did too. Now a start that leaves the service failed answers
  `SVC_NOSTART` plus the error, and a stopping one `E_BUSY`; svctl says
  `did not start: WHY` or `is stopping` and exits 1. The error is offset,
  not sent bare, because the bare one collides with svcd's own refusals: a
  missing program is `E_NOENT`, which already means "no such service", and
  svctl cannot tell the two apart from one number. Only a start a call asked
  for is answered; a service started again after a fault has no caller, and
  is said on the console.
- **A reread adds, never starts or stops.** New services are added
  unstarted, new settings apply at the next start, a running service
  whose file is gone or off keeps running as a rogue. A service started
  by hand whose file says off is retried on a fault like any other, since
  svcd has no reason to treat it otherwise; one whose file is gone is
  dropped when it ends unasked.
- **Services ship off, in `/usr/share/svc`.** The repository keeps one
  copy of each, each `svc.disabled=1`, and the build enables dhcp and sshd
  (the Makefile's `ENABLED`) the way `svctl enable` would, byte for byte
  (`enable_text`, pinned by a test). `etc/svc.d` left the repository.
  Naming a service `svctl` cannot reach by file (a name past `NAME_MAX`,
  one with a space, one of `/etc/init`'s programs) is refused before svcd
  is asked.
- **A temporary file of the run's own.** svctl wrote through one fixed
  name in `/etc/svc.d`, so two root edits at once could delete each
  other's file or put one service's text under another's group. It now
  writes `.svctl.` and its process number, made new at mode 600 (a name
  that svcd's `valid_name` keeps out of its list, and short enough for a
  service name at the limit). A file left by a killed run is not taken: a
  run with that number fails on it, naming it, and the admin removes it.
  Running svctl again gets another number (process numbers are handed out
  round robin, `free_slot` in `kernel/rust/trykern/src/mm.rs`), so the
  leftover blocks nothing until the table has wrapped round to its number.
- **Names.** `svc` takes the 8th of the kernel's 9 names (docs/kernel.md,
  Names): one is left.

Measured on 2026-12-03, by the method of "svcd's boot, measured" above
(exact counts from detrytus `--stats`, one hart unless it says three, the
init test's disk: the repository's `/etc/init`, the shell asleep until
svcd was done, so `sleep 6000000` then `exit`). Both columns were built
and measured the same day: origin/main at 71ffdff (small files inline,
the file server's stack mapped at boot; no svctl), and this branch rebased
onto it. "4 files" is the old repository's `/etc/svc.d` (dhcp and sshd on,
telnetd and httpd off) and so like for like; "2 files" is what `make` and
`repository_services()` build now (the two enabled files; the other two
sit in `/usr/share/svc`, which svcd never reads).

| | 71ffdff | the svctl branch |
|---|---|---|
| svcd's program file (`built` for `sbin/svcd.rs`) | 35,361 trytes | 41,914 |
| svcd's image pages | 3 | 3 |
| `sbin/svctl.rs` file, pages | none | 37,868, 3 |
| boot, 4 files | 9,231,211 | 9,422,004 |
| boot, 2 files | not built | 8,596,313 |
| boot, 2 files, three harts | 8,438,936 (4 files) | 7,819,482 |
| the same boot without svcd in `/etc/init` | 4,407,545 | 4,405,187 |
| the init test's session, 4 files | 11,599,756 | 11,796,329 |
| the init test's session, 2 files | not built | 10,974,487 |
| the same, three harts (2 files on the branch) | 7,798,382 (4 files) | 9,256,094 |
| the session without svcd in `/etc/init` | 6,709,732 | 6,705,191 |
| the AGENTS.md example, fresh `make BLOCKS=243` disk | 15,855,496 | 15,248,114 |
| the same with `/sbin/svcd` left out of `/etc/init` | 10,924,284 | 10,964,550 |

(The example without svcd is the same fresh disk with `/etc/init`
replaced by `tools/fs.py put`. AGENTS.md before this change said
15,837,191 for the base, taken at an earlier commit: the spread between
commits is a few thousand steps, and a rerun of one disk is a dozen. A
disk run twice is cheaper the second time, no access time left to
commit, so each figure is of a fresh copy.)

Before #155 and #156 the same comparison against ac6ca89 gave svcd
35,361 trytes there and 41,830 here, 4-file boot 8,605,343 against
8,692,166 and session 10,926,577 against 11,021,016; the method was
checked then by rebuilding ac6ca89 (8,605,343 where the entry above has
8,605,347).

So svcd grew by 6,553 trytes (19%) for the channel, the reread and the
review fixes, and its boot, like for like, by 190,793 steps (2.1%; it
was 1.0% before #155 and #156, and why it grew was not looked into). It
took no page more: measured 2026-12-03 from the program files the build
makes (`built`, the header's image size, by the kernel's own rule in
`spawn_file`, `kernel/rust/trykern/src/mm.rs`: the first page holds
`EXEC_LOW` = 9,843 trytes of image and each page after it `PAGE` =
19,683), svcd's image is 3 pages on both (35,355 and 41,908 trytes of
image) and svctl's 3 (37,862), so a fourth page begins past 49,209
trytes of image, 7,301 more than svcd's now. That counts the image
alone, not the stack or heap pages a running process adds, which `ps`
shows with it. What makes the shipped boot cheaper is that `/etc/svc.d`
now holds the two enabled files and svcd never lists, stats or reads
`/usr/share/svc`: 825,691 steps fewer in the boot and 821,842 in the
session, on one hart, than the same branch with four files (a first read
of a file is about 274,000 steps, a stat about 90,000, as measured
above). The 3-hart session went the other way, 9,256,094 where the base
had 7,798,382, while the 3-hart boot with the sleep fell (8,438,936 to
7,819,482), so it is the session's, not the boot's. It is in no budget.
A guess, not tested: on three harts the session ends when the shell
does, so how much of svcd's work has been done by then moves with how
long svcd's own boot takes.

`svctl disable dhcp` cost about 4,210,000 steps on one hart beyond the
same run without it, 2,880,000 more than `svctl ls on` (a spawn and a
directory read, 1,330,000): a file write, a rename, a chown and a chmod
through the file server, and a reread, not broken down further. That was
measured at ac6ca89 plus this branch, before #155, and not repeated. The
grace is 3,000,000 ticks, and how steps and ticks compare was not
measured, so whether this is "about the grace" is open; a script that
disables and then checks should not assume it is quick.

`SESSION_STEPS` (13,000,000) is 18% over the 2-file session (15.6% of
the budget) and the AGENTS.md budget (18,000,000) 18% over its example
(15.3% of it); neither is raised. The base was already thinner: 12% and
14% over (11% and 12% of the budgets).

### 2026-12-03 · The file server copies by words at any alignment

The file server's `fs$memcpy` and `fs$memmove` moved whole words only
when dst and src sat alike on the 3-tryte words, and `memmove` copied
backward a tryte at a time whatever the alignment. Rust lays data out 8
trytes to a unit, and 8 is 2 more than a multiple of 3, so whether a
copy's two ends sit alike is close to a coin toss, and it flips with a
frame's size, a field's order, the inode cache's slot (136 trytes a
slot) or the heap's start. An investigation at 71ffdff found 19% of
fsd's user steps in these copies, 89% of them a tryte at a time, and a
misaligned inode copy (128 trytes) at about 2.8 times an aligned one,
so unrelated changes moved the read path's figures by hundreds of steps
a copy (filesystem.md, Small files, says the same of the place cache).

Now every copy goes by words. Trytes go one at a time until dst is at
a word's first tryte, then a whole dst word at a time, then the last
few. Where src sits alike a dst word is a src word; where not, its
three trytes are in two src words, `lo` below and `hi` above, and the
word is `(lo >> k) + (hi << (27 - k))`, k 9 or 18 trits: the two parts
share no trit, so the sum is exact. Two dst words a turn, so that the
word read as one's `hi` is the next one's `lo` without a move. A
`memmove` with dst above src does the mirror image from the end down.
The routines are in `user/fs_copy.s`, which `user/fsd.s` includes, so
that a test can assemble them alone; `tools/server.py` reads it with
the others for `ASM_LEAF` (they take no frame, so it stays 3).

Why no tryte is lost or invented: stores are whole dst words inside
`[dst, dst + n)` and single trytes outside them, so nothing past either
end is written. Every src word read holds a tryte the dst word being
built needs, so a read passes the source's ends by at most two trytes
and never reaches a page the source does not touch (a word never
straddles a page). The copy runs in the direction that reads each src
tryte before any store reaches it, and a word held over from one turn
to the next was read before the stores since, so an overlap either way
gives what a copy through a temporary gives. The remainders are `remr`'s
(-1, 0 or +1 for either sign); `rem`'s takes a negative address's sign,
and the kernel's addresses are negative, although the server's are not.

- **Tested on the bare machine** (`tests/test_fsd_copy.py`), not under
  the kernel, because a process's addresses are all positive: each
  program makes its own page tables, maps its data at positive or at
  negative virtual addresses, and runs the cases in ring 0, translated
  as the server is. The cases are the prototype's exhaustive set
  (memcpy at dst and src offsets 0 to 5, memmove at src offsets 6 to 11
  and overlaps -6 to +7, each at lengths 0 to 31, 40, 59 to 61, 120, 128
  and 184): 4,680 at each base, every tryte of each region, guards
  included, compared with a copy through a temporary worked out in
  Python. A source alone at either edge of a page whose neighbours are
  not mapped, at each of a word's three trytes, shows the reads keep to
  its words: a read past them faults. A third test holds the cost of a
  misaligned copy and of a backward one within 1.5 times an aligned
  forward copy. They run at one hart count only: the other harts
  start stopped, so a second run would repeat the first. `FS_COPY`
  names another routines file to run them on (and warns that it does).
- **Seen to fail.** The model test passed on the old routines and the
  step test failed on them (780 against 282 steps). Of the prototype's
  broken variants, a `tins` 8 trits wide failed 144 cases and both edge
  runs, a backward `shi` by -17 failed 72 cases and both edge runs, and
  a word loop that stops one word early (`bgt` for `bge`) passed, as it
  should: the tail copies that word a tryte at a time, the same trytes.
  On the new routines, an end one tryte late, a left shift of 17, a
  forward copy for an overlap upward and a backward pair loop that runs
  one word low each fail the model test; an extra read of the word past
  `hi` fails only the edge test, and `rem` for `remr` fails the model
  test only at the negative base (at positive addresses it lands on the
  right word by luck, reading one it should not, which the edge test
  catches).
- **Rejected:** the prototype's four misaligned loops (`shi` and `tins`
  per case and direction, one word a turn), 1.55 times the aligned cost
  for an inode and twice the code; unrolling the aligned loop as well,
  which would make aligned copies cheaper but widen the spread this is
  for; aligning Rust's data to 3 trytes, which `repr(align)` cannot do
  (powers of 2 only).

**Measured**, 2026-12-03, against f3fd50f in a worktree of its own.
The routine's steps (the test's `instret` around the call):

| copy | before | now |
|---|---|---|
| 128 trytes, alike | 282 | 240 |
| 128 trytes, not alike | 780 | 314 |
| 1,500 trytes forward, alike | 3,018 | 2,518 |
| 1,500 trytes forward, not alike | 9,012 | 3,279 |
| 1,500 trytes backward, alike | 9,008 | 2,518 |
| 1,500 trytes backward, not alike | 9,008 | 3,294 |

fsd's user ticks from `ps` per command, (n = 25 less n = 5) / 20, one
hart, seed 1958, the clock at 2027-01-01, a 243-block disk: a later
`cat` of a 2,500-tryte file in blocks 96,040 to 82,361 (-14%), of a
243-tryte inline file 27,278 to 22,979 (-16%), and `echo 123456789 >>`
the block file 199,908 to 186,340 (-7%). Steps, step limit lifted, one
hart: `cp`'s test 10,225,332 to 9,907,709 (budget 25M), redirected files
17,909,230 to 17,634,784 (20M), the daemons 8,596,311 to 8,471,766
(10M), two writers 9,095,719 to 8,864,417 (20M). `make benchmark`
588,147,458 to 585,830,035 steps, which also moves with how the pipe's
processes are scheduled. The server's image 92,859 to 93,075 trytes,
still 6 pages; its deepest chain 9,504 of 29,520 both.

- **Not here.** `memset` goes by words already; `ll$ld4` and `ll$st4`
  cost as much as the copies did, from a byte a tryte, not alignment;
  the kernel's `copyin` and `copyout` (`kernel/rt.s`) still go by words
  only when both ends start a word, and would take the same change.

**Second step: the cached inode is lent, not copied out.** Three of the
four copies of a cached read were `iget` handing out the inode (128
trytes) to code that read a field or two of it, and the fourth was
`atime_due` doing the same inside `Server::accessed`. `Fs::with_inode(ino,
f)` (`ops.rs`) gives `f` a `&Inode` into the cache's slot: on a hit no
copy, on a miss the record is read in as `iget` does (`read_inode`, kept
out of line so that the generic part is small and the reads that hit
carry no Item), same errors. `iget` is now `with_inode(ino, |n| *n)`,
for what changes an inode and puts it back. Used by `read_at` and
`goes` (the size and type), `atime_due` and `accessed` (the times),
and the file server's `read` (type, size), `write` (the size, for the
append position; the inode it changes is read again after `write_at`,
as before) and `lseek` to the end. The paths that pass an inode on
(`lookup`, `walk_path_with`, `writable`, `stat`) still copy, as the
callee takes `&Inode` and `&mut self` together.

Why it never lends a stale or half-written inode: the slot is what
the cache holds, and every change to the tree drops it (`forget_for`,
at the start of each put, delete and split) or replaces it (`iput`,
after the put), an abort drops them all, so what is lent is what an
`iget` would copy. `f` gets the record alone while `self` is borrowed
for the call, so it can change nothing, and it cannot keep the
reference. Tests (`lib/rust/tryfs/src/tests.rs`): the lend equals
the tree's own record, decoded, for a file, a directory and the root,
warm and after a mount (not `iget`, which lends through it), and a missing
inode gives E_IO without running `f`; after an `iput` of a new size
and mode, before and after a commit and a mount, the lend shows them;
after an abort it shows the committed record, not the put; and the
reference lent is the cache's own slot, on a hit and after a miss over
a cache of 4 with 6 files (seen to fail on a `with_inode` that copies
`iget`'s result). Counting copies is not possible in the crate's tests,
so that last test is the pointer check, and the step counts below are
the measure of the read path.

Test hygiene from Task 1's review, in `tests/test_fsd_copy.py`: the
module overrides the `harts` fixture with one that is not parametrised,
so the 3-hart duplicates are not collected (159 tests, where the
suite's skip count had 159 more); `FS_COPY` set in the environment now
warns, naming the file the tests run; the step test bounds the backward
copy with src 6 trytes into a word and dst 4 above it (not alike, 3,294
steps, 1.31 times the aligned forward copy's 2,518) as well as dst 3
above (alike).

**Measured again**, 2026-12-03, the same five figures and the same
method, against 1c78037 (the first step; one figure, the block read at
n = 5, 1,455,336, reproduced in a worktree of its own to check the
harness) and f3fd50f:

| fsd ticks per command | f3fd50f | 1c78037 | now |
|---|---|---|---|
| `cat` of 2,500 trytes in blocks, cached | 96,040 | 82,361 | 68,262 |
| `cat` of 243 trytes inline, repeat | 27,278 | 22,979 | 21,629 |
| `echo 123456789 >>` the block file | 199,908 | 186,340 | 185,445 |

| steps, limit lifted, one hart | budget | f3fd50f | 1c78037 | now |
|---|---|---|---|---|
| `cp`'s test | 25M | 10,225,332 | 9,907,709 | 9,903,163 |
| `cp` over a longer file | 25M | 4,152,457 | 4,104,618 | 4,101,867 |
| redirected files | 20M | 17,909,230 | 17,634,784 | 17,593,771 |
| the daemons | 10M | 8,596,311 | 8,471,766 | 8,459,061 |
| two writers | 20M | 9,095,719 | 8,864,417 | 8,808,073 |

`make benchmark`: 588,147,458, then 585,830,035, now 584,097,024 steps
(it moves with pipe scheduling as well). The server's image 93,075 to
93,730 trytes (each use of `with_inode` is an instance of the generic
function; 6 pages, room 118,098); its deepest chain 9,504 of 29,520,
unchanged.

### 2026-12-03 · A failed pipe read or write takes or adds nothing

The pipe server took a read's trytes out of the ring (`pp_take`, which
moved the head and count) before `SYS_COPYOUT`, so a read whose copy
failed answered `E_FAULT` with the trytes gone for every reader. Found
while measuring piped's slot scans: write 5, close the write end, read
into an address nobody has, then read 9, and the last read gave 0, not
5. The owner's order is data safety, then correct signals, then speed,
and a call that reports an error did not happen.

- **A read copies straight from the ring, then takes.** One copy out,
  or two when what the pipe holds runs past its buffer's end; the head
  and count move only once both have succeeded, so a failure in the
  second leaves everything in place (the caller's buffer may hold the
  first part, as a failed Unix read may leave its buffer). Staging
  through `pp_tmp`, copying the trytes there without taking them, was
  the smaller change but kept a loop of 11 instructions a tryte
  (counted from the source) on every read; copying from the ring drops
  it. `pp_take` is gone; writes keep
  `pp_put` and `pp_tmp`.
- **A held reader killed before it is answered** took the same path,
  with the copy failing `E_NOPROC`: a kill readies the reader at once,
  but the server hears `NOTE_ENDED` only once it has gone, and the run
  queue is first come, first served. The test closes a second pipe's
  read end before the kill, so `NOTE_CLOSED` queues the server ahead of
  the dying child; red on one hart, where that order holds. Elsewhere
  it passes without reaching the failing copy.
- **The answer is the commit point.** A reader killed after its copy
  succeeded but before the reply (another hart, or a timer preemption,
  in the dozen instructions between) made the reply fail `E_NOPROC`
  with the ring already moved. Now the server answers once the copies
  succeed and moves the head and count only if the reply returned 0;
  the server is one thread, so nothing touches the ring between the
  copy and the reply, and a kill after a successful reply is a kill
  after the read. No test lands a kill in that window deterministically.
  Checked once by hand instead: a throwaway piped that killed a reader
  (not init) itself just before answering lost the 5 trytes with the
  old order (init then read 0) and kept them with this one (init read
  5).
- **The write side had no half-written chunk**: each chunk is copied in
  to `pp_tmp` before the ring changes. It had the same fault across
  chunks: a write whose later chunk failed answered `E_FAULT` with the
  earlier ones in the pipe, where a reader may have them. It now answers
  how much went in, as a Unix write does, and `E_FAULT` only when none
  did; the 2026-11-22 rule that a writer never sees a short count holds
  for every write whose buffer is the caller's. Checking the whole
  buffer before the first chunk was rejected: a thread of the writer
  can change its memory while the call is held, so the check proves
  nothing by the last chunk.
- **Pinned, not promised**: two readers of one pipe, the lower process
  gets data first; two writers past the room, the lower process goes
  ahead even when the higher was held first, its whole write landing
  between the other's first 729 trytes and the rest. Both follow from
  `pp_serve` walking the slots in order. The tests gate the later
  process on init's word and poll `SYS_PROC` until each is held, so
  arrival is the same on one hart and three, and both fail when the
  walk runs from the top down.
- **A write with chunks in when its last reader goes answers the
  count** (the owner decided, 2026-12-03, as Linux does). It answered
  `E_PIPE` though part of it had gone in, and the reader may have had
  some of that before it closed. Now it answers how much went in and is
  still sent `SIGPIPE`, so a writer that does not catch or ignore it
  ends as before; one that does sees the count, and its next write is
  `E_PIPE`. A write with none of it in is `E_PIPE`, as before. trystd's
  `write_all` writes again after a short count, so a Rust writer still
  ends with `BrokenPipe`. The owner kept the other two answers as they
  are: a write whose buffer fails part way answers the count, and a
  read round the ring whose second copy fails is `E_FAULT` and takes
  nothing.

### 2026-12-03 · receive walks only the slots that may be calling

`receive` found its next caller by walking the process table from the
slot after `PCB_TURN`, wrapping, to the first process in `ST_CALL` to
it: 8 steps a slot, and a whole lap for a server with one client, which
finds that client again 242 slots on. On `make benchmark` that was
46.2M steps, 7.7% (an investigation of the all-slot scans, 2026-12-03,
at b61320d). The order those walks give is now the rule
(docs/kernel.md, Messages for servers): callers waiting together are
taken round robin by slot, from the one after the last taken.

- **Calling slots.** Each server keeps `PCB_CALL_LO` and `PCB_CALL_HI`
  (trytes 162 and 165, free since `PCB_NOTES` outgrew them). `call`,
  the only place a process starts to call, sets both to the caller's
  slot when `PCB_CALLERS` is 0, else widens them to take it in. So
  while `PCB_CALLERS` counts any, every caller is in them; a caller
  that leaves (taken, killed, cut short by a signal, its server gone)
  leaves them as wide as they were, which costs a visit, nothing more.
- **The same lap, over fewer slots.** `next_caller(after, start, end)`
  walks from the slot after `PCB_TURN` (or `start`, if later) up to
  `end`, then from `start` up to `PCB_TURN`: the slots from `start` to
  `end` in the order a lap of the whole table takes them. No slot
  outside the calling slots calls, so the first caller found in them is
  the one the whole lap would find, and the order cannot change.
- **The whole table if they find nobody.** If the calling slots hold
  no caller while `PCB_CALLERS` says one waits, they were kept wrong,
  and `receive` walks the whole table (`next_caller` over all of it),
  as before: a mistake in them costs time, never a call. For the same
  promise `receive` clamps them to the table's slot numbers before they
  become addresses: `call` stores only slot numbers, but a wrong value
  must never walk past the table, or between two records' starts.
- **Set at call, not reset at receive.** The plan had `receive` reset
  them when `PCB_CALLERS` is 0, and `call` widen from there. Setting
  them in `call`, in the statement that counts the caller, keeps the
  rule in one place, needs no value for "none" (a reset to something
  `call` widens from), and a new slot's zeroed record needs nothing.
  Both keep the same rule; this one has one writer.
- **Where it degrades.** A server whose callers never all leave keeps
  widening: with one client at a low slot and others marching up the
  table, it walks toward the whole lap again, today's cost at worst. A
  set of calling slots per server, checked on each find, is the next
  step if a workload shows that.

**Tests** (`tests/test_ipc.py`), all passing before the change and
after, at one hart and three: several waiting callers come in the
order after the last taken; callers at 240 to 242 and 1 and 2 wrap; a
waiting caller killed is never received; a call cut short by a caught
signal gets `E_INTR` and its second call comes once; a server that
ends fails each call, held or waiting, once; a child abandoned while
loading, whose zeroed record names process 0 as its peer, is never a
caller of process 0. Walking from the table's first slot instead of
after `PCB_TURN` fails the first two, and so does starting the bounded
walk at `PCB_CALL_LO`. The fallback has its own: the first test on a
copy of the kernel whose system-call entry sets the caller's own
calling slots (`kernel_with_bounds`, with `build`'s new `kernel=`).
Set empty, so that every `receive` finds nobody in them, it serves
each caller once, in the same order, and without the fallback the
machine stops with "deadlock, every process is waiting". Set outside
the table (-5 and 1,000), it does the same, and without the clamp
receive serves 3, 4 and 5 and loses the calls of 1 and 2. Every test above
still passes when `call` never resets the bounds (they only widen), so
one more holds the narrowing to a step budget:
`test_receive_walks_only_the_slots_calling_now`, at one hart, where the
step count does not move between runs, has init call a server after
a caller in slot 240 has come and gone. Per call (60 calls less 20):
2,753 steps, 4,675 with no reset, 4,493 with the whole table's walk;
the bound is 3,600.

**Measured**, 2026-12-03, one hart, detrytus `--stats` for the steps
and a `--trace` of the same runs for the steps whose pc lies in
`rk_sys_receive` or `next_caller` (every server's receives, sleeping
ones too), per request as (n = 120 less n = 40) / 80 requests; the
programs make that many `FS_GETCWD` calls to the file server, or that
many one-tryte write and read pairs on a pipe:

| per request | before (d991a2f) | after |
|---|---|---|
| file-server call, all steps | 25,378 | 20,079 |
| file-server call, in receive | 6,424 | 735 |
| pipe request, all steps | 10,072 | 8,307 |
| pipe request, in receive | 2,140 | 245 |

`make benchmark`: 584,097,024 steps before, 565,952,261 after (-3.1%),
the same `wc` line. The investigation expected about 7.4% from
receive's walks alone. Counted on the benchmark under the debugger (a
kernel that counts, in each server's record, the slots its walks visit:
not committed), the bounds do what they should: piped took 32,147
callers in 32,879 visits, 1.02 a call against 150.6 before; diskd
2,217 in 2,217, the file server 1,074 in 1,081; no whole-table walk at
all. So the walks save about the 45M expected; the rest of the
gap is piped itself. With `ps` after the benchmark's pipeline (the
review, 2026-12-03), piped's user-mode time went from 137,555,531
ticks before to 158,879,545 after, about 21.3M more, while the file
server's and diskd's stayed within a few hundred ticks: once receive
is faster, piped does more of its own work each time it wakes, and
its slot loop (its passes over all 243 slots) is the next target, on
a branch of its own. The fixed workloads above, where scheduling
cannot move, show the saving in receive whole.

### 2026-12-03 · The pipe server walks only its held calls

`pp_serve` walked all 243 `pp_kinds` entries after every held read or
write and every end closing, again while anything moved, at 9
instructions a slot. On `make benchmark` that was about 21% of all
steps, almost all of it on empty slots: 1.4 held calls a pass (the
slot-scan investigation). Two commits, the order unchanged.

- **A pointer stride.** The walk steps a pointer through `pp_kinds`
  with the end in a register: a load, a branch, an add and a compare a
  slot. The process number and offset are worked out only for a held
  call.
- **Bounds on the held slots.** `pp_lo` and `pp_hi` are the `pp_kinds`
  entries of the lowest and highest slot that may hold a call, and the
  walk covers only them, upward as before, so the order is the same:
  process order, again while anything moves. The one place a call is
  held (`pp_read` and `pp_write`, shared code) widens them. Each pass
  sets them to the calls it leaves held: nothing is held during a pass,
  since the server is one thread and holds only on a call it receives,
  and the pass visits every held call. Bounds too wide only cost steps,
  so nothing else narrows them: `NOTE_ENDED` clears a call and leaves
  the bounds, and a count, which would drop for a process that held
  nothing, was rejected for that reason. Empty is `pp_lo` past the last
  entry and `pp_hi` before the first.
- **Rejected: a list of held calls** in slot order, or serving only the
  pipe an event touched. Each saves no more here, where a pipeline's
  processes sit in neighbouring slots, and a list that disagrees with
  `pp_kinds` is a call never answered, where a bound that is too wide
  is only slower.
- **Pinned**: held calls on two pipes from slots 2, 3, 241 and 242 come
  in process order (the 2026-12-03 pins at both ends of the table);
  processes that held nothing ending around a held reader; calls held
  below and above what the last pass left held. They passed before
  either commit; the order tests fail with the walk run from the top
  down, and the bounds tests with each upkeep step taken out (no widen
  of either bound, no recompute of either, a hold that replaces rather
  than widens, a walk that stops short of `pp_hi`).

**Measured**, 2026-12-03, one hart. piped's own steps per pipe request
(5 trytes written or read from slot 0 on its own pipe, 50 against 150
pairs, trace steps at piped's code addresses) and every step of the
machine per request, and `make benchmark`:

| | piped per request | machine per request | benchmark |
|---|---|---|---|
| before (c8d8a6a) | 4,508.5 | 10,150.7 | 581,912,383 |
| pointer stride | 2,083.0 | 7,725.2 | 517,043,615 |
| and bounds | 161.0 | 5,803.2 | 466,117,892 |

The benchmark's 115.8 million steps (19.9%) fall short of the
investigation's estimate of 127.7 million; its measurements carried
about 2 points of scheduling noise. A client in a high slot with
another held low costs the slots between them (at most the 243 every
pass cost before this change).
piped's image: 6,449 trytes past `V_USER` before, 6,500 after, of 9,842.

### 2026-12-03 · A failed TCP read or UDP receive takes nothing

The IP server's TCP read copied to the caller, then took the octets
from the receive buffer and acknowledged, whatever the copy did, and
only then answered. A read whose copy failed answered `E_FAULT` with
the octets gone, and a reader killed after its copy but before its
answer lost them too. It is the bug class piped had (2026-12-03, "A
failed pipe read or write takes or adds nothing"), seen while tracing
held signals, and the rule is the same: a call that reports an error
did not happen.

- **A read copies, answers, then takes.** One copy: the receive buffer
  does not wrap, since what is read is shifted out (`ip_tshift`). A
  failed copy answers `E_FAULT` and takes nothing. A copy that succeeds
  is answered, and the octets are taken and acknowledged only if the
  reply returned 0; the server is one thread, so nothing touches the
  buffer in between. The window it offers is the room `IT_RLEN` leaves,
  so it grows only by what a read took.
- **A reader killed before its answer** keeps the octets for the next
  read. No test lands a kill there: data reaches a held read only after
  a segment has gone out through the network server and come back, and
  by then the killed reader has gone and the server has its
  `NOTE_ENDED`. Checked once by hand instead, with a throwaway server
  that killed a reader (not init) itself, with `KILL_ANY`: killed before
  its copy (which then fails `E_NOPROC`), init's next read gave 0 with
  the old order and 5 with this one; killed between copy and answer
  (the reply fails), the same.
- **A UDP receive whose copy fails keeps the datagram.** A kept
  datagram's slot was freed before the copy, and one that came while a
  receive waited was dropped when the copy failed. Now the slot is
  freed only once the copy succeeds, and the waiting receive's datagram
  is kept, as if no receive had waited, after the `E_FAULT` (and so
  dropped, as any datagram, when the slots are full). UDP may
  drop datagrams, and Linux drops one whose copy faults, but keeping it
  costs a few instructions and keeps the rule. A datagram too long for
  the buffer was still `E_NOROOM` and dropped: kept, it would be the
  oldest, and so the first, for every later receive. Since 2026-12-04
  ("A failed call leaves what it would have taken") no datagram is too
  long: a receive smaller than `DATAGRAM_MAX` + 6 is `E_INVAL` when it
  arrives, and `E_NOROOM` is gone from UDP. A receiver killed
  before its answer needs nothing kept: its port and what was kept for
  it go when it ends.
- **A TCP write whose copy fails part way answers how much went in.**
  It copies into the transmit buffer as there is room, and a later
  part's copy failing answered `E_FAULT` with the earlier parts queued
  and on their way. Now it answers the count, and `E_FAULT` only when
  none went in, as a pipe write does.
- **Safe as they were**: accept and connect give the descriptor, then
  answer; one killed in between holds a descriptor that closes as it
  ends, which closes the connection, as a listener that ends resets
  what it had not accepted. A ping, `IP_ADDRESS` and `IP_NAMESERVER`
  answer words only.
- **A write with some of it in when the connection is reset or times
  out answers the count** (the owner decided, 2026-12-03, as for a pipe
  write part in when its last reader goes). It answered `E_RESET` or
  `E_TIMEDOUT`, though the other end may have had part of it. The
  connection stays dead while its descriptor is held, so the next write
  is the error at once (a read gets anything still unread first); a write with none in is the error, as
  before. The test resets the connection by ending the listener that
  had not accepted it, with the write held: init waits for the writer's
  call to be held (`ST_REPLY`) before it tells the listener to end.

### 2026-12-03 · A one-page program that outgrows its page fails to assemble

- **The hazard**: an image takes one page unless its first word
  (`IMAGE_PAGES`) says more, and the next image starts right after. A
  one-page program whose last tryte passed `V_USER + 9841` was assembled
  over the next image's size word, and the build still passed. Measured
  by Sherlock: the boot panicked with a kernel trap, or `SYS_SPAWN`
  answered a pid for the wrong image, which is a call that reported
  success without having happened.
- **The guard**: each one-page image ends with a label and
  `.assert X_end <= V_USER + 9842`, as diskd, consd, piped, netd and ipd
  already did. Added to init, ping, pong, pingpong and demo's init. In
  the test harness `build()` adds one to prog0 to prog2 ("test program N
  outgrows its one page"). It is in `build()` and not `find_servers`,
  because `disk_program` shares `find_servers` for programs of several
  pages. fsd keeps its own, since it declares its size. 9,842 stays a
  bare number, as in those servers: `layout.s` has no constant for a
  page's upper half.
- **Boundary**: the page's last tryte is `V_USER + 9841`, so the end
  label may be `V_USER + 9842`. `.org` takes a word's centre, so
  `.org V_USER + 9840` puts the next tryte at `V_USER + 9839`; the
  tests use that to land the end exactly.
- **The kernel's side**: `image()` halts the boot walk with
  `program image N has a bad size word: X` (`HALT_NOINIT`) when
  `IMAGE_PAGES` is below 0 or above `1 + LEAF_HALF`, the most an address
  space holds. It still trusts a size inside that range: an image is a
  build artifact, and the assemblers' asserts are the real check. A walk
  that stays inside a smaller RAM is still caught by the too-little-memory
  check.
- **Not done**: `CALL_` in the harness still passes a failed lookup's
  error to `SYS_CALL` as a pid, which is how a lost server name showed up
  as `E_NOPROC`. With the size guard nothing known reaches it.

### 2026-12-03 · A held call's server hears its caller's caught signal

A caught signal cut short any blocking call but one a server had
received (`ST_REPLY`): the handler waited for the reply, which for a
pipe read, a socket accept or a TCP read may never come. The reason Signals
(2026-11-28) gave for not cutting such a call short, a stale reply
landing on the next call, still holds, and a worse one goes with it: part of the call
may have happened. Cut short with `E_INTR` while some of a write is in
a pipe, the call reports an error for something that happened, and
trystd's restart writes those trytes again. The owner's order is data
first, then signals that tell the truth, then speed; so the kernel
tells the server, and the server, which alone knows what the call did,
answers it (the held-signals investigation, 2026-12-03, option (a)).

- **`NOTE_INTR` (5), not `NOTE_SIGNAL`.** The IP server reads every
  `NOTE_SIGNAL` as "the network server has a frame", and a notify sent
  before the call would look like an interruption of it.
- **Marked in `post`, checked in `take_notice`.** When no thread can
  take a caught signal now, `tell_server` marks the first thread that
  lets it in and is `ST_REPLY` (`PCB_INTR`, tryte 168) and its server
  (`PCB_INTRS`, 171), and rouses the server. `receive` gives
  `NOTE_INTR` last of the notices, and only for a caller still held by
  that server with a signal its mask lets in, clearing each mark it
  passes. That check is what makes the stale-reply worry moot: a call
  answered first, a caller calling again (`ST_CALL`, which notices come
  before), or a signal another thread took, names nobody. A mark names
  at most once; a second signal while still held marks again, so a
  server that ignores the notice hears it once a signal.
- **Stopped or not.** A caught signal to a stopped process is told of,
  as the kernel already cuts short a stopped process's other waits; the
  thread parks on its way out of the reply and runs its handler after
  `SIGCONT`. Deferring to `SIGCONT` would need a hook in `unpark`, an
  easy one to forget.
- **A walk, not a per-server array.** A `PCB_SIGNALS`-style array of
  `NPROC` flags would cost 243 trytes in each of 243 records; the walk
  runs only after a signal finds a held thread.
- **Servers ignore notices they do not know** (docs/kernel.md,
  Messages for servers). diskd took every notice but `NOTE_IRQ` for
  `NOTE_ENDED` of the process it names, and would have dropped a
  signalled caller's read; fixed first. The pipe, console, network, IP,
  file servers, svcd, ntpd and init already ignored them. None answers
  `NOTE_INTR` yet: piped and consd are the next change, netd and ipd
  later (ipd's TCP read takes before it replies, a separate fix first).
- **Rejected: the kernel cuts the held call short** and tells the
  server it is gone. It loses or duplicates data on a part-way pipe or
  TCP write, and reports a sent frame as failed.

**Tests** (`tests/test_held_signals.py`, one hart and three) are listed
in the kernel commit; the decisive ones are no notice once the server
answered (red without the `ST_REPLY` check, on one hart, where the
handler has not yet run when the server looks) and none repeated after
the server ignored one (red without clearing the mark). The disk test
shows diskd's old loss only on three harts: on one, the readers run in
step and the signalled reader's read is always in flight, so its
interrupt comes first, the reply goes, and the kernel drops the stale
notice.

### 2026-12-03 · httpd serves static sites

Design: docs/superpowers/specs/2026-12-03-httpd-design.md. `sbin/httpd.rs`
was a demo for `fetch` to fetch from; it is now a static web server for
a caching proxy to put in front of, with a site per host name
(docs/kernel.md, Services). Its logic that needs no I/O is
`lib/rust/tryhttp`, host-tested with `cargo test` there.

- **One decision per place.** Names, roots and config are `tryhttp`'s;
  `sbin/httpd.rs` does the files and sockets. A refused config is
  httpd's exit 1 before it listens, not a half-working server.
- **Size.** Measured 2026-12-03 with `tools.fs.built(Path("sbin/httpd.rs"))`
  (the program file; the image is six trytes less), one build each: the
  demo on main at b92a52c, 27,778 trytes and 2 image pages; httpd at
  370ca63, 57,202 and 4 (2922890 builds the same file); at e4f7a11,
  after the final review's fixes, 57,282 and 4. By the
  kernel's rule (`spawn_file`, `kernel/rust/trykern/src/mm.rs`: 9,843
  trytes of image in the first page, 19,683 in each after it), a third
  page begins past 29,526, a fourth past 49,209 and a fifth past 68,892.
  Scratch builds, not kept, took parts out to see what each costs: the
  config (`tryhttp::config`, a fixed root instead) about 9,300 trytes, all
  date code (Date, Last-Modified, If-Modified-Since) about 10,900. The
  dates are most likely `i64` day arithmetic, which `detrytus ll` expands
  inline; a reviewer measured an `i32` variant at about 51,706, still 4
  pages, and it was not applied. Back to 3 pages wants about 8,070
  trytes off (57,282 - 49,209). This counts the image, not the stack or
  heap pages a running process adds.
- **Streaming.** A file is read and sent in a 2,187-byte buffer. A
  408,000-byte file was served byte-identical on a machine of 149 RAM
  pages (148 cannot start the session's pipeline: `sh: cannot start it:
  -3`), checked as bigger than the free trytes `free` reported and
  compared byte for byte on the host. The demo on the same machine
  exits 101 (its heap), with an empty reply (d2acd8f,
  `test_httpd_streams_a_file_bigger_than_its_heap`).
- **tryhttp parses date digits by hand.** `detrytus ll` cannot translate
  `llvm.smul.with.overflow.i64`, which `str::parse::<i64>` uses, so
  `parse_http_date` did not link (4d79672; detrytus docs/rust.md lists it
  under "Not yet"). `num()` folds the digits itself, which also stopped
  it taking `+6`.
- **A refused config is done, not failed.** The spec said svcd shows it
  in `svctl ls failed`. svcd counts any exit as `done`, and `failed` is
  for a service it gave up restarting after faults, so it is in `svctl ls
  stopped` and `svctl check httpd` exits 1 (corrected in the spec, dated).
  The reason is only on the console: svctl does not show the last exit.
  Not changed here.
- **Through a file is 404.** `NotADirectory` (`/index.html/x`) answers
  404, not 500. A directory without `index.html` is 403, there is no
  listing, and a request's path is escaped in the log, a 500's too
  (370ca63, found in review).
- **Not yet:** HTTP/1.1, keep-alive, concurrent connections and read
  timeouts. Every reply is HTTP/1.0 with `Connection: close`.

### 2026-12-03 · piped and consd answer a held caller's signal

The previous entry gave servers `NOTE_INTR`; none answered it, so a
process that caught a signal while reading an empty pipe or the console
still waited for input before its handler ran. The pipe and console
servers now answer it, and the kernel tells every held thread's server,
not the first alone. The order stays data first, then signals that tell
the truth, then speed.

- **Every held thread's server is told** (owner's decision).
  `tell_server` marked the first held thread that lets the signal in;
  with two threads held in two servers, a first server that ignores the
  notice kept the handler waiting behind a call the second would have
  answered. `take_notice`'s pending check already drops the rest once a
  thread takes the signal. Two servers that answer before the handler
  runs may both answer `E_INTR`; each is true, as nothing of either call
  happened. Rejected: telling the servers one at a time, the next only
  when one ignores; a server cannot say it ignored a notice, and a
  timeout would be a guess.
- **piped answers as the call stands.** A held read has taken nothing,
  since a read is held only while its pipe has nothing for it: `E_INTR`,
  and the next read gets what is written later. A held write answers the
  count that went in, or `E_INTR` if none, so trystd's restart writes
  only the rest (#159's rule, nothing leaves the buffer before its
  reply, is untouched: an `E_INTR` answer moves nothing). The caller's
  entry is cleared, so no pass moves anything for it; piped keeps no
  other queue of held callers (`PP_PIPE` is answered at once).
- **consd answers `E_INTR` only through `NOTE_INTR`, but at a stop.** At
  Ctrl-C or Ctrl-Z consd answered every held read of the foreground
  `E_INTR` whenever the kill came back `KILL_CAUGHT`, which also means
  ignored or blocked: a reader ignoring `SIGINT` got `E_INTR` for a
  signal that did nothing. Now the kernel names a reader that catches
  it, and one that ignores or blocks it keeps its read. A read is
  answered once, with all it gets, so a held read has had nothing and
  `E_INTR` never loses part of a line. consd has no Ctrl-\ key.
- **A stop still ends the foreground's held reads** (`KILL_STOPPED`;
  superseded the same day, next entry: the kernel tells the server). A
  stop tells no server, and a stopped reader that kept its read took
  what was typed after Ctrl-Z, meant for the shell: with that answer
  removed, the stop test's init got the `z` typed later and the stopped
  reader the `q` typed with the key. A process of a stopped group that
  itself ignores `SIGTSTP` still gets `E_INTR`, as before; trystd reads
  again. Rejected: leaving a stop's reads to `NOTE_INTR` too, which
  never comes for a stop, for that loss; and asking the kernel which
  readers stopped, a `SYS_PROC` per reader for a rare case.
- **A caught signal can lose the race to input, truthfully.** consd
  goes on reading after a caught Ctrl-C before its next `receive`, so
  input typed with the key, or the console closing, can answer the
  held read first; the read then reports what it got, the handler runs
  after, and the kernel drops the notice. Both are true answers.
- **Not yet answering**: the network server holds `NT_RECEIVE` until a
  frame comes, and the IP server holds UDP receives, TCP accepts and
  reads, and a TCP write while the peer's window is shut, all for as
  long as nothing arrives; those would gain from `NOTE_INTR` next (ipd's
  TCP read is fixed to take nothing on a failed reply, 2026-12-03). The
  disk server holds a read or write only while the disk works; the file
  server, svcd, ntpd and init answer each call at once.

**Tests**: `tests/test_held_signals.py` gains the two-server case (red on
the previous kernel on one hart and three); `tests/test_server_intr.py`
holds the pipe and console cases, the console ones typed in the debugger
so each key comes while the read is held. Hand mutants killed: piped's
read answering 0, write always `E_INTR` (the reader got 1,729 trytes)
or always the count; consd's notice answering 0 and the stop's answer
removed. Surviving, and equivalent: not clearing the entry in either
server (a pass that finds a caller no longer held fails its copy or
reply and takes nothing) and dropping the holds-nothing guard (the
kernel names only a held caller, and a reply to any other fails).

### 2026-12-03 · A stop tells the held calls' servers

The previous entry kept consd answering its foreground's held reads
`E_INTR` at Ctrl-Z, because a stop told no server and a stopped reader
that kept its read took what was typed after the key. The owner chose
the kernel's notice instead (review, concern 1): consd's only source of
`E_INTR` for its foreground is now `NOTE_INTR`.

- **A stop marks each held thread** (`stop()`, `mark_held`, shared with
  `tell_server`), and `take_notice` names a marked caller still held
  whose process is stopped, or which has a caught signal waiting
  (`signal::should_answer`). A `SIGCONT` before the server looks makes
  the mark name nobody. Servers answer as for a signal: piped's stopped
  reader gets `E_INTR` and what is written meanwhile waits for its next
  read; a stopped writer gets its count. True of each call, and trystd
  calls again after `SIGCONT`. Servers that ignore the notice (diskd,
  netd, ipd, fsd) hold the call as before.
- **`NOTE_INTR` comes first among the notices.** The notice alone was
  not enough: consd's next `receive` gave the console's `NOTE_IRQ` first,
  and the interrupt's drain handed the stopped reader the input typed
  with Ctrl-Z (init got the later z, 6 of 6 runs). `NOTE_INTR` is the
  one notice about a call the server holds now, checked as it is given,
  so putting it first costs the others one `receive` at most; it was
  last only because it came last. The proposal was to reuse `NOTE_INTR`
  as it stood; this order is the change it needed.
- **A key ends consd's pass.** Even with the order, the drain went on
  reading in the same pass and gave the input before consd received.
  After a key that signalled, consd arms the console and receives, so
  the notices come before the rest of what was typed. A key typed ahead
  and found at `CN_FOREGROUND` keeps going on: `cn_give` answers every
  held reader while the buffer holds anything, so none can be the
  foreground's.
- **No reader outside the foreground gets input.** `cn_give` asks
  `cn_ttin` before giving to any reader, and with a foreground set a
  reader of another group (init's aside) gets `SIGTTIN` and `E_INTR` or
  `E_IO`, never input; `getpgrp` maps a thread's slot to its process. A
  member of a stopped job that ignores `SIGTSTP` keeps its read while
  its group still has the console, as on a Unix terminal, and is sent
  `SIGTTIN` once the shell takes the console back. With no foreground
  (`NO_FOREGROUND`, as vi names), anyone may read, as before.
- **The thread bug goes with the stop loop.** `cn_kill` compared each
  reader's slot with `cn_fg`, a process number, so a non-main thread's
  read of a stopped foreground was missed. consd now compares no reader
  with the foreground; the kernel names the thread.
- **Each mark names a call at most once**, so one signal gives each held
  thread's server at most one notice (decision B, docs/kernel.md
  Signals). `E_INTR` always means call again, whoever answers it: a
  handler's interruption, a stopped process's held call, or `SIGTTIN`
  (docs/kernel.md Signals, `include/layout.s` getc rows).

**Tests**: `tests/test_held_signals.py`: a stop reaches the server, a
`SIGCONT` before it looks drops the notice, `NOTE_INTR` comes before a
notification. `tests/test_server_intr.py`: the Ctrl-Z input test without
consd's stop loop, a non-main thread's read of a stopped foreground, a
job member ignoring `SIGTSTP`, Ctrl-Z to a reader catching `SIGTSTP`,
and a stopped pipe reader. Each was red first, by the change it pins or
a mutant of it (listed in the commits).

### 2026-12-03 · receive takes no queued call of a stopped process

The previous entry ended a stopped process's held calls, but not one it
had made and no server had taken yet (ST_CALL). The review reproduced
it: a job's second thread queued a getc behind its first thread's long
write, Ctrl-Z stopped the job, and consd then took the getc and handed
it the q typed with the key, while the stopped job still owned the
console (init, as the shell, got r and s). A thread running on another
hart can also enter a call after `stop()` and before it parks.

- **Design B (Dax's ruling, owner-approved): `receive` never takes a
  queued call of a halted process**, one stopped or held
  (`signal::halted`, shared with `rk_signal`, `unpark`, `cont` and the
  process report). The test is in `first_caller`, so the bounded walk
  and the fallback lap both make it. The call stays queued, whole, and
  `unpark` wakes the server of each queued call when the process goes
  on. No new `E_INTR` anywhere, and `stop()`, `mark_held` and
  `should_answer` are unchanged.
- **Rejected: ending a stopped process's queued calls with `E_INTR`**
  (the review's patch). It would give `E_INTR` to calls to every
  server, and the file server's disk calls and the IP server's start do
  not call again: `kill -STOP` and `-CONT` of fsd could turn a queued
  block write into `E_IO`. Its late-entry check also rested on
  `PCB_SIGNOTE`, which `renote` can clear.
- **The held half is equivalent.** A held process has never run, so it
  has no call queued; `halted` covers it so that one predicate serves
  every use.
- **Cost, measured** (`make benchmark`, deterministic): 427,066,826
  steps before, 430,011,500 after, +0.69%, with no process stopped. It
  is the test on each caller `receive` finds, not the idle lap the
  ruling foresaw: read with full-word loads it was +0.82%; the stop and
  held words are now read as the small numbers they are, and taking the
  test out of the walk's loop saved only 16,000 steps more, so it stays
  in. While a stopped caller waits, `PCB_CALLERS` counts it, and an idle
  `receive` walks its calling slots and the whole table before it
  sleeps.
- **Two coupled rules keep consd's Ctrl-Z safe** (owner's note): the
  kernel gives `NOTE_INTR` before every other notice, and consd ends its
  pass over the input after a key that signalled. Either alone lets the
  input typed with the key reach the stopped reader (6 of 6 runs each,
  previous entries). Change neither without the other.

**Tests**: `tests/test_ipc.py` gains six (a stopped caller's call waits
whole for `SIGCONT`; `receive` passes over it to others; `SIGCONT` wakes
a server asleep with only that caller; the server ending fails the call
once; `SIGKILL` leaves no call behind; a caught signal cuts the queued
call short and it is made once after `SIGCONT`); the first three were
red before, the last three are guards that cannot be. In
`tests/test_server_intr.py`, the review's reproduction, with a guard
that reads the reader thread's record at the key (`ST_CALL` to the
console server), and the job continued in the foreground and in the
background; all three red before. Mutants: no `halted` test in
`first_caller` fails six of them, no wake in `unpark` fails the wake
test, and the held half alone survives, being equivalent.

### 2026-12-03 · A stopped process's threads keep their note

`renote` recomputed a thread's `PCB_SIGNOTE` from its signals alone, and
`resume` looks at that note only. A thread in user mode on another hart
when its process stopped could clear its own note in the kernel before
it parked, by `sigmask` or `sigreturn`, or start a thread, which began
with a note of its own computed the same way (`inherit_thread`), and run
on while the process was stopped. Sherlock reproduced all three on three
harts at 7477810 and at 2800ffc; on one hart the stop always finds the
process off the hart, and it parks as it resumes.

- **`renote` keeps the note set while the process is halted**
  (`signal::halted(t.space()) || waits_for(t)`), so `resume` parks the
  thread (`rk_signal`) whatever call it made. The other writers of the
  note were checked (Sherlock): `post`, `stop` and `jobs::join` only set
  it, `rk_signal` clears it only for an ending process or after its own
  stopped-or-held test, `deliver` renotes on the running path, and
  `unpark` returns early while the process is halted.
- **docs/kernel.md's Job control was already right** in saying a thread
  on another hart stops within a timer slice; it is now true by every
  route.
- **Not in this change**: Sherlock's side finding that on one hart
  `resume` re-arms the timer on every return to user mode, so a process
  that makes a call more than once a slice is never preempted
  (2026-11-21, "A timer slice starts when a process is resumed"). It is
  Dax's to rule on.

**Tests**: `tests/test_stopped_threads.py` (Sherlock's), one hart and
three: a program stopped while it calls `sigmask`, `sigreturn` or starts
a thread runs no user code while stopped, by its user-mode ticks
(`PI_CPU`), not by calls, which a stopped process may now leave queued.
The three-hart cases were red at 2800ffc and are green with the fix.

### 2026-12-03 · receive asks a caller's note before its process

`receive`'s test for a halted caller (2026-12-03, receive takes no
queued call of a stopped process) cost the benchmark 0.69% with no
process stopped: `c.space()` and two loads for every caller found. The
owner chose a cheaper filter: the caller's own `PCB_SIGNOTE`, one small
load, and `halted` only when it is set.

- **The invariant it rests on**: while a process is halted, each of its
  threads waiting in a call (`ST_CALL`) has its note set. `stop()` sets
  the note of every live thread as it sets `PCB_STOP`, and `jobs::join`
  sets it with `PCB_HELD`. Nothing clears it before the process goes on:
  `renote` keeps it set while halted (previous entry), and its callers
  either act on the running thread or a new one (`sigmask`,
  `sigreturn`, `deliver`, `inherit_thread`) or return early while halted
  (`unpark`); `rk_signal` acts only on the thread resuming, clearing the
  note after its own halted test or for an ending process, and
  `thread::end` has already taken an ending process's queued threads
  out of their calls, while trap entry ends a killed thread before any
  call it makes; `post` only sets it. A thread that enters a call on
  another hart after the stop had the note from `stop()` and cannot
  clear it on the way. This needs the previous entry's `renote` fix: a
  thread started while stopped began with no note before it.
- **A note set does not mean halted**: a caught signal sets the note of
  each thread that lets it in and wakes one, so another may stay queued
  with its note set and its process running. `receive` asks `halted`
  then, and takes the call.
- **Cost**: `make benchmark` 427,916,719 steps, against 427,066,826
  before the queued-call change (+0.20%) and 430,011,500 with `halted`
  alone (+0.69%). The `renote` fix alone costs 244 steps.

**Tests**: the queued-call tests already kill a `stop()` that leaves a
queued thread's note clear (tests 1 to 4 of `tests/test_ipc.py`' stopped
callers and the three queued-read console tests), and one that clears
every thread's note fails 25. `test_a_running_callers_queued_call_is_
taken_with_its_note_set` pins the second point: with the note as the
whole test, its second call is never taken.

### 2026-12-03 · ping waits a second for each reply

`bin/ping` waited 100,000 ticks (0.1 s) for each reply, and the first
ping's exchange, an ARP request and reply and then the echo and its
reply, all through ipd and netd, takes some 76,175 of them on one hart
by itself. Anything else that ran meanwhile pushed it past the limit:
the CI loopback step already checks the second ping for that reason
(2026-12-02, svcd's start). With the timer slice counted from dispatch
("A slice starts when a thread is dispatched"), the shell's
`close_strays` after a spawn (78 `close` calls, some 48,000 steps,
`bin/sh/run.rs`) is preempted into the window, and
`test_ping_in_the_shell_says_each_reply` and
`test_ifconfig_says_and_sets_the_address` lost their first ping on one
hart (Dax's ruling).

- **The wait is now 1,000,000 ticks**, a second, as ipd's `IPD_RTO`
  waits before it sends a TCP segment again, and as a host's ping waits.
  A ping that gets no reply takes a second longer to say so; the tests'
  unanswered pings (10.0.0.9) fit their step budgets as they are.
- **No other limit moved.** `IPD_ARPWAIT` and trystd's `DNS_WAIT`
  (200,000) may have the same exposure beside a busy process on one
  hart; not measured here.
- **CI checks the first ping again.** The loopback step checked only
  seq 2, since the first was lost whenever dhcp and sshd ran in its
  window (2026-12-02, svcd's start); with the longer wait it checks
  seq 1 as well (the owner's call).

### 2026-12-03 · eprintln! writes a line in one call

Standard error is not buffered, and trystd's `_eprint` handed the
format straight to `write_fmt`, which writes each piece of it with a
call of its own: `eprintln!("{}: {}", name, why)` was several writes,
and another process's output could land between them. On one hart
with the timer slice counted from dispatch ("A slice starts when a
thread is dispatched"), svcd's
"svcd: started httpd" line landed inside httpd's refusal of a bad
config, and `test_httpd_refuses_a_bad_config` failed; on more than one
hart it could already happen. Every `eprintln!` was exposed, and so is
the error a `main` returning `Result` prints (`process.rs`).

- **One call per line.** `_eprint` formats into a `LINE_MAX` (512)
  byte buffer on the stack, as `Line` does, and writes it with one
  `write_all`; text longer than that goes out in 512-byte pieces, so
  nothing is dropped, only no longer whole. No allocation: eprint works
  when the heap has run out. httpd itself is unchanged (Dax's ruling).
- **Its stack.** The buffer is some 520 trytes of the caller's stack,
  as `Line`'s is, plus core::fmt's frames. A thread's stack has no guard
  page and may be as small as 729 trytes (`MIN_STACK`): one that small
  could run past it into the heap. `Builder::stack_size` says so;
  `MIN_STACK` is unchanged, since whether 729 holds an `eprintln!` was
  not measured.
- **Tests.** trystd's host tests count the write calls:
  `eprint_writes_a_line_in_one_call` (6 writes before, 1 now) and
  `eprint_writes_what_outgrows_a_line_in_pieces` (1,202 bytes in 3).
  The first takes its arguments from variables: rustc folds literal
  arguments into the format string, which leaves one piece and passed
  before the change. The tearing itself shows only with the slice
  counted from dispatch, at one hart, in the httpd test.

### 2026-12-03 · A slice starts when a thread is dispatched

Refines 2026-11-21, "A timer slice starts when a process is resumed".
That entry meant a dispatched thread to have a whole `QUANTUM` from the
scheduling decision, but `resume` armed `stimecmp` at now + `QUANTUM`
on every return to user mode, and four paths return there without a
scheduling decision: a system call's return, `on_external`, the stack
fault fixup and a signal handler's start. A thread that kept making
system calls restarted its slice with each one and held its hart for
good: on one hart, an init that spawned a child looping on `getpid` and
yielded never ran again (Sherlock: 20,000,000 steps, against 301,173
with a child that spins without calls). The servers that hart 0's
interrupts wake, and a hart asked to leave, wait for a pick too, so
console input, network frames and hot-plug waited behind it, and the
network device's small receive queue drops frames while netd waits.

- **The slice is the thread's.** `pick` (`kernel/sched.s`), the only
  dispatch, stores now + `QUANTUM` in `PCB_SLICE` (174), a thread's own
  field that `claim` zeroes with the rest of the record; `resume` arms
  `stimecmp` from it, still no later than the earliest sleeper's time
  (`next_wake`). Every path into `resume` follows a pick for that
  thread: boot and `ksecondary` go to `pick`, a new thread or process
  is readied and picked, and `retry` runs after the pick that woke it.
  `on_timer` still writes `stimecmp`, which the pick after it replaces.
- **Its cost, the owner's choice.** A slice now includes the thread's
  own system calls, the lock waits in them and the interrupts hart 0
  serves while it runs; the 2026-11-21 neighbour case is unchanged,
  since time spent on other threads falls before the pick. Rejected
  (Dax): comparing the thread with the hart's last one (a stale
  `stimecmp`, and the alarm clamp to redo), and counting user ticks
  only (kernel time would be free to a thread that lives in calls).
- **Tests.** `test_the_timer_preempts_a_process_that_keeps_making_system_calls`
  (1 hart, and 3 harts with three children),
  `test_input_wakes_a_reader_while_another_process_keeps_making_system_calls`
  and `test_a_hart_held_by_a_process_making_system_calls_still_leaves`
  fail on the old `resume`; `test_an_alarm_set_by_a_busy_process_rings_on_time`
  guards the `next_wake` clamp, and fails without it. Starting a
  SIGALRM handler costs some 13,000 ticks wherever the alarm rings, so
  that test compares a loop of `getpid` with a loop of `yield`, each
  yield a pick that rings the alarm, rather than a fixed bound: without
  the clamp the `getpid` loop was 9,416 ticks later, with it the two
  matched to the tick.
- **One path no test tells apart.** A slice renewed when `on_external`
  returns to the interrupted thread survives every test (Granny's
  review: a console test tried did not discriminate); only reading
  `resume` rules it out.
- **Five tests that leaned on the old slice** (Dax's ruling). On one
  hart `test_ping_in_the_shell_says_each_reply` and
  `test_ifconfig_says_and_sets_the_address` lost their first ping: the
  shell's `close_strays` after a spawn was preempted into the exchange,
  which alone takes 76,175 of ping's 100,000 ticks; ping now waits
  1,000,000 ("ping waits a second for each reply", above). On one hart
  `test_httpd_refuses_a_bad_config` found svcd's line inside httpd's,
  since `eprintln!` wrote each piece of its format with a call of its
  own; it now writes a line in one ("eprintln! writes a line in one
  call", above). On three harts `test_threads_on_two_harts_count_primes`
  saw rthreads' two threads use three harts, preempted now and back on
  the third: it asks for 2 to the machine's harts. And
  `test_getc_waits_for_input_and_only_eof_ends_it` counted 5 timer
  interrupts against at most 3 for the whole session, though none came
  while the reader waited (5 alike with waits of 300,000 and 900,000
  steps): it now reads `ticks` in the debugger before and after each
  wait of 200,000 steps and asks for the two to be equal, and fails
  against a program that spins.
- **The benchmark.** On main 895f975 alone `make benchmark` counts
  427,072,660 steps, and with this branch 405,526,706, 5% fewer; but
  that is how tee and fsd now chunk the pipeline's writes (fsd's user
  ticks 109.8M against 96.7M), not a faster kernel. Without tee the two
  are 278,454,396 and 278,588,893 steps: the fix costs 0.05% (Dax's and
  Granny's measurements).

### 2026-12-03 · A descriptor is reserved before the work it names

The signalling audit found `open` with `O_TRUNC` and no free descriptor
emptying the file, committing that, and then answering `E_MFILE`: data
lost behind an error that says nothing happened. The 2026-11-22 edge
(`O_CREAT` makes a file the same way) had the same cause: the server
learns whether the caller has a descriptor only by giving it, after
the work. Eelco approved Dax's design and reversed that edge.

- **Two calls, reserve then fill.** `SYS_RESERVE(pid)` keeps the
  caller's lowest free descriptor for the server holding its call;
  `SYS_FILL(pid, fd, handle)` puts the handle there. A server whose work
  can fail or cannot be undone reserves before the work and fills after
  its commit, last, with nothing that can fail between the fill and the
  reply. `give` is the two at once (`hand` in `desc.rs`, one path), for
  a call with nothing to undo. There is no call to give a reservation
  back: the reply does that.
- **A reservation names nothing.** Its server word stays 0, the test
  every other path makes for an open descriptor, so read, write,
  iocall, close, fdflags, spawn's copy and the server-ending sweep pass
  over it with no change; `give` and `reserve` take only a free one
  (server and handle words 0). `dup2` onto one is `E_BUSY` and changes
  nothing: a new answer for `dup2`, which Eelco approved.
- **It belongs to one held call.** The handle word holds the server
  plus 1 and the flags word the client thread, and `fill` takes only a
  match for both: another thread of the same process calling the same
  server cannot be handed it. Whatever ends the call frees what was not
  filled: the reply (`rk_sys_reply`), the server ending
  (`rk_ipc_ended`), the caller's process ending (`rk_desc_ended`; its
  record is zeroed before reuse in any case). `PCB_RESV` counts a
  thread's reservations so that the reply, on every call, makes one
  small load and walks the table only when it is not 0.
- **Rejected**: give, then take back on failure (a sibling thread can
  `dup2`, spawn or close in the window, and taking back turns another
  call's success false); give first in the server (a later commit
  failure leaves a descriptor nobody was told about); probing the table
  (racy); filling implicitly at the reply.
- **What remains**: a caller whose process ends during the call, after
  the fill or after a commit whose fill then fails `E_NOPROC`, leaves
  the change made with nobody told. Accepted: nobody is left to tell.
  Its twin on the server's side: a file server that ends after its
  commit and before its reply leaves the change on the disk, and the
  caller hears `E_NOPROC` (the kernel fails the calls of a server that
  ends), which cannot tell whether the commit came.
- **Kernel code**: the first version ran the kernel's code into the
  firmware (912 trytes were free). One routine for give, reserve and
  fill, descriptor words compared as small `i32`s and the calls entered
  straight from `CALLS` left 114 trytes free, 102 once rebased on the
  slice fix (above).
- **Cost**: on 895f975, `make benchmark` 427,073,782 steps against
  427,072,660 (+1,122, +0.0003%). On 84df2cd, after the slice fix,
  405,990,010 against 405,526,706 (+0.11%), and without tee (the
  previous entry's measure) 279,111,969 against 278,588,893 (+0.19%).
  Most of that is the pipeline's interleaving, not work: the kernel
  change alone is +0.05% (+0.16% without tee), and taking the reply's
  `PCB_RESV` check out of it saves 0.016% without tee but costs 0.04%
  more with tee.

The pipe server's `PP_PIPE` and the IP server's accept and connect give
the same way and are next, on these calls (batch B of the audit); the
console's `CN_OPEN` has nothing to undo and keeps `give`.

### 2026-12-04 · The kernel's code has six pages

Reserve and fill (above) left 102 trytes of the kernel's three code
pages free: too little for batch D of the audit, or for a pass that
trades size for speed. `NKCODE` goes from 3 to 6 (Eelco's call, from
Dax's ruling over 6, 5 and 4).

- **Layout**: `KOFF` is 23 pages, so the kernel's data is at virtual
  page −22 and its code at −21 to −16, still just below the
  coprocessor's −15. The kernel's leaf table lists the three extra code
  pages word by word (the assembler has no repeat directive), pinned by
  its asserts. Physically the code is pages 2 to 7, the firmware at the
  end of page 7 (`FW_BOOT` 147,381), the boot tables 8 to 10 and the
  images from 11. Disks keep their format; the boot area takes 3 more
  blocks (the smallest build disk went from 139 blocks to 142) and the
  kernel 3 more pages of RAM.
- **Room**: `make kernel` now assembles `demo.s` and prints it
  (`tools/room.py`): 58,703 of 117,854 trytes of code, 59,151 spare;
  data 14,736 spare (one tryte less: the Rust's data is aligned on
  virtual addresses, and `KOFF` moved by an odd number). An overflow
  fails that step with the assert's message, so it is CI's first build
  step that says so. The data's assert moved to the top of the kdata
  section, as the code's did, so a data overflow names its cause rather
  than "assembled twice".
- **Rejected**: a size threshold in a test (the asserts are the limit);
  moving the firmware's boundary (it has 243 trytes, and less costs the
  data's safety); splitting the code (no gain). Another opt-level, by
  Dax's measure of the kernel's code against `"z"`: `"s"` +12%, 2 +36%,
  1 +44%. LTO (fat) was −2.9%, untested at run time, and is shelved.
- **Tests**: two were calibrated in absolute pages of RAM and lost their
  margin to the kernel's 3 pages; they count from `P_PROG0` now
  (httpd's streaming session at `P_PROG0` + 141, where + 140 cannot
  start a program; the block window test at `P_PROG0` + 27 plus the
  table's pages).
- **Cost**: `make benchmark` took 405,720,163 steps against
  405,990,010 (−0.07%), and the shell's scripted run 14,407,107 against
  14,406,528; without svcd, 10,225,842 against 10,224,503 (each on a
  fresh disk). The console output is the same but for the free count.

### 2026-12-04 · Pipes and TCP reserve their descriptors too

Batch B of the signalling audit: the pipe server and the IP server
handed descriptors over with `give` after work that a failed give left
behind, on the reserve and fill calls of "A descriptor is reserved
before the work it names". Eelco approved both, and that connect
reserves when its call arrives.

- **`PP_PIPE`** gave the read end, then failed on the write end with
  `E_MFILE` and "a1 = the read end, to close". With no descriptor free
  a1 was the caller's own w3, 0 from trystd, and trystd's `pipe()`
  closed it: a failed `pipe()` closed standard input. The server now
  reserves both ends, then takes the pipe, then fills both and replies:
  `E_MFILE` gives nothing and takes no pipe. The a1 contract and
  trystd's close-back branch are gone.
- **`IP_ACCEPT`** unqueued the connection, then gave; with no descriptor
  free it reset the connection, so the other end saw a reset nobody
  meant. It reserves first and fills before it unqueues: `E_MFILE`
  leaves the connection queued, unreset, with its data.
- **`IP_CONNECT`** gave after the handshake: with none free the
  connection was made and then reset. It reserves when the call
  arrives, after its argument checks and before the route, the port or
  the SYN, and keeps the descriptor in the connection's record
  (`IT_CFD`) until it is open. Every other end of the call frees it:
  a failed handshake's reply, the IP server ending, the caller's
  process ending. A reservation is the calling thread's, so two
  threads of a process connect at once, each with its own.
- **Rejected**: reserving for connect once it is established, the
  other choice Dax put to Eelco: `E_MFILE` would still come after the
  SYN, and the other end would see a connection open and reset.
- **What remains**: a fill fails only once the caller has been killed
  (its descriptors stay until it is buried). piped then frees the pipe (or marks its write end gone, if the
  read end was filled); ipd leaves an accept's connection queued for its
  `NOTE_ENDED` sweep, and resets a connect's. No test drives these: they
  need a kill between two system calls of one server turn.
- **try_clone**: piped's reservations last one server turn, too short
  to see; a connect to a host that never answers holds one for the
  whole wait, which made trystd's `OwnedFd::try_clone` test
  deterministic (`tests/rcclone.rs`). It knows the reserve is done by
  order, not by probing descriptor 3: the thread is `ST_REPLY` to the IP
  server, and a later call of its own to that server has been answered.
- **Tests** for "takes no pipe": more failed `pipe()` calls than there
  are pipes, with none and with one descriptor free (Granny's review:
  with the pipe taken before the reserves, every other test passed).
- **`consd`'s `CN_OPEN`** has nothing to undo and keeps `give`.
- **Cost**: `make benchmark` 405,996,865 steps against 405,720,163
  (+0.07%). All of it comes with `piped.s` (the old `piped.s` with the
  new ipd gives 405,720,070). Granny measured the direct cost: `pipe()`
  and its two closes went from 10,464 steps to 11,948, +1,484 a pipe,
  about 4,500 for the benchmark's three; reads and writes are as they
  were (8,124 and 12,132 steps a cycle). The rest is the pipeline's
  interleaving, as the previous entry found for the kernel change.

### 2026-12-04 · A failed call leaves what it would have taken

Batch C of the signalling audit, and its item 3: four places that
answered an error, or nothing at all, after they had already consumed
what the call was for. Eelco approved each fix and the two new minimum
sizes. The rule is the one of "Answers that tell the truth": an error
means nothing happened, a success means it did.

- **`CN_WRITE` faulting part way** (consd, item 3) printed its first
  chunks (243 trytes each) and answered `E_FAULT`, so a caller that
  wrote again printed them twice. It now answers the count printed,
  and `E_FAULT` only when nothing was, as a pipe or TCP write does.
- **`NT_RECEIVE`** (netd, item 5) gave window 1 back to the device
  whatever became of the frame: too long for the buffer (`E_NOROOM`),
  a failed copy (`E_FAULT`), or a reader killed before its answer, and
  the frame was gone. A receive below `FRAME_MAX` is now `E_INVAL`
  when it arrives, so no frame is too long; a failed copy or a failed
  reply keeps the frame for the next reader, and the window goes back
  only once the reply returned 0. A kept frame clears `nt_told`, or a
  listener whose receive faulted would never be told of it again.
  Latent: ipd always asks `FRAME_MAX`.
- **`IP_RECEIVE`** (ipd, item 6) answered `E_NOROOM` and dropped a
  datagram too long for the buffer. A receive below `DATAGRAM_MAX` + 6
  (1,478) is now `E_INVAL` and takes nothing. `DATAGRAM_MAX` (1,472) is
  in include/layout.s, pinned by an `.assert` to `FRAME_MAX` less the
  Ethernet, shortest IPv4 and UDP headers; ipd's own `IPD_UMAX` went,
  trystd's `net::DATAGRAM_MAX` reads it, and `tests/dnsd.tc`, which
  asked 600, asks the minimum. `E_NOROOM` is getcwd's alone now, and
  the arms that skipped it in `sbin/dhcp.rs` and trystd's DNS lookup
  are gone. Latent: trystd always asked the full size.
- **fsd's read, lseek and readdir** (item 7) moved the open file before
  the reply: a caller killed between its copy and its answer left the
  position past trytes nobody got, and the descriptor's other holders
  skipped them. They now stage where the file goes in `Server::taken`
  (the listing's key in `Server::listed`), which `serve` applies only
  when the call is Ok and `SYS_REPLY` returned 0. A write keeps
  `Server::moved`, applied after its commit whether or not anyone hears
  the answer: its trytes are on the disk, and the next write must not
  land on them. The two are kept apart on purpose, and a test pins it.
- **Why a minimum size**: keeping a datagram too long for its receive
  would leave it the oldest, and the first for every later receive, for
  ever (the 2026-12-03 reason for dropping it); cutting it short to fit
  delivers less than the call took. Refusing a buffer that cannot hold
  the longest frame or datagram makes the case impossible, and both
  callers that exist already ask that much.
- **Tests, seen red first**: consd's partial write (243 Qs, then −12);
  netd's too-small receive and faulting receive (each `E_NOROOM` or
  `E_FAULT` with the second frame given), the listener told again
  (hung), and `FRAME_MAX` − 1 refused (held); ipd's receive of 7 and of
  `DATAGRAM_MAX` + 5 (`E_NOROOM`, the datagram gone). fsd's read
  (`test_files_unanswered.py`) stops the disk server, so the child's
  read copies out and then blocks in its access-time commit, kills the
  child, and lets the disk go on: the parent read "d" before, "a" now.
  The bet that the commit, not a load before the copy, is where the
  read blocks held, so no throwaway server was needed there. netd's
  failed reply cannot be reached by an ordinary kill, which never lands
  between its copy and reply, so its test
  (`test_a_frame_whose_reader_ends_before_its_answer_stays`, Granny's)
  runs a copy of netd that kills its first reader (`KILL_ANY`, so never
  init) right there: init then gets the first frame, and the second
  with the window given back whatever the reply returned. The same
  check was first made by hand, with main's netd giving the second
  frame too. readdir's test also checks the position a listing leaves
  now, which nothing observed.
- **Measured** (the same way as on 2026-12-02: `stack_depth` over
  `user/fsd-rust.s`, the image as `fs_end - V_USER` in `shell.s`): fsd's
  image 93,873 trytes before, 94,059 after (+186, of 108,256 in its six
  pages); its deepest stack 9,504 of 29,520 both times. `make
  benchmark` took 405,759,446 steps against 405,996,865 (−0.06%).

## Docs and harness fixes from the signalling audit (2026-12-04)

Batch F of the audit: no behaviour of the kernel or the servers changed.

- **Descriptor and handle counts** in `docs/kernel.md` (audit item 16) were
  already corrected by the earlier docs work: they say 0 to 80 and 0 to 242
  (`NDESC` 81, `NHANDLE` 243). The "0 to 8" left are block windows, nine.
- **Job control** said a stopped thread is never cut short with `E_INTR`.
  It is: a caught signal cuts short a stopped process's queued call or wait
  (`signal::interruptible`; `test_a_caught_signal_to_a_stopped_queued_caller_cuts_the_call_short`),
  and a call a server holds is told of it. Only a thread already parked as
  `ST_STOPPED` takes nothing until `SIGCONT`.
- **A TCP read after `FIN` then `RST` gives 0**, not `E_RESET`: `ipd`
  answers the `FIN` before it looks at the reset, and nothing on the read
  side is lost. Documented, not changed.
- **`CALL_`** (`tests/kernel.py`) passed a failed lookup on as a pid. It now
  looks again on `E_INTR` and exits with `LOOKUP_FAILED` (7777) on any
  other negative result. `tests/test_call_macro.py` expands one lookup of
  an empty name and checks that it stops (it fails with the check removed).
- **`E_INTR` is fatal, by design,** in `fsd`'s `disk_call` and in `ipd`'s
  startup: neither catches a signal and `diskd` and `netd` never answer
  `NOTE_INTR`. A comment at each says it must change if that does.

### 2026-12-04 · A signal a busy thread gives up is told then

Batch D of the signalling audit, item 8. `post` leaves a caught signal
to a thread that lets it in and is running or ready, since that thread
takes it on its way back to user mode, and then wakes no sleeper and
tells no server. If that thread blocked the signal first (`sigmask`, or
`sigreturn` putting back a mask) or ended (`thread_exit`), nobody was
ever told: a sibling held in a server kept its call, one in a wait a
signal cuts short kept waiting, and the handler waited for that call to
end by itself, which for a console, pipe, netd or ipd read may be never.
It needs more than one hart: on one, the thread is never in user mode
while another sends.

- **Sherlock's fix: act on it again** (`given_up`). `post`'s body after
  the stop and continue rules is `act_on`, and each of the three routes
  calls `given_up` with the signals it gives up: `sigmask` and
  `sigreturn` the ones blocked now that were not before, `thread_exit`
  every one the thread let in, after blocking all of them in its record
  so that it no longer counts as busy. Each such signal still waiting is
  acted on as `post` would: a sleeper woken with `E_INTR`, or each held
  thread's server told, and nothing if another thread that lets it in is
  running or ready, which will do the same when it gives it up.
- **Once a signal.** A signal the thread lets in and that waits when it
  enters the kernel was sent while it ran in user mode, since it takes
  every such signal each time it goes back there; so every `post` of it
  found the thread busy and told nobody. `given_up` is the first to wake
  or tell for it. Blocking a signal already blocked gives nothing up
  (`new & !old`), so a server that ignored the notice hears no more of it.
- **Stopped processes** go through `act_on` as through `post`: a stop
  marked each held thread already, and a caught signal to a stopped
  process is told of, as before. `NOTE_INTR` stays first among notices;
  nothing in its order changes.
- **The ending test** in `given_up` is `post`'s: once one signal ends the
  process, the rest are not acted on. Reaching it needs a waiting signal
  whose action `sigaction` changed from caught to the default meanwhile;
  no test drives it.

**Tests** (`tests/test_busy_signals.py`, three harts): a client thread
in user mode on another hart blocks the signal by `sigmask`, by
`sigreturn`, or ends, just after the kill, while a sibling is held by
init: init must get `NOTE_INTR` naming the sibling, which then runs the
handler. All three red on the previous kernel (init's alarm, not the
notice). The order rests on the clock, not a message: `post` walks the
table for a process with threads and took about 18,000 ticks there,
more than a time slice, so a message sent after it reaches the thread
only after a timer trap has let it take the signal itself. The thread
spins until 7,000 ticks after it is back in user mode, and init checks,
by reading that moment back through the held sibling, that its kill
began at least 1,000 ticks before (else the run says `LATE`). A fourth
case puts a third thread asleep in `recv`: it is woken with `E_INTR` and
runs the handler, and no server is told (red: it slept on, and the run
ended in a deadlock). A fifth, on one hart and three, pins once a
signal: a thread blocking a signal it already blocks does not tell the
server again after it ignored the notice. Hand mutants killed: no call
in `sigmask`, in `sigreturn` or in `thread_exit`; the ending thread not
blocking its signals; `sigmask` giving up every blocked signal, or old
and new; `given_up` acting on signals not waiting. Surviving: dropping
the ending test (above).

**Cost**: `make benchmark` 405,996,865 steps before, 405,997,052 after.

### 2026-12-04 · An idle receive with a stopped caller skips the lap

Batch D of the signalling audit, item 15. While a stopped or held
caller's call waits (receive takes none, 2026-12-03), `PCB_CALLERS`
counts it, so every `receive` with nothing else to take walked the
calling slots, found nobody to take, and then walked the whole table,
243 slots, before it slept: on every rouse, such as each console
interrupt or each process's end, for as long as the job stayed stopped.

- **Measured first** (`tests/test_ipc.py`, `idle_receive_steps`): one
  hart, init roused by a notification and then receiving with nothing to
  take, (120 rouses less 40) / 80. 4,451 steps a rouse with no caller,
  6,856 with a stopped caller waiting: 2,405 more, 54%, nearly all the
  lap. Now 4,820, and 4,451 with no caller, as before.
- **Counted when needed, not kept.** Dax's option was a count of halted
  callers apart from the others, kept exact at stop, continue, kill,
  spawn held, release, the end of either process and the reuse of a
  slot. A count too high there would put a server to sleep with a call
  to take, a hang, for a speed gain in a rare state. Instead, when the
  walk of the calling slots finds nobody to take, `callers_in` counts the
  callers in those slots: each was passed over, so halted, and when they
  are every caller `PCB_CALLERS` counts, there is nothing to take
  anywhere and `receive` sleeps. Otherwise the lap runs as before. It is
  counted under the kernel lock at that moment. It trusts that
  `PCB_CALLERS` never counts fewer callers than wait, which holds
  because `call` is the only way into `ST_CALL` and every way out goes
  through `receive` or `Proc::ready`. Dax signed this off in review and
  withdrew the counter. The note pre-filter in `first_caller` and its
  invariant are untouched: the count asks nothing of the note.
- **Never inlined.** Inlined into `rk_sys_receive`, the count grew its
  frame and a rouse with no caller at all cost 342 steps more (4,793).
- **Where it degrades**: calling slots kept wide by callers that have
  gone cost a walk of them twice, still far short of the table.

**Tests**: `test_a_stopped_caller_costs_an_idle_receive_no_lap_of_the_table`
holds a rouse with a stopped caller under 5,800 steps (red before:
6,856). `test_receive_laps_for_a_caller_beside_a_stopped_one_its_bounds_leave_out`,
on a kernel whose calling slots are always wrong (`kernel_with_bounds`),
puts a stopped caller and a caller of another process in them and init's
other caller outside: the lap still finds it. A guard; it passes before
too. Hand mutants killed: skipping the lap when any caller is counted,
never lapping, always lapping, `<=` for `<`, counting callers of any
process, counting every record. The existing stopped-caller tests all
pass.

**Cost**: `make benchmark` 405,997,052 steps before and after; nothing
in it is stopped.

### 2026-12-04 · recv gives its word in a1

Batch D of the signalling audit, item 10, Dax's ruling, approved by
Eelco. `recv` returned the value in `a0`, and `E_INTR` in `a0` when a
caught signal cut the wait short, so a sent −28 could not be told from
an interruption: a program that sends any word, as `recv` allows, would
take it for a signal and call again, losing the message.

- **The status in `a0`, the word in `a1`**, as `wait` gives its status
  and an exit code. `send`'s direct delivery to a receiver waiting in
  `recv` and `recv`'s mailbox path set `a0` to 0 and `a1` to the value;
  the `E_INTR` path is unchanged.
- **Callers**: `user/ping.s` takes pong's number from `a1`, and
  `user/pong.s` its digit from `a1`, read before `a1` becomes the
  message's address. trystd has no `recv`. The tests that read the word
  read `a1`; those that only wait are unchanged. The first sweep missed
  `tests/test_kill.py`'s driver test, which then killed process 0, init,
  and was refused `E_PERM` for the wrong reason (Granny's review); a
  mutant checking for a driver only after `child()` fails showed it.
- **The rule's example moves**: AGENTS.md and `include/layout.s` named
  `recv` as a call whose result can be any word and so has no failure;
  it is now, with `wait`, the example of a word given apart from its
  status. `hart` stays the case with no failure at all.

**Tests** (`tests/test_kernel.py`): a sent `E_INTR` arrives as `a0` 0,
`a1` −28, both to a receiver already waiting (send hands it over) and
from the mailbox (the sender has ended before the receiver calls); both
red before (−28 in `a0`). `tests/test_signals.py`'s caught-signal test
still sees `E_INTR` in `a0`.

### 2026-12-04 · SIGTTIN the Unix way

Batch E of the signalling audit, item 9. Dax ruled, Eelco approved.
consd's `cn_ttin` sent a background reader's group `SIGTTIN` and
answered `E_INTR` if `killpg` said `KILL_STOPPED`, else `E_IO`. Both
halves were wrong. `KILL_STOPPED` means any member stopped, or was
stopped already, so a job whose leader was stopped and whose reader
ignored `SIGTTIN` got `E_INTR`, and trystd called again for ever (a
livelock). And a reader that caught `SIGTTIN` got `E_IO`, where Unix
runs its handler and gives `EINTR`, so it may read again. This
supersedes "caught means `E_IO`", which the old code did and the
2026-12-03 entry described as `E_INTR` or `E_IO`.

- **Unix's answer.** A reader whose process ignores `SIGTTIN`, or whose
  reading thread blocks it, gets `E_IO`, and nothing is sent: it would
  stop nothing, or wait pending until unblocked and stop the reader
  then. Otherwise consd sends `killpg(group, KILL_ANY, SIGTTIN)` and
  answers `E_INTR`, whatever `killpg` returned: by default the group
  stops and reads again once it goes on, and a reader that catches it
  reads again after its handler. consd answers `E_INTR` itself rather
  than wait for `NOTE_INTR`, which may never name the reader if another
  thread takes the signal.
- **Decided before sending, by a probe.** `proc` reports three more
  words: `PI_SIGMASK` (21, the slot's own thread mask), `PI_SIGIGN` (24)
  and `PI_SIGCATCH` (27, both its process's), and `PROCINFO` goes from
  21 to 30. The name ends at tryte 19, so the three words are free and
  aligned. consd tests SIGTTIN's bit with `div` and `rem`, as the
  machine has no binary operations. A reader gone before `proc` answers
  has its entry cleared and gets `E_IO`. The probe and the send are not
  atomic: another thread of the reader's process may change the action
  in between, and the read then gets the answer the old action earned.
  That is harmless, Dax ruled: nothing is lost, since a held read has
  had no input, and either answer means call again or give up.
- **Why not split `KILL_CAUGHT`.** A `KILL_IGNORED` result arrives only
  after the signal is sent, too late for a blocked one, which is left
  pending and would stop the reader at its unblock; a group's result
  mixes members and threads (one blocks, another does not); `SIGCONT`
  is a special case of it; and about 60 test asserts would change. If a
  second user wants the split, `KILL_IGNORED` = 4 is free.
- **Gap: orphaned process groups.** Unix answers `EIO` without a signal
  to a background reader whose group is orphaned (no member has a
  parent outside the group in the same session), since nobody would
  set it going. trylobite has no sessions, and consd still sends
  `SIGTTIN` there. Recorded, not fixed. (Fixed 2026-12-13, #180: see
  "Orphaned groups read E_IO".)
- **Every user sizes its buffer by name.** `bin/top.rs` and trystd's
  `os.rs` use `PROCINFO + 4` and the tests `.words PROCINFO / 3`, but
  for one, `tests/test_ipc.py`'s `SERVER_DATA`, which said `.words 7`
  and now names the constant.

**Tests** (each on 1 and 3 harts, seen red first on the old consd):
`tests/test_job_control.py`: a job member ignoring `SIGTTIN`, its
leader stopped, gets `E_IO` and the third member is not stopped (was
`E_INTR`, and the third stopped); a reader blocking it gets `E_IO` and
is not stopped at its unblock (was stopped); a reader catching it gets
`E_INTR` after one handler run, and its next read, in the foreground,
the key (was `E_IO`); a thread blocking it while its first thread does
not gets `E_IO` and nothing is sent (was: the process stopped); the
default stop, as before. `tests/test_sysinfo.py`: proc's three sets for
a process and its thread (all 0 with the names but no kernel fill).
Hand mutants, each failing at least one: in the kernel, IGN and CATCH
swapped, and the process's mask for the slot's; in consd, `killpg`'s
result used again, no ignore check, no mask check, the group leader's
slot probed for the reader's, sending before deciding, `E_IO` for a
caught signal, and skipping `killpg` for one. `killpg`'s result shows
only in the caught test: where consd decides `E_IO` it sends nothing,
so there is no result to misuse.

**Measured**: consd's image 3,961 trytes before, 4,030 after (+69: the
30-tryte buffer and the probe), of the 9,842 its assert allows. The
kernel's code 59,057 trytes on main before, 59,207 after (+150, 58,647
spare). `make benchmark` took 405,759,633 steps on both, measured on
the same machine: consd is not on its path. (The figure differs from
the 405,997,052 recorded above on another run; the +187 since batch C
matches.)

### 2026-12-04 · Times are two words

detrytus#94: `time` was one word, and every compare value a word too,
so once the clock passed +H27 (3,812,798,742,493 ticks, some 44 days of
idle time at a microsecond a tick) the timer stayed pending for good:
each return to user mode trapped again, a sleep set across +H27 ended
at once, and an alarm set past it read as `NO_ALARM`. detrytus#95
(spec 0.13, pinned at 4e7f28a) made `time` a 54-trit count read as two
words, `timeh` × 3^27 + `time`, with a two-word compare (`stimecmph`)
and a two-word `wrs` deadline, low-word software behaving as before at
every tick. Eelco decided that times are two words through the system
call ABI as well, not a wrap-aware one-word time with a 44-day horizon
of its own (Dax designed the change list).

- **What is a pair.** Every deadline: each slice's end (`PCB_SLICE`,
  `PCB_SLICEH`), the earliest sleeper's time (`next_wake`,
  `next_wakeh`), when the next load sample is due (`next_load`,
  `next_loadh`, which Dax's list missed: past +H27 its one word could
  not hold the next sample's time, and every pick caught up the load
  again), an alarm (`PCB_ALARM`, `PCB_ALARMH`) and a sleeper's time
  (its saved a1 and a2). The Rust compares them as `word::Time`, whose
  derived order is the high words' and then the low; the assembly in
  `resume` compares the high words first. `slice_end` (kernel/sched.s)
  makes now + `QUANTUM` with the carry, for `pick`, `on_timer` and
  `timer_on`. The kernel writes `stimecmp` and `stimecmph` only with
  interrupts off, so the two plain writes go in either order (isa.md
  8.4), never the three-write sequence.
- **What stays a word.** Lengths: the ticks a process ran (`PCB_RAN`
  to `PCB_CPU`), a hart's stretches in user mode and idle, which the
  assembly takes with `sub`, exact across the wrap. The accumulators
  (`PCB_CPU`, `hart_user`, `hart_idle`) outgrow a word only after 44
  days of one process's or hart's time: a sibling, not a hang, left.
- **The ABI.** `sleep(low, high)` and `alarm(low, high, how)`: the
  time's two words in `a1` and `a2`, both calls alike, and alarm's kind
  moves from `a2` to `a3`. The rejected order, `alarm(low, how, high)`,
  kept `how` where it was but would have split the time across `a1` and
  `a3`; no caller outside the repository exists, and every caller
  changes anyway. trystd's API was already `i64`; `lib/rust/start.s`
  makes the words (`rt$wide`: the high half times 2^32 with `mul` and
  `mulh`, then the low half with the carry; `rt$later`: now plus n) and
  `ticks` gives both back, which `sys::ticks` joins. An `i64` holds
  every time the emulator counts (it stops at 3^39 - 1); a machine
  counting all 54 trits would outgrow it after some 290,000 years at a
  microsecond a tick.
- **No alarm.** The record's "0 means none" needed both words: an
  alarm at exactly 3^27 has a low word of 0. `Proc::alarm` and
  `set_alarm` are the one place that decides: both words 0 is none, an
  alarm for time 0 is kept as 1 (both long past), and a time below 0
  cancels, `NO_ALARM` with a high word of 0 among them.
- **The load averages' catch-up.** Crossing +H27 in a test means
  sleeping some 3.8 x 10^12 ticks, and the first pick after it caught
  up every `LOAD_PERIOD` one at a time, some 1,400 steps each: about a
  billion steps, a real cost for a machine idle that long too. Once the
  three averages are 0, the periods before the last cannot change them,
  so `sample_load` passes those in strides of 3^12, 3^9, 3^6 and 3^3
  periods; the averages come out the same.
- **A `Time` stays in registers.** riscv32 returns a value over 8 bytes
  through memory, and the translation reaches memory a byte at a time,
  so a `Time` (16 bytes) or an `Option<Time>` (24) handed back from a
  function is costly: `alarm` took 1,229 ticks against `getpid`'s 359,
  long enough that the 1,000 ticks between an alarm and the alarm that
  replaces it in `tests/test_ipc.py` ran out and the first rang. Every
  small helper that makes or takes one is `#[inline(always)]`
  (`Time::now`, `plus`, `Proc::time`, `alarm`, `set_alarm`, sched.rs's
  `next_wake`, `next_load`): `alarm` takes 530 ticks, and the kernel's
  code is 1,044 trytes smaller.
- **A negative low word splits differently.** Before 0.13 the low word
  was never negative; past +H27 it starts at -H27. `ticks` split it as
  `word_split` did, the word less its low 32 bits, divided by 2^32,
  and near -H27 that difference is below the smallest word and wraps
  (-888 x 2^32 came back as 887). It takes the quotient and remainder
  of the word itself now, floored (`rt$split`, which `word_split` shares
  since the reporting change, below). `clock` still splits its own way,
  for Unix seconds are not that negative, but it leaves its results in
  the calling thread's words at `tp`, as `sys` does (#186).
  Found by `tests/rtime.rs`, whose sleep across +H27 seemed to last 44
  days.
- **The IP server's deadlines.** `user/ipd.s` keeps four: the ping's
  (`ip_pdead`), a send's ARP wait (`ip_sdead`), each receive's time
  limit (the `ip_udead` table) and each connection's time to send again
  (`IT_DEAD`), each with a high word now (`ip_pdeadh`, `ip_sdeadh`,
  `ip_udeadh`, `IT_DEADH`, which makes a connection record 102 trytes).
  "None" stays both words 0, so every clear of `IT_DEAD` clears both.
  `ip_later` makes now plus n, `ip_min` keeps the earliest pair for
  `ip_rearm`, which starts from a high word no deadline has
  (`IPD_NEVER`) and cancels the alarm if that is what is left. Its
  lengths stay low words: a ping's round trip (`ip_start`), a segment's
  (`IT_RTSENT`, whose 0 for "none" a time whose low word is 0 meets once
  every 3^27 ticks, losing one sample), and the clock that seeds a
  connection's first sequence number.
- **What the kernel reports.** `info` gives `SI_TIMEH` (42, `SYSINFO`
  45) and `hartinfo` `HI_TIMEH` and `HI_STARTEDH` (12 and 15,
  `HARTINFO` 18), which trystd's `Words::time_i64` joins for
  `os::info().time()`, `os::hart` and bin/top. A hart's stretch under
  way is a length from a low word, taken with `word::elapsed`, which
  wraps as `sub` does. trystd's `word_split` splits a negative low word
  near -H27 too now, so it shares `ticks`'s split (`rt$split`), which
  also leaves the rest in the calling thread's words, where `sys_more`
  reads it, rather than the first thread's (`clock` did write the
  first thread's until #186, which `tests/rclock.rs` pins).
  Not done: the accumulators (`PCB_CPU`, `hart_user`, `hart_idle`). A
  hart idle nearly all the time adds about as many ticks to `hart_idle`
  as the clock counts, so it should pass the largest word about when an
  idle machine passes +H27 (reasoned, not measured), and top's idle
  share would be wrong after that. A sibling, not a hang.

**Tests** (`tests/test_wide_time.py`, each on 1 and 3 harts, each seen
red first): the timer keeps its slices past +H27; a sleep across +H27
and one past it wake on time; an alarm set past +H27 rings as late as
one at boot; trystd (`tests/rtime.rs`) keeps ticks, sleep_until,
sleep_ticks, alarm, cancel_alarm and what info and hartinfo report;
and the IP server's receive and ping time limits end on time past
+H27. `tests/test_sysinfo.py`: a long idle costs the load averages few
steps. Every assembly caller of sleep and alarm in the tests sets the
new words.

After Granny's review, mutants guide the tests where a carry or a
compare across +H27 could be lost: the timer test spins from three
slices short to three past and allows 9 interrupts (5 counted; 16 with
`slice_end`'s carry taken out); a sleeper beside a spinner whose slice
ends past +H27 wakes first (`resume` keeping the slice when its high
word is the greater wakes it late); an alarm set short of +H27 to ring
past it rings then, not before (`rt$later`); and an IP receive set short
of +H27 lasts its limit (`ip_later`). Each mutant fails its test, on 1
and 3 harts. `ip_ttime`'s carry (a TCP resend time across +H27) is the
one no test crosses. `test_sleep_waits_for_the_clock_and_is_not_a_deadlock`
lost its early-wake flag to the second sleep's argument; it keeps it in
`s2` now, and fails when every sleep returns at once.

### 2026-12-05 · ipd copies four octets at a time, its frames start words (#189)

A profile of httpd serving a file to the host (detrytus 3db93aa,
#189) put 61 guest steps on each byte, and two copies, both a tryte at
a time, at about a third of them. Eelco: looping over every byte is
the naive way; the buffers should be aligned.

- **`ip_tcopy` moves four octets with `bld` and `bst`** (detrytus ISA
  0.14), sixteen to a lap, then four, then one. Both work at any
  address, so no alignment of the TCP buffers is needed, but only on
  octets: `bst` keeps a value mod 2^32, so a code point would not
  survive. Everything `ip_tcopy` moves is octets (the send and receive
  buffers and frames). Each pair of loads comes before its stores, so
  `ip_tshift` still moves a buffer down over itself. The kernel's
  `memcpy` stays a tryte at a time off words: it copies anything.
- **Window 0 starts with the frames.** The kernel's `memcpy` takes 27
  words a lap only when both ends start a word. netd's buffers start
  their windows; ipd's frame being sent sat after the ten UDP slots of
  1,600 trytes, a tryte off a word, so every frame between them went a
  tryte at a time. The two frames are now first in window 0, each
  rounded up to a word, and a UDP slot is 1,602 trytes; asserts keep
  all of them on words.

Measured with the host's curl fetching 1,476,822 bytes over
`--net user --forward --live` (matched builds, fifth download):
1,829 to 2,011 KB/s before, 2,263 to 2,291 KB/s after. Steps a byte
served fell from 60.7 to 44.1: `ip_tcopy` from 10.1 to 1.2, the
kernel's `memcpy` from 9.3 to 3.2. The time fell less than the steps,
as the JIT does not run every instruction at the same cost. What is
left at the top: `ip_sum` (6.6 a byte), netd's `nt_find` (5.0) and
the kernel's receive scans (about 3.2), the next two the next change.

**Tests** (`tests/test_ipd_copy.py`): `ip_tcopy` and `ip_tshift`, taken
from `user/ipd.s` and run on their own, at lengths 0 to 20 and some
longer, every residue mod 3 of source and destination, and shifts down
by 1 to 5, against a copy a tryte at a time, with guards around each.
It failed with a store at the wrong offset in the lap, a tail one short,
and a load from the wrong offset. The network, TCP and httpd suites
pass as they were.

### 2026-12-05 · Counted notice flags, and netd looks only where calls are held (#189)

The profile of httpd serving a file to the host (#189) found two walks
that cost every frame: about 8 of the 61 steps a byte served.

- **receive walked every notice flag to find none left.** `PCB_PENDING`
  is one flag for all notices, so the receive after a process's last
  notice walked `PCB_CLOSED`, `PCB_SIGNALS` and `PCB_NOTES` (81 words
  each of the last two) to learn that nothing waited. netd has a notice
  for each interrupt and ipd one for each notify. `PCB_NFLAGS` (the free
  word at 186) now counts the flags set in those three: every write goes
  through `Proc::flag_on` and `flag_off`, which count only a change, and
  receive counts off the one it takes. At 0 it walks none. A count above
  0 with none set mends itself to 0, so a mistake costs walks, never a
  notice. One count rather than three, as only one word was free, and
  what costs is the walk that finds nothing.
- **netd's `nt_find` walked all 243 slots** of its send or receive table,
  ten steps a slot, from the last one served round to the one call held
  (ipd's), for every frame. Each table now has the lowest and highest
  slot a held call may be in, before its count, set by the first call
  held and widened by each one after, never narrowed while any is held
  (as the kernel keeps `PCB_CALL_LO` and `PCB_CALL_HI`), and `nt_find`
  walks only those, in the order a lap of the whole table would, so it
  finds what the lap would.

Measured on main's base (detrytus 3db93aa, matched builds, the host's
curl fetching 1,476,822 bytes over `--net user --forward --live`): steps
a byte served 60.7 to 52.4; 2,099 to 2,198 KB/s before, 2,287 to 2,307
after (run to run, main alone has measured 1,829 to 2,198).

**Tests:** `tests/test_ipc.py`: a notify then a call, 40 rounds, costs
fewer than 5,050 steps a round (5,879 walking the flags, 4,250 with the
count); a mutant that never counts loses notices and fails 11 tests of
`test_ipc.py` and `test_net.py`. `tests/test_net.py`: three readers
waiting at once take three frames in turn, each its own, which fails
when a later call does not widen the slots.

### 2026-12-05 · ipd sums four octets at a time (#189)

After #191 and #192 a byte served cost 34.1 steps, and `ip_sum` was the
largest share at 6.0: two octets a lap, a multiply each. Eelco chose a
wider sum over checksum offload in the NIC, which would change the
platform for what is now about a step a byte.

- **`ip_sum` adds `bld`'s 32-bit words,** four to a lap, then one at a
  time. Their ones'-complement sum folded to 16 bits is the sum of the
  octets as little-endian 16-bit words, as 2^16 is 1 in it; times 256
  and folded it is the big-endian one, so the byte swap costs one
  multiply a call. The 0 to 3 octets left start at an even offset and
  are added a pair at a time, as before, and so is the starting sum.
- **Folded at 2^40.** Frames are to grow to a page (19,683 octets), and
  that many 32-bit words overflow a word as a plain sum, so a lap that
  takes the sum past 2^40 folds it at 2^32 (also 1).

Measured as for #191 (detrytus 3db93aa, matched builds, 1,476,822
bytes over `--net user --forward --live`): steps a byte served 34.1 to
28.7, `ip_sum` 5.97 to 1.14; fourth and fifth downloads 2,594 and
2,687 KB/s before, 2,358 and 2,977 after (run to run, the time is
noisy at this size).

**Tests** (`tests/test_ipd_sum.py`): `ip_sum`, taken from `user/ipd.s`,
at lengths 0 to 40, some longer and a page, each at three alignments and
four starting sums, against RFC 1071 a pair at a time; and all-ones and
all-zero octets, where a fold must keep 0xffff apart from 0. It failed
with no byte swap, a wrong fold constant, a word read twice, and no fold
at 2^40.

### 2026-12-05 · ipd is Rust, with page-sized frames and window scaling (#189)

httpd served at 28.7 guest steps a byte, and most of what was left is
paid once a frame: system calls, scheduling, a segment's TCP work.
detrytus now carries frames of up to a page and its `--net user` scales
TCP windows, but using them needed TCP buffers bigger than ipd's block
windows held, window scaling and a new frame layout, in 3,235 lines of
assembly. Eelco chose to port ipd to Rust with those features
(docs/superpowers/specs/2026-12-05-ipd-rust-design.md).

- **Rust for the protocol, assembly for the per-octet loops.** fsd's
  port was several times slower at first, most of it in per-byte work,
  so `ip_sum` and `ip_tcopy` stay hand-written leaves (`user/ip_sum.s`,
  `user/ip_copy.s`) that the crate calls as fsd calls `fs_sum`.
  `user/ipd.s` is now the wrapper, as `user/fsd.s` is: the entry, the
  system call stubs, word-aligned buffers and those leaves. Everything
  else is `user/rust/ipd`, ported behaviour for behaviour, and the IP_
  interface is unchanged. `ip_tshift` went with the assembly server, its
  only caller.
- **Frames up to a page.** `FRAME_MAX` is 19,683 and the MSS 19,629, ours
  and the most we take from theirs (536 if they say nothing).
  `DATAGRAM_MAX` stays 1,472, so UDP's interface and the clients'
  buffers did not change; a longer datagram that arrives is dropped.
- **Window scaling (RFC 7323), ours 2.** Only when both SYNs carry the
  option, and never on a SYN's own window. `Tcb::head` is the one place
  a window field is made and `Tcb::peer_window` the one place one is
  read. A scaled window rounds the room down, so it may offer up to 3
  octets less than the room and its right edge may move back as much
  (RFC 7323 2.4 allows it).
- **Rings of four pages on the heap.** Each way a connection holds
  `TBUF`, 78,732 octets, four full segments. Linear buffers made the
  port slower than the assembly (nc reads 1,460 at a time and each read
  shifted what was left): rings remove every shift (the largest httpd
  download in the tests fell from 114.25 to 97.89 million steps). An
  entry's pair is taken the first time it is used and kept, and entries
  are taken lowest first, so the heap stops at the most connections
  open at once and the free entries are the free list. When the heap
  cannot grow, connect is `E_NOSPC` and a listener's SYN is dropped.
- **RAM.** The server holds 19 pages once serving (the assembly one 11)
  and 8 more for each connection open at once past the first. `run()`
  gives a build with the IP server room for all eight connections
  (`ipd_pages`), and the tight httpd test now starts from 158 pages past
  `P_PROG0` (141 with the assembly server, plus 17).

Measured as for #191 with a profiling detrytus of the page-frame
branch (1,476,822 bytes to the host's curl over `--net user --forward
--live`): steps a byte served 28.7 to 21.3. The assembly server under
the same detrytus still costs 28.7, so the gain is the port's page-sized
segments and scaled windows, not the frames alone. ipd's own code fell
from 6.8 to 4.7 a byte (`ip_sum` 1.05, `ip_tcopy` 0.83, `Frame::put_n`
0.69), and the kernel's work for netd from 7.6 to 4.3, as fewer frames
pass. What is left at the top: the kernel's `memcpy` (3.0 a byte),
`fs_sum` (1.7) and the kernel's `resume` (1.3). httpd writes 2,187
octets at a time (`CHUNK`), which keeps segments far below a page:
with 19,629 a write, an experiment not in this change, a byte cost
11.2. Fourth and fifth downloads 2,630 and 2,001 KB/s, and 1,533 and
1,661 on a second boot, on a busy host. `IP_PAGES` is 2, the deepest
call chain 1,842 of the 29,523 trytes of stack it maps at boot.

**Tests.** The existing IP, httpd, ssh, telnet, dhcp, net and wide-time
suites are the contract and pass as they were, but for `TBUF` and two
TCP tests, which now write from a heap's end (two rings do not fit a
one-page image) and allow a scaled window's 3 octets. New:
page-sized segments with a scaled window, a peer without scaling and
one with a 1,460 MSS (through `tests/tcp_peer.py`, a Python TCP peer
over `--net udp`), a shift above 14 clamped, a zero window probed and
reopened, buffers reused across twenty connections, a datagram past
`DATAGRAM_MAX` dropped, a page-sized frame through netd, 100,000
octets through the echo service, and a transfer of a whole ring that
crosses the end of a send ring and a receive ring, checked octet for
octet. That last one failed with a ring that never wraps (the octets
ran on over the ones waiting in the next ring) and with a second piece
three octets off its start; the echo test alone passed with the first.

### 2026-12-05 · httpd logs in the Combined Log Format

Eelco asked for more complete logs: when a request came, what it
referred from and who sent it. The Combined Log Format, so that the
tools that already parse it (goaccess, awstats, a `grep` that knows the
fields) can read httpd's standard error with a small adapter, not a
parser of our own. The line was `httpd: FROM HOST "REQUEST LINE" STATUS
BYTES`; it is now

    httpd: FROM - - [TIME] "REQUEST LINE" STATUS BYTES "REFERER" "USER-AGENT" host=HOST

for example `httpd: 10.0.0.2:49152 - - [15/Jan/2027:08:00:00 +0000] "GET
/ HTTP/1.0" 200 31 "-" "curl/8.7.1" host=example.org`.

- **`host=HOST` is last, outside the format.** CLF has no field for the
  vhost, and httpd's vhosts are the reason the old line had one. Last,
  as a `key=value` after the fields CLF defines, a CLF parser that stops
  at the user agent still gets everything it knows.
- **FROM keeps `address:port`,** not a bare address, as before. The two
  `-` after it are CLF's identd and user fields, which httpd never has.
- **TIME is taken when `serve` starts,** when the connection is accepted,
  before the head is read and not after the reply, so a slow client or
  file does not move it. UTC, `+0000`,
  from `tryhttp::clf_date` (the same `civil_from_days` as `http_date`).
  A clock earlier than `CLOCK_SET` gives a bare `-`, no brackets: the
  rule `write_head` uses to send no `Date`, and no wrong year in a log.
  (Batch 2, 2026-12-05: taken when the request's head has arrived, per
  request, `arrived` in `serve`; a kept connection's later requests each
  have their own.)
- **BYTES is `-` for 0,** CLF's `%b`: a HEAD, a 304 or an empty body.
- **Every free-text field goes through `escape`,** the request line as
  before and now the referer, user agent and host: printable ASCII as
  itself, `"`, `\` and anything else as `\xHH`, so a client cannot end a
  quote or start a line of its own. A field absent, or empty, is `-`,
  the request line too (a client that sent nothing logs `"-"`). A
  request that did not parse (a 400 for its request line, a 431) has no
  referer, user agent or host, so `-`; a 400 for a path that climbs out
  of the root did parse, and logs its real ones.
- **`host=` has its spaces escaped as `\x20`,** the one field outside
  quotes, so that `host=(\S+)` reads it whole.
- **`Request` reads `Referer` and `User-Agent`,** as it does
  `If-Modified-Since`: first occurrence, any case, value trimmed. The
  misspelt `Referrer` is not read.
- The connection errors and path errors on standard error keep their
  lines.

**Tests.** `tests/test_httpd.py`, every expected line changed, and new:
a request with a `"` and a `\` in its referer and a UTF-8 character in
its user agent (escaped), first header wins, empty and absent headers,
400 and 431 lines, a HEAD with `-` bytes, an empty request line (`-`),
spaces in a host, the real headers on a refused path; and the time, with the clock
fixed at 2027-01-15 08:00:00 UTC (the second is the run's, about five
in, so the test fixes the rest) and unset (`-`). tryhttp's unit tests
cover both headers and `clf_date` (the epoch, a second before it, 2000
and 2024 leap days, 2100 which has none, the end of a year).

### 2026-12-05 · trylobite uses ISA 0.15 (#189)

detrytus #108 carries out ISA 0.15: block operations that move, fill or
checksum a whole buffer in one instruction (`tmove`, `tfill`, `bsum`,
`wsum`, a page of trytes a step, stopping and starting again between
units), loads and stores in network order (`bldn`, `bldnh`, `bstn`,
`bstnh`) and `lwm`/`swm` for runs of registers. The pin moved to
e94591b and trylobite now uses all of them where a loop did the work.

- **Copies and fills are `tmove` and `tfill`.** The kernel's memcpy,
  memmove and memset, the Rust programs' (`lib/rust/start.s`), the file
  and IP servers', ipd's `ip_tcopy` and the pipe server's `pp_put`. Each
  keeps its contract: memcpy returns dst, so it moves a copy (a block
  operation moves its own registers), and memmove is the same three
  instructions, as `tmove` copies as through a temporary whatever the
  overlap. Alignment no longer matters to a copy; the layouts that put
  buffers on words for the old memcpy stayed.
- **The checksums are `bsum` and `wsum`, bit for bit.** `ip_sum` is
  `bsum`, then the fold it still needs when there are no octets (a
  starting sum past 16 bits comes back as it went), then 65,535 less.
  `fs_sum` is `wsum` over the words before `skip`, one doubling for it
  and `wsum` over the rest, so no sum on disk changes.
- **TCP data must be octets, and now fails whole when it is not.** A
  client's write goes into the send ring and on into frames as it is.
  Before, `ip_tcopy`'s `bld`/`bst` turned most trytes that are not
  octets into wrong octets and the segment went; now `tmove` carries
  them whole, the network device refuses a frame holding one (detrytus
  platform.md), and every segment carrying it is sent again until the
  writer gets `E_TIMEDOUT`. Neither was a contract; Eelco ruled to
  document it rather than add an error (include/layout.s, docs/kernel.md:
  a connection carries octets). UDP already sent a client's trytes as
  they are, so a datagram holding one is `E_IO`, as it was. `ip_sum`
  counting such a tryte mod 256 shows nowhere: a frame holding one never
  leaves, and received frames are octets.
- **A trap saves and restores with `swm` and `lwm`.** The record already
  kept register r at 3 * (r + 13), so ktrap stores `sp` to `t6` in one
  (sp's slot holds the record's address until the user's sp replaces
  it, as before) and resume loads them in one.
- **Header fields are `bldn` and `bstn`.** Rust cannot emit them, so
  `Frame::get_n` and `put_n` call two leaves (`user/ip_order.s`). It
  was worth the call: ipd's own steps fell by a third.

Measured as for #191 (the host's curl fetching 1,476,822 bytes over
`--net user --forward --live`, a profiling detrytus e94591b without the
JIT, matched builds): steps a byte served, with httpd's CHUNK at 19,629
(#195, main 0834730), 11.2 on main, then 7.1 with the copies (the
kernel's memcpy 2.92 and `ip_tcopy` 0.82 to under 0.01), 4.3 with the
checksums (`fs_sum` 1.69 and `ip_sum` 0.96 to under 0.01), 4.1 with the
trap (ktrap and resume 0.55 to 0.40) and 3.9 with the header fields
(ipd 0.63 to 0.42). With CHUNK 2,187 (main 59a7e71) the same changes
take 21.5 to 12.2, where the cost a write left is the kernel's. What is
left at the top: the disk server's `dk_next` (0.28), fsd's `fs_find`
(0.27), the kernel's `Proc::of` (0.24), resume (0.23) and ktrap (0.17).

**Tests.** The copy, sum and drift tests pass as they were. New:
`ip_tcopy` up over itself (the old one got 3,264 trytes wrong there),
`fs_sum` over 7,000 words and `ip_sum` over two pages and an octet,
where the block operations stop and start again inside the buffer,
every register through a system call and a preemption (it fails with
t6 left out of the save or the restore), and the header leaves at every
residue mod 3. Two tests were tuned to what things cost: a command
costs 650,000 to 800,000 ticks now, not 1,300,000, so `test_svctl`'s two
stops sleep 1,300,000, which holds for any cost from about 250,000 to
1,600,000 and checks what it did; and top's first screen may come
before the shell waits for it, so that screen's task line now also
takes the shell ready, or running on another hart (the second screen
is checked as before).

### 2026-12-05 · Process numbers in one multiply, and diskd counts its waiting calls (#189)

After ISA 0.15 the top of the httpd profile was the disk server's
`dk_next` (0.28 steps a byte) and the kernel's process-record arithmetic:
`Proc::of` 0.24, `kdata::procs_base` 0.12 and `Proc::pid` about 0.14.

- **`Proc::of` is one `mul`.** detrytus' translator emits a single
  `mul` for a product only when LLVM marks it `nuw`, the type has 20 bits
  or fewer, or a constant below 2^(41 - bits) (512 for an i32); any other
  32-bit product is split into 16-bit halves, about 25 instructions with
  the wrap. `pid as i32 * PCB_SIZE` (2541) was such a product. It is now
  `(pid as u32).unchecked_mul(PCB_SIZE)` added with `ptr::add`, so `mul
  nuw` and `getelementptr inbounds nuw` (whose offset the translator adds as it
  is, with no sign fix): 11 instructions, from about 38 with the call to
  `procs_base`. Sound because a pid is in 0..NPROC, so the product is
  below 2^20 and the record is in the table. `procs_base` and `of` are
  `#[inline(always)]`, which also lets LLVM drop the sign-extend and
  truncate between `space()`'s 32-bit load and `of`.
- **`Proc::pid` is one `div`.** `byte_offset_from_unsigned` and a
  `usize` division: LLVM's `udiv` is the translator's bare `div`, where
  `sdiv` wraps and sign-extends on both sides and the i64 result needed
  its high limb made. 12 instructions, from about 44.
- **`user_at` takes its page and offset with a `div` and a `rem`.**
  Unsigned, as above. The remainder is of `from + PAGE` rather than of
  `from`: LLVM pairs a `urem` with the `udiv` of the same operands and
  rewrites it as `from - k * PAGE`, a product without `nuw`, so split
  again (16 instructions; the old `from - pages(k)` met the same fate,
  InstCombine turning it into `k * -PAGE + from`). The add is one.
  This leans on what LLVM does, not on a contract; should it learn to
  see through the add, the cost comes back, not a wrong answer.
- **diskd counts the calls waiting in `dk_ops` (`dk_queued`)** and
  goes straight back to receive when none waits, rather than look
  through all NPROC entries after every operation. A call that finds the
  disk idle with no other waiting starts at once: fsd, the usual client,
  calls one block at a time, and the look from `dk_last`, its own slot,
  went all the way round to find it. With several waiting the round
  robin from `dk_last` is as it was. The count moves only with an
  entry: up where a call is put in an empty one, down in `dk_start` and
  for NOTE_ENDED only when the entry held a call (the command in flight
  is not in `dk_ops`). A count too high costs a look; one too low would
  strand a call, which the tests catch.

Other `as i32 * CONST` products in the kernel (`Desc::of` by 9, `words`
by 3, `names` by 15) are below 512 and already one `mul`; those still
split (spawn, `sample_load`, `sigreturn`, `set_ids`) are not on a
message's path.

Measured as for ISA 0.15 (one download of 1,476,822 bytes over `--net
user --forward --live`, the profiling detrytus e94591b without the JIT,
matched builds): 5,800,206 steps, 3.9 a byte, on main 6d1c5f0; 4,858,931
(3.3) with the kernel's arithmetic and the count; 4,654,276 (3.2) with
a lone call started at once. The kernel's share fell by about 739,000
(0.50 a byte) and diskd's from 413,668 steps to 8,360. What is left at
the top: fsd's `fs_find` (0.27), resume (0.23), ktrap (0.17) and
`user_at` (0.18 over its blocks).

**Tests.** The suite passes as it was, but for
`test_an_event_wakes_hart_0_when_it_has_nothing_to_do`, whose plug at
400,000 had a window from about 60,000 to 400,000 at main and to 385,000
with the faster kernel: it plugs at 200,000 now. New in
`tests/test_disk.py`: four processes writing at once are all served (it
fails if two calls never wait together, checked by making diskd quit at
a count of 2), and a lone client's call costs under 6,300 steps
(measured 10,313 at main, 7,648 with the count alone, 4,980 now). A
NOTE_ENDED that counts down without checking its entry fails both the
new test and the killed-in-flight one. `Proc::of` and `Proc::pid`
agreeing over the whole table is what
`test_a_reused_slot_does_not_see_its_old_tenants_translations` walks
(slots 2 to NPROC - 1); a wrong divisor in `pid` fails it.

### 2026-12-05 · The extent cache keeps the sums, and a leaf search starts where the last ended (#189)

After diskd's count, the top of the httpd profile was the file server's
`fs_find` (0.27 steps a byte): one download made 93 seeks, 76 of them
for data blocks, each a walk of the leaf from its first item, about 4,200
steps. `read_block` skipped the tree only for a block already in a window
and checked; one loaded for the first time took a seek for the sum its
extent records, since the extent cache kept where an extent was but not
its sums. The leaf walk passed, a word an item, every item before the
key: in a leaf of a few hundred, every earlier inode's.

- **The extent cache keeps each extent whole.** An entry is the inode,
  the first file block and the `Extent`, sums and all (4 entries of 17
  words, where they were 4). `bmap_sum`, and through it `read_block`
  and `bmap`, answer from it before any lookup, and `bmap_sums` (a
  program load) takes a cached extent per run. Its invalidation is the
  one it had: every change to an extent item is a `put` or a `delete`,
  whose `forget_for` drops the inode's entries, and an abort, a mount or
  a reset forgets all. A block found through the cache is checked
  against the cached sum, the extent's own as the leaf held it, so
  nothing the lookup checked is lost: the lookup's walk checks nodes,
  not the data block.
- **A leaf search starts where the last one in that leaf ended.**
  `Fs::find_in`, used by `seek` and `find_value`, remembers the leaf's
  block, the position found and the generation, and starts the next
  search of that leaf, at that generation, there. Items are in key
  order, so those before the position are less than the item at it:
  when that item is no more than the key, they are less than the key
  and skipped. When it is more, the walk starts again from the first
  item. The check costs nothing extra, being the first comparison the
  walk makes anyway (`node::find_from`, and `fs_find`, which takes the
  start in `fs_found`'s first word and goes back to `N_ITEMS` on a
  "more" at it). Rejected: keeping the key sought and comparing it
  first, a copy and a comparison more every search. The generation is
  what makes a reused block safe: a committed leaf that changes is
  copied and its block freed, and two commits on the block may hold
  another leaf, its items elsewhere, while the cursor still names it,
  since only a search of a committed leaf replaces the cursor (a put or
  a search of a fresh leaf leaves it). Only a leaf checked against its
  parent's sum is remembered, so that one read again from the disk
  within that generation is the same node with its items where they
  were: not a fresh one, which may be written early and read back
  checked by its own sum alone, nor the root a delete gave way to,
  checked the same way until the commit (`Fs::child`). A start at or
  past a leaf's end is taken as the first item, by `find_from` and
  `fs_find` alike (unreachable from `find_in`, which keeps only a
  position before the end of a leaf that cannot change at its
  generation). `fs_find` moved to `user/fs_find.s` for a test of its own
  on the bare machine (`tests/test_fs_find.py`).

Measured as for diskd's count (one download of 1,476,822 bytes over
`--net user --forward --live`, the profiling detrytus e94591b without
the JIT, matched builds): 4,653,764 steps, 3.15 a byte, on main 02dce20;
4,312,233 (2.92) with the sums cached; 4,233,015 (2.87) with the cursor
as well. Seeks went from 93 to 24 (`bmap_sums` from 76 to 7, an extent
of 12 blocks a seek), counted as the entries of `seek` in the profile.
`fs_find` went from 393,652 steps to 91,651, then 10,410; the file
server's share from 860,036 to 434,092. Its stack is unchanged (9,498 of
29,520) and its image grew from 70,491 trytes to 71,163, within its five
pages (`FS_PAGES`, 88,573 trytes).

**Tests.** In tryfs: a block of a cached extent read for the first time
costs one load and no node; such a block is still checked against its
sum; the cache is forgotten on a rewrite in place (same block, a new
sum), an overwrite's split, a partial write, an abort and a truncation;
`bmap_sums` answers the same cold and warm. The model test's random read
unchecks the file's blocks first, so a stale sum fails it: dropping the
extent forget from `forget_for` fails the forget test and the model test.
For the cursor, `node::find_from` from every item of a leaf agrees with
`find` for keys around each; seeks in rising, falling, back-and-forth
and shuffled orders agree with every key the checker walks, on a tree of
several leaves, after a change, after its commit and after an abort; and
a seek after one in the same leaf reads under a quarter of the words;
a cursor whose block now holds another leaf, after rounds of puts and
commits with no search between, is not used (the review's test: without
the generation check it is the one that fails); the root a delete gave
way to is not remembered until the commit. Turning the cursor off fails
the words test, letting it serve any leaf fails the agreement tests, and
taking out the restart fails them and much of the suite.
`tests/test_fs_find.py` asks the machine's `fs_find` every question from
every start, the end and past it included; jumping past the restart, or
starting past the end where it is, fails it.

### 2026-12-05 · httpd, second batch: workers, timeouts, HTTP/1.1, sizes

httpd serves more than one client, keeps a connection for the next
request, and gives up on a client that stops. The design is
`docs/superpowers/specs/2026-12-05-httpd-concurrency-design.md`; the
reference is docs/kernel.md (Services: httpd, and `IO_TIMEOUT`).

**Decisions.**

- **ipd holds 32 connections, not 8.** Each takes 8 pages of ipd's heap
  (two rings of four, `TBUF`), so all 32 open take 256; they are taken
  when a connection's entry is first used, so the heap stops at the most
  open at once. The test harness provisions for 8 of the 32
  (`IPD_DEFAULT_CONNECTIONS`, tests/kernel.py), a test that wants more
  passes `connections=`; the many-connections test (tests/tcpmany.rs)
  opens six loopback connections, twelve entries, at once. 32 open was
  computed, not run: it wants 6 + 31 * 8 = 254 heap pages and 3 for the
  image and stack, in pages ipd's process takes from RAM.
- **A generic `IO_TIMEOUT` iocall (-7), not an httpd-only timer.** A
  read and a write time limit belong to the connection (ipd), set by
  `TcpStream::set_read_timeout` and `set_write_timeout`, so every thread
  and descriptor naming it sees the same. ipd has one alarm, set to the
  earliest deadline among held calls with a limit; a call without one
  sets none. Ticks are machine steps and ipd's own work spends them, so
  a limit near a million can pass before ipd sees an acknowledgement on
  its way (docs/kernel.md has the figure).
- **httpd's idle slices treat a timeout as "look again", never a
  failure.** A worker waits on an idle connection a second at a time
  (`IDLE_CHECK`, a one-second read limit) to look for a waiting
  connection, which it gives way to, or httpd ending. A slice that times
  out is the expected end of a wait; on a busy machine it may be short
  (ticks are steps), and a short one only means looking sooner. The
  real limits are `keepalive` (a connection idle after a reply) and
  `timeout` (a request head in all, a write without progress); only a
  head part-sent when `timeout` runs out is a 408.
- **Logging drops and counts; it never waits.** A line for a full queue
  (256 lines) is dropped and counted, and the logger says
  `httpd: N log lines dropped` before the next lines it writes, so no
  worker stalls on a slow standard error and the loss is not silent. The
  count is told with the next line, and by `-n` endings too (`log_lines`
  writes the pending count when `pop` returns None); it goes untold only
  if httpd is killed, or runs on with nothing more to write. **That path
  has no test:** it needs a console slower than httpd, and the queue lives in httpd, out of reach of host tests
  (tryhttp's). Reasoned from the code (`Log::line`, `log_lines`) only.
- **One thread per worker, a pool of 1 to 24, 8 by default.** The keys
  are `workers`, `timeout` (1 to 600 seconds, 10) and `keepalive` (0 to
  600, 5); tryhttp checks them. The most is 24, but that does not leave
  ipd's 32 connections room for others: served (24), queued (the queue
  holds `workers`, 24) and the one main holds can want 49 entries, and
  ipd has no per-listener backlog cap (a SYN takes any free entry), so
  under a burst httpd can hold all 32 at any worker count. A
  per-listener backlog cap in ipd is later work.
  **Corrected 2026-12-06:** that no longer holds. Every listener now has
  a limit in ipd and httpd's is `min(2 * workers + 1, 20)`, so a burst
  cannot take more than that; see the entry below, "ipd: a limit on each
  listener's connections".

**Measured 2026-12-05,** the program file by `tools.fs.built` as before
(a build without the cache gives the same).

- **httpd's size.** On main before the batch (a482b5f, and fb1b950 which
  differs only by a plan) 48,698 trytes, 3 image pages; now (a19a758)
  61,879, 4 pages: 13,181 more, and 7,013 under the 68,892 where a
  fifth page begins (by `spawn_file`'s rule: 9,843 in the first page,
  19,683 in each after; a fourth begins past 49,209). The 57,282 of
  2026-12-03 (above) is not what main built to by then, the file having
  shrunk since (not traced); a figure of 51,918 reported for the branch
  point was not reproduced, in two builds. Threads, the queues and the
  HTTP/1.1 rules are the 13,181.
- **A worker's heap.** A thread's stack is a 16,384-tryte block of the
  heap (`thread::DEFAULT_STACK`), the chunk buffer 19,629 (`CHUNK`) and
  the head buffer 4,096 (`HEAD_MAX`): 40,109 trytes, a little over two
  pages (19,683) with the allocator's units and the thread's own record.
  Eight workers are about 321,000 trytes (16.3 pages), 24 about 962,600
  (48.9). The logger's stack, 16,384, is one more block. The connection
  queue is small (a stream and an address per entry); the log queue is
  not bounded in bytes: a line escapes up to `HEAD_MAX` (4,096) client bytes
  at up to 4 characters each (`\xHH`), about 16.5 KB, so 256 lines are
  about 4.2 MB (about 214 pages), reachable by garbage heads while the
  console is slow. Harmless on the default 59,049 pages; the heap is not
  returned afterwards. Measured with the streaming
  test's machine, a page at a time: the smallest of `P_PROG0` + n RAM
  pages that serves one request was 156 to 159 pages for 1 worker, 171
  to 175 for 8 and 201 to 205 for 24 (a request for a small file; the
  test's 408,000-byte file takes no more heap). That is two pages a
  worker past the first, as computed. The default 8 no longer fit the
  smallest machine (`SMALL_RAM_PAGES`, 160 past `P_PROG0`, which holds
  `workers=1` and the logger), so that test says `workers=1`.
- **ipd's size.** Its image (the `ip` labels, first to `ip_end`) 20,944
  trytes before and 22,168 after, 1,224 more, and 2 pages both times (a
  second page ends at 29,526). `IO_TIMEOUT` and the held calls' limits
  are the growth; 32 connections are a table size, not code.
- **An idle machine stays idle by construction, not by measurement.**
  ipd sets no alarm for a call without a limit (docs/kernel.md, from
  `held.rs`), and a connection starts without limits; httpd's own
  threads set limits only on connections they hold. A listening httpd
  with no client ran 60 million steps on the shell build, before and
  after the batch alike, without output past its URL; but it ran to
  the step limit instead of reporting a deadlock either way (the network
  device may still deliver), so that run cannot tell an alarm from
  none, and it is not a test of it.

**The full gate** (2026-12-05, 2,177 passed, 3 skipped) found one stale
expectation in a test of an earlier batch: `tests/test_trystd.py`'s
`fetch -i` check read `HTTP/1.0 200 OK`; httpd's status line is now
always `HTTP/1.1` (a reply to an `HTTP/1.0` request still says
`Connection: close`). Changed there.

**Final review fixes (2026-12-05).** tryhttp took `Content-Length: 5` with
a following colon-less folded line (` 6`) as 5: a line that starts with
a space or tab is now `SpaceInName` before it is split at a colon. The
corrections above (the 24-worker claim, the log queue's worst case, the
dropped count at `-n` endings) and in docs/kernel.md (the log TIME, the
service file's text, the streaming buffer and floors) came from the same
review. New boot tests: a pause past one second on a kept connection,
`keepalive=0`, and a `Content-Length` over `BODY_MAX`; each was seen to
fail with the rule it covers removed from httpd.

## Slot arrays for fsd's leaves: a prototype for #201 (2026-12-06)

#201 asked whether a leaf should find an item by binary search (a slotted
page, or fence keys), at the cost of an on-disk format change. This is the
same lookup with no format change: fsd keeps, for the leaf in each of its 9
block windows, an array of where each item starts, in memory only.

- **What it is** (`user/fs_find.s`, `user/rust/fsd/src/win.rs`; the **Slot
  array** entry above). A window's record is three words (how many items the
  array has, N_USED as it saw it, and the window's residency number) and then 1,092 trytes (`FS_SLOT_CAP`,
  a leaf of 6 words an item, the least a real key and value make). `fs_find`
  binary-searches it; a leaf of more items is walked, as before, and so is
  any leaf the array could not be made for.
- **How it is made**: `node::verify` already walks every item of a node it
  reads from the disk, in Rust, about 25 steps an item. It now asks the store
  (`Store::verify_items`, `None` by default, so the host's store and the
  crate's tests keep the Rust walk), and fsd's answer is `fs_slot_verify`,
  the same checks in assembly (0 <= N_COUNT <= N_USED <= `ROOM` on whole words,
  which it makes itself: the Rust's `as usize` sees 32 bits; `KEY_MAX` words at
  most in a key, `ROOM` in a value, none below 0, N_COUNT items ending at
  N_USED), which notes where
  each item starts as it goes: no walk of its own. The first version walked
  a second time, on the leaf's first search, and with 9 windows thrashing
  (773 loads for 1,000 random lookups) that walk, 6.95M of 120M steps, ate
  most of the gain: 1,000 lookups were 2% cheaper, not 11%. A leaf that
  nothing verified (a split's right half) is made by its first search, which
  returns 1 and has `sys::find` call `fs_slot_verify` and ask again.
- **How it is kept**: `node::insert`, `remove` and `resize` are the only
  places an item is put in, taken out or resized in a node; each calls the
  store first (`item_added`, `item_removed`, `item_resized`), and fsd shifts
  the entries after it (`fs_slot_add`, `fs_slot_del`, `fs_slot_resize`).
  A split (`room_at`, tree.rs) moves words with `copy_words` and sets N_COUNT
  and N_USED, so it has no call. Every other change of a node is of words
  inside an item's key or value, or of the header's sequence number and sum.
  A `copy_to` of the same leaf to a new block (copy on write) and a copyin
  into it (`mark_dirty`) keep the array, which matters: dropping on
  `mark_dirty` rebuilt the leaf's array for every write to an inline file,
  13.8M steps (3.6%) in creating 2,000 files.
- **Identity** (the **Window residency number** entry above): every block
  `Windows` puts in a window (`read_into`, `zero`, `scratch`) gets a number from
  one counter (`Win::id`; kept by `copy_to`, which moves the same leaf), the
  record stores the one it was built for (`SL_ID`), and a search with another
  builds it again before anything else. It is the only way an array is tied to
  its leaf: there are no drop calls, so none can be forgotten (an earlier version
  had them, and the net below to catch a missed one). It is passed to `fs_find`
  and to `fs_slot_verify` as a whole word in memory; if the asked-again `fs_find`
  still says no array, `sys::find` walks (k = `NWIN`) rather than use a result
  that is not an answer.
- **The net**: a search compares the array's count and used with the leaf's
  N_COUNT and N_USED and has the array made again if they differ. That is how
  a split's cut leaf is seen, and a call the Rust forgot to make; it cannot
  see two changes that leave both numbers as they were (an item out and
  another of its size in, with no call). A prototype's fall-back-on-doubt,
  not a proof: the calls above are what keep the array right.
- **fsck and fsd agree on lengths**: `node::verify`'s own item loop (what the
  on-machine fsck runs, with no `verify_items`) now reads each item's key and
  value length as a whole word too (`node::lengths_sound`), as the header's
  counts and `fs_slot_verify` do; before, `as usize` on riscv32 took a length
  of 2^32 + 3 for 3, which fsck accepted and fsd's assembly rejected. Not run
  in the guest: a disk fsd refuses to mount (it walks the whole tree, so it
  rejects the crafted leaf) cannot boot a shell to run fsck, and the host's
  usize is 64 bits, so a host test cannot see the difference; the crate's unit
  test checks the predicate on those words.
- **Out of order**: `node::verify` never checked key order, and still does
  not. On a leaf whose items are out of order but whose sum is right, the walk
  and the binary search can answer differently (neither is right: both name
  an item boundary). Left as it is for Eelco to decide.
- **Inner nodes** have arrays too (`verify` makes one for every node), kept
  the same way, but `node::child_for` does not use them: it walked 19 items
  an inner node in these tests, 1.7 to 3.9% of the steps, and a binary search
  would save perhaps a third of that.
- **Space**: the image 71,346 trytes before, 82,227 after (9,936 the arrays: nine records of 1,104 trytes),
  of the 88,573 five pages hold (`FS_PAGES` stays 5). The deepest chain of
  calls 9,498 before and 9,570 after, of 29,520 and 29,508 (the largest frame
  of the assembly, which the stack check counts, is now `fs_slot_verify`'s 15
  trytes, from 3).
- **Steps** (detrytus e94591b, no JIT, shell.s of each tree; workloads as
  in #201's profile): creating 2,000 entries 467.7M to 365.8M (-21.8%);
  `ls` of the 2,000 entries 151.9M to 98.4M (-35.2%); 1,000 lookups 121.0M to
  102.5M (-15.3%); the whole test suite (2,057 runs, the new tests and
  `test_fs_find.py` left out of both) 9,926.9M to 9,817.1M (-1.1%), where
  `fs_find` was 106.3M (1.07%) and the search, its upkeep and `fs_slot_verify`
  (which takes over the Rust `node::verify`'s 19.6M) are 41.0M (0.42%).

### 2026-12-06 · Self-hosting, packages, static programs

The owner wants trylobite to build its own kernel, userland and
toolchain in the running system, as the BSDs do, and to update by
package rather than by rebuilding the world. `docs/roadmap.md` has the
plan; the decisions:

- **Rust stays.** The owner wants its safety, so trylobite code is not
  moved to Trice. rustc cannot run in trylobite (millions of lines, a C++
  LLVM, gigabytes), so the in-system compiler will be a new one for a
  written-down subset of Rust, emitting detrytus code directly, with
  `usize` a word. Host rustc keeps checking the same source in CI.
  Rejected: a ternary Rust fork (a rustc backend or LLVM target, far too
  large, as detrytus CONTEXT already found); Trice made safe (it would
  leave the Rust code and the shared `tryfs` crate behind).
- **Every program is static.** Shared libraries would need non-linear
  relocations at load time, position-independent code or fixed library
  addresses, and a dynamic loader. Pruning per program, no indirection,
  self-contained packages and less to attack outweigh re-shipping the
  users of a fixed library. What has to be fixed in one place goes in a
  server. If duplicated code ever costs too much memory, processes
  running the same program share code pages, after measuring.
- **One package per program,** with contract versions (system call ABI,
  server protocols, disk format) in its metadata, content-addressed and
  reproducible builds, atomic installs and snapshots for rollback.
  Packages built on the host come before self-hosting.
- **First steps:** the Rust subset with a lint, the `Word` type (#208),
  new tools in Rust.

### 2026-12-06 · The Rust subset, PR 1

PR 1 of #210 draws the line `docs/rust-subset.md` states and holds the
tree to it; no code moves yet. The design is
`docs/superpowers/specs/2026-12-06-rust-subset-design.md`; the rulings
made while building it:

- **One mechanism: a checker and a ratchet.** `tools/rust/subset` parses
  each `.rs` file in scope with `syn` and prints one line per violation;
  `tools/subset.py` compares the counts per file and rule with
  `tools/rust-subset-baseline.txt` (247 entries at the start), and
  `tests/test_rust_subset.py` runs it in the suite. A count over the
  baseline fails, and so does one under it, so the baseline always tells
  the truth; `--update` only lowers.
- **The rule names** are the contract the subset compiler's front end
  will take over: `dyn-trait`, `float`, `int-binary`, `fmt-macro`,
  `core-fmt`, `derive-debug`, `derive-nonstd`, `asm`, `const-generic`,
  `alloc-other`, `async`, `union`, `unsafe-no-safety`. The design's
  `ffi-int` and `repr-int` became positions where `int-binary` is not
  counted; its `int-usize` (`as usize` on a word) needs types, so it is
  left to review until `Word` exists.
- **`fmt-macro` counts `trystd`'s `print!` family** by name: those
  macros reach `format_args!` inside `trystd`'s `macro_rules!` bodies,
  which the checker never parses, so their calls went unseen at first.
  Counting them raised `fmt-macro` from 127 to 181 with no code changed.
- **`core-fmt` counts the paths after a `use`:** `fmt::Result` after
  `use core::fmt;` reaches the same machinery as the `use`. The checker
  collects the names a file's `use` items bind to `fmt` or its items;
  counting them raised `core-fmt` from 13 to 58 with no code changed.
- **Module files gated at their `mod` declaration.** The scope drops a
  module file declared under a test-only cfg (`tryfs`'s `power.rs`,
  under `all(test, feature = "std")`); `tryfs`'s host-only `mem.rs`,
  declared under `feature = "std"`, is exempt from `int-binary` through
  `EXEMPT`. The baseline fell to 241 entries.
- **A hand raise of a baseline count** is allowed only with the reason
  stated in the pull request, where review sees it; otherwise fix the
  code or add an exemption. A conflicted baseline is resolved by taking
  either side and running `--update`.
- **Known gaps, documented rather than checked:** the panic family's
  format strings, and binary integers in `extern "C" fn` signatures
  trylobite defines itself (26, listed in the document as review items
  for the kernel and `trystd` migration).
- **`lib/rust/trystd/build.rs` is exempt from `int-binary`,** as
  host-only code, through an `EXEMPT` entry rather than a second
  mechanism for one file.
- **Clippy deferred.** The pinned toolchain is `profile = "minimal"`,
  without Clippy; it would have to run per crate for the riscv target
  with `-Zbuild-std`, slow inside the suite; it cannot see the generated
  program projects without extra plumbing; and one mechanism is one
  source of truth. A later PR may add a `clippy.toml` for editors.
- **`impl Trait`** in argument and return position is allowed, as
  monomorphised sugar for a generic; no rule counts it.
- **`#[derive(Debug)]`** is counted under its own rule, `derive-debug`
  (57 today). No `Debug` impl survives pruning in any program, so it
  costs nothing at run time, but `unwrap`, `expect`, `{:?}` and
  `assert_eq!` bound it at compile time. Removing all of them and
  building every non-test target showed 56 of today's 57 serve only
  tests; `io::ErrorKind`'s is
  needed by `io::Error`'s hand-written `Debug`, which `.unwrap()` on an
  `io::Result` needs (`PoisonError`'s is the other hand-written one).
  The document proposes test-only (`#[cfg_attr(test, derive(Debug))]`),
  with those three kept until their callers stop unwrapping, awaiting
  the owner.
- **The cryptography boundary.** Three files that call crates.io
  cryptography crates are exempt from `int-binary`; `tryssh` and the
  other callers of `trycrypto` are not. The crates.io crates themselves
  are a known gap before milestone 4.
- **What `core` and `alloc` trylobite reaches** was measured once, from
  the pruned translations of all 64 programs, the kernel, fsd and ipd:
  179 items of `core` (411 instances) and 86 of `alloc` (219), a floor
  since inlined code is not counted. Formatting and floats are 62 of
  `core`'s items, all from `fmt-macro`, `core-fmt` and `float` uses
  (panics abort without formatting). Method and figures are in the
  document; no tool is kept.

### 2026-12-06 · The guest test programs and `derive-debug`

The owner ruled on the two open points of the Rust subset (#210).

- **`derive(Debug)`**: `Debug` may exist only in the host test build.
  Write it as `#[cfg_attr(test, derive(Debug))]` on the type where it is
  defined, so `cargo test` gets it and nothing trylobite builds does; a
  plain derive is outside the subset, and so is any `Debug` in code
  trylobite builds and runs, its own test programs included. The 56
  test-only derives move to `cfg_attr` in each crate's migration PR; the
  three in normal code (`io::ErrorKind`, and the hand-written `io::Error`
  and `PoisonError` impls) go when the `unwrap()` calls that need them are
  replaced, which `core-fmt` reaching zero requires anyway.
- **The guest test programs are in scope.** The `tests/*.rs` programs are
  built for detrytus and run inside trylobite, so they follow the subset.
  All 30 are guest programs (each has a `main`, none is `cfg(test)`), so
  the rule is the path: top-level `tests/NAME.rs`; a `tests/` directory
  inside a crate is still host test code. The baseline rose by the new
  scope, not by new code: `int-binary` 103 in 29 files, `fmt-macro` 109 in
  12, `alloc-other` 5 in 2, all in `tests/*.rs`. Merging main brought
  #205's `tests/tcpfill.rs` and `tests/tcplimit.rs` (and one more count in
  `tests/tcpmany.rs`) into the same scope: `int-binary` 24 and `fmt-macro`
  6 more, raised by hand for the same reason. Undo this only by moving
  the programs out of the system's tests, which would also take away what
  they test.

### 2026-12-06 · ipd: a limit on each listener's connections

ipd's 32 entries were anyone's: a SYN to any listener took a free one, so
a burst at httpd could fill ipd and lock out sshd and telnetd, the way
in to see what is wrong. Each listener now has a limit, and the limits,
not the burst, decide who gets an entry. The design is
`docs/superpowers/specs/2026-12-05-ipd-listen-limit-design.md`; the
reference is docs/kernel.md (The network, Listener limits; Services:
httpd).

**Decisions.**

- **Reservations, not plain caps, not a backlog, not a blunt reserve.** A
  cap per port can add up past 32, so a busy sshd could still crowd out
  telnetd. A backlog (waiting connections only) would not stop httpd,
  which accepts eagerly. A blunt reserve of a few entries for ports that
  hold none needs no new call, but its size is a guess. A limit that is
  also a reservation (ipd keeps the whole limit for the port, used or
  not) is the strongest guarantee; the costs are idle reserved entries
  and that `IP_LISTEN` can now fail, with `E_NOSPC`.
- **The numbers.** `LISTEN_DEFAULT` 4 (what a one-word `listen` gets, so
  sshd and telnetd get four sessions each), `UNRESERVED` 4 (entries no
  reservation may cover, for outgoing connections and the echo service),
  so the limits together are at most 28 of the 32. httpd's is
  `min(2 * workers + 1, 20)`: the served, the queued and the one in
  main's hand, 17 at the default 8 workers, 20 from 10; 20 + 4 + 4 is
  the 28. A listen that would pass 28 is `E_NOSPC` and changes nothing;
  httpd treats it as fatal at start, `httpd: no space left`, exit 1.
- **Past its limit a SYN is dropped, never reset.** The client sends it
  again, as when ipd has no entry free; a reset would end the client's
  try at once. A refused connect is `E_NOSPC`, a refused echo SYN is
  dropped.
- **A count is not a running number.** `count` walks the 32 entries on
  each SYN and connect: entries not free, on the port, neither echo nor
  outgoing, each until its entry is free (a connection that lingers
  closing still counts, or a port could pass its share by closing
  connections). Nothing is kept in step, so nothing can drift; the walk
  costs 32 comparisons per SYN.
- **`Tcb.out` marks an outgoing entry, in place of "`cpid` set".** The
  design spec said an outgoing connection is one with `cpid` set;
  `connect` clears `cpid` once the descriptor is open, so an open
  outgoing connection would then count as a listener's. `out` is set in
  `connect` and stays (dated note in the spec).
- **A SYN to port 0 is now refused.** `ports` holds 0 for a process that
  does not listen, so the old test (`position(|&p| p == dport)`) found
  the first non-listener and parented a SYN to port 0 to it. Admission
  now looks for `p != 0` and the SYN is refused like any to a port nobody
  listens on.
- **`ended` frees a thread's listen too.** A thread's end reaches ipd as
  `NOTE_ENDED` (`thread::bury`, `rk_ipc_ended`) like a process's, and
  `ended` clears the port and limit of that slot, so its reservation is
  free at once. `include/layout.s` and docs/kernel.md said "a process
  ended"; they say "process or thread".
- **trystd.** `TcpListener::bind` still sends one word and gets the
  default; `bind_with_limit(addr, limit)` sends both. `tests/test_ip.py`
  passes 0 explicitly at every `IP_LISTEN` site, so the default never
  depends on a register's leftover.
- **A listener's SYN takes no entry another holds back.** It was taken
  whenever the port was under its limit and an entry was free. Entries
  counted to no listener (a thread's accepted ones once it listens on
  another port, a stopped listener's unaccepted ones, a stopped
  service's closing ones) can leave fewer free than are held back, and
  then one listener ate another's reservation. Now it needs free >
  reserved less its own held-back (final review; tcplimit `orphan`).
- **httpd: an idle connection also gives way when httpd is full.** From
  20 workers on httpd's limit, 20, is no more than its workers: every
  connection it holds is served, the queue stays empty, and ipd drops
  the next SYN before it can reach the queue, so no idle connection gave
  way and a new client waited out a whole keepalive (final review).
  Eelco's decision: an idle kept connection gives way after an
  IDLE_CHECK slice when httpd holds as many connections as its limit
  (`Shared::held`, from main's accept to the close). The case needs
  twenty connections, forty entries on a looped link, so it has no test;
  `test_httpd_counts_closed_connections_out` shows closed connections
  are not counted as held.
- **`NTCP` is in include/layout.s.** It was a literal in tcp.rs while 28
  and 20 were repeated in httpd and the tests. tcp.rs takes it from
  `crate::layout`, httpd's `LISTEN_MAX` is `NTCP - UNRESERVED -
  2 * LISTEN_DEFAULT`, the Python tests use `L`, and `tests/tcplimit.rs`,
  whose counts are worked out for 32/4/4, asserts those at build time.

**Measured 2026-12-06,** ipd's image from `ip_main` to `ip_end` (the
`ip` labels; a build of `tests.kernel.build` with the net and ip
servers, the labels from the image's metadata): 21,630 trytes on main
(87b7e07) and 22,104 on this branch, 474 more, and `IP_PAGES` 2 both
times (a second page ends at 29,526). The limits, the count and the
reserved total are the growth. The 22,168 given for ipd after batch 2
(above) was not reproduced from main: the same method gives 21,630 for
it, so what differed between that figure and main's is not traced.
A SYN past a limit costs one walk of the 32 entries.

**Tests.** `tests/tcplimit.rs` runs on a looped link, one case a run
(`tests/test_tcp_limit.py`): a limit of 2 holds one accepted and one
waiting and a third connect waits; `bind` gives 4; with 20 and 8
reserved a fifth connect anywhere is `StorageFull` and a connection to
each listener is still taken; an over-committing listen is `E_NOSPC` and
leaves the caller's earlier listener as it was; a stopped listener, or a
thread that ended without stopping, gives its reservation back at once;
an accepted end that stays open counts after the other end has closed; an
outgoing connection from a port does not count against a listener that
later takes it; a SYN to the echo service is dropped when listeners hold
back all the free entries; a listener under its limit does not take entries
another holds back while a thread's accepted connections, from before it
listened elsewhere, use some. `tests/test_ip.py` has the one-word default, an
`E_INVAL` limit, port 0 stopping with a bad limit, `E_NOSPC` past 28, and the SYN to port 0;
`tests/test_httpd.py` the limit following `workers`, the cap of 20, the
cap being exactly 20 (workers=24 listens beside 8 held, not beside 9), and
a refused listen ending httpd with exit 1.

**The full gate** (2026-12-06, `uv run pytest -n 8`): 2,232 passed, 1
skipped, 2 failed: `tests/test_work_dir.py`'s interrupted-run test
(1 hart, 3 harts) timed out at its 60 seconds while another checkout's
suite ran on the same machine. Run alone, the file passes (6 passed).
`ruff check` and `ruff format --check` clean; `cargo test` in
`lib/rust/trystd` and `lib/rust/tryhttp` pass.

### 2026-12-06 · trynum, the ternary integer types (PR 3)

PR 3 of #210 adds `lib/rust/trynum` and moves the detrytus pin to
`0b24c70`, whose `detrytus.*` word builtins make each of `Word`'s
operations one instruction on the word (sgaduuw/detrytus#110); the
limbs a word crosses a function boundary in are joined and split
around it (docs/rust-subset.md, the integer rule). The owner chose to ship the
crate and the pin alone: nothing uses the types yet; the kernel's
`type Word = i64` and #208 go with the migration PRs. The plan is
`docs/superpowers/plans/2026-12-06-trynum.md`; its rulings, which the
spec left to the builder:

1. **The crate is named `trynum`.** It sits beside `trystd`, laid out
   the same way, and a program gets it the same way (below).
2. **`DWord` is backed by `i128`.** The translator carries an `i128` as
   four limbs with helpers: correct and simple, but slow. Nothing uses
   `DWord` yet; a version built from two `Word`s is worth measuring only
   once a real user is hot. If wrong, the cost is a rewrite inside the
   crate; the API stays.
3. **`Tryte` is backed by `i32`, `Trit` by `i8`.** An `i16` would go
   through the translator's 2-byte load helper (`ll$ld2`), a call; an
   `i32` is one `bld`. Rust lays a `Tryte` out in 4 trytes instead of 2,
   which does not matter under rustc, and the subset compiler will lay it
   out as one. If wrong, the cost is memory in structs of many trytes.
4. **Division by zero aborts,** in every build, on host and detrytus:
   `/` and `%` check the divisor first rather than return the machine's
   silent 0. `wrapping_div` (0) and `wrapping_rem` (the dividend), and
   `checked_div`, are for code that means otherwise. If wrong, a branch
   per division.
5. **`Ord` comes from `wcmp` on detrytus** and from `i64::cmp` on the
   host, so an ordering is the machine's `cmp` (plus a `band` on its
   result). `==` is the derived `i64` comparison, about the same cost.

And one from review of the crate:

- **`Debug` through a `debug` feature,** enabled only under
  `[dev-dependencies]`. trynum's own `cfg(test)` does not reach a
  dependent's tests, which need `Debug` to `assert_eq!` trynum values;
  a feature named only in dev-dependencies is on in host test builds and
  off in everything built for detrytus, so the subset's `derive-debug`
  ruling (above) holds. docs/rust-subset.md shows the two lines.

**On detrytus, the host's answers** (`tests/rtrynum.rs`,
`tests/test_trynum.py`, the first run of trynum's riscv32 path). The
guest program prints 122 results: every edge of the plan's Review
Focus 1 (`Word::MAX + 1` wrapping to `MIN` in a release build, the same
at a tryte's ±9,841), division and remainder signs, ÷0 through the
wrapping and checked forms, `checked_*` at the edges, `mul_wide` at
±`WORD_MAX`, trit-wise `tmin`/`tmax`, trit shifts, `Ord` on negatives
(and core's sort over it, which reads `wcmp`'s −1 through an `i32`),
the checked narrowings' `None` cases, and some `DWord`, `B32` and
`B64`. The test works each value out in Python from the rules, never
from the guest, and they agree. The program has no subset counts: it
prints digit by digit through `Word` and one `write_all`, since the
`print!` family counts as `fmt-macro`. `tools/fs.py` gives it the crate
as it gives `trystd`'s companions: `trynum` is in `LIBRARIES`, added to a
program's project when its source names `trynum::`.

**The builtins are used** (Review Focus 5), checked in the translated
assembly: `test_word_add_is_one_instruction_on_detrytus` takes
rtrynum's `add_words` (`a + b`) and everything it calls. Through the
builtin that is 23 instructions, straight through: the two arguments
joined from their limbs, the one `add`, and the split. With `sys.rs`'s
cfg forced to the host path (tried, then put back) it is 271, calling
`ll$srem64`, `ll$mul64`, `ll$udiv64` and `ll$urem64`, with branches; the
test fails on that, as it should.

**Inlined into the caller** (found writing the guest test, fixed in
review). Without `#[inline]`, rustc inlined only the thinnest wrappers
(`Add::add` into its caller) and called the rest across the crate
boundary: in rtrynum `Word::new` was called 77 times, and each `Word`
operation was a call that joined its arguments' limbs and split the
result around the one instruction, so chains of builtins never fused.
A Word `a + b` was a call plus 23 instructions against 9 inline for an
`i64` add, so a migrated kernel would have got slower. Now every small
method of the six types and every wrapper in `sys.rs` is `#[inline]`
(not the extern declarations, and not `DWord`'s `i128` `wrap`, `split`
and `wrapping_mul`, which are long). rtrynum went from 10,061
instructions with 271 calls into trynum to 7,964 with 5 (`DWord`'s, and
core's sort instance); `add_words` from 23 instructions to 17, and
`(a + b) * c - a` from 77 with three calls to 27, straight through with
one split. `test_word_chain_fuses_on_detrytus` holds that: no call, one
`bsh`. `make benchmark` was unchanged, 195,232,197 steps before and
after: nothing in it uses trynum yet.

**Inlining let rustc answer for the machine** (found in the final
review). With trynum inlined, LLVM folded every non-builtin operation on
rtrynum's constant inputs at build time: the Tryte, Trit, `DWord`,
binary and narrowing lines, `wrapping_new` and `from_i64` reported
rustc's answers, not detrytus's (Tryte's modulus, 19683, appeared 6
times in the translation before the inlining and 0 after). The builtins
are opaque calls, so the Word lines still ran. rtrynum now reads those
operands through `opaque`, a volatile read, so they run on the machine
(19683 appears 8 times again); `test_tryte_arithmetic_runs_on_detrytus`
and `test_binary_arithmetic_runs_on_detrytus` guard it. A guest test
that checks a library on constants has to hide them from the compiler.

### 2026-12-06 · The repository laid out by role (#227, under #212)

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
background (httpd, sshd, ntpd, svcd, dhcp, telnetd) stay in
`sbin/` (AGENTS.md). The dated entries above, and the plans and specs
before this one, keep the old paths. A checkout from before the move
keeps untracked leftovers after pulling it (the generated
`user/fsd-rust.s` and `user/ipd-rust.s`, Cargo.lock files): `rm -rf
user lib/rust`.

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

### 2026-12-06 · Which language where: Rust, then Trice, then assembly

The owner had kept Rust for its safety and set Trice aside, then asked
whether Trice could serve where Rust is not possible. About 3,900 lines
of hand-written assembly remain, and the #210 migration touches none of
it. The rule, in `docs/roadmap.md`:

- **Rust wherever it works,** including the five servers still in
  assembly (`init`, `consd`, `piped`, `netd`, `diskd`), which move to
  Rust as ipd did (#194). Trice would port them faster but give up the
  safety Rust was kept for. (Superseded 2026-12-23, see "The assembly
  servers go straight to Tryst": they skip Rust.)
- **Trice where Rust is a poor fit but a compiler still beats hand
  assembly:** the speed leaves Rust calls into (`servers/fsd/fs_find.s` first, as a
  pilot), which are assembly only because Rust was slow on the binary
  path. Trice works in words and trits natively and goes to detrytus
  without LLVM.
- **Assembly only where nothing else can work:** trap entry and exit,
  context switches, boot entry, locks, the boot ROM (about 650 kernel
  lines plus `firmware/boot.s`).
- Open before the first Trice leaf: the calling convention for words
  between Rust (an `i64`, two registers) and Trice (one word, one
  register).

### 2026-12-08 · tryfs on trynum's types (#220)

#220 moves `crates/tryfs`, the filesystem core fsd, fsck and the host
tool share, onto trynum's types, in two pull requests (stages 1 to 7,
then 8 to 18). The plan, with each stage's figures, is
`docs/superpowers/plans/2026-12-06-tryfs-migration.md`.

- **What moved.** Every number tryfs keeps on the disk is a `Word`:
  block and inode numbers, sizes, times, sums, sequence numbers, keys
  and errors. Positions inside a block stay `usize`. The crate reads
  layout constants from `consts.rs`, values as `Word` and offsets as
  `usize`; `tryfs::layout` keeps the `i64`s for callers. Names are
  `&[Tryte]`. The checker returns `CheckError` values, written out by
  `describe` instead of `format!`, and keeps sorted `Vec`s instead of
  B-trees. `write_block` takes its fill as a generic, not `dyn`.
  tryfs's subset counts are 0, apart from the host-only `mem.rs`,
  which is exempt.
- **Callers convert at their edge.** fsd, fsck and the host tool keep
  their own integers, except that fsd holds inode numbers as `Word`.
- **Conversions cost nothing in a release build.** `index` and `word`
  in `consts.rs` carry every conversion between a word and a position,
  checked by `debug_assert` only: a release check cost fsd 6% of its
  steps. fsd's and fsck's `Store` read words with
  `Word::from_i64_unchecked`, since a range check there cost about 19.5%.
- **Comparisons stay ternary.** `Word`'s order stays `wcmp`'s (trynum's
  ruling 5), so a `Word` stays on the machine's ternary operations; the
  owner accepts reasonable costs for that. The ruling's cost claim does
  not hold under today's translator: each operand of a builtin is
  joined from two 32-bit limbs first (9 instructions), and the builtin
  is an opaque call, so LLVM cannot hoist or merge a comparison as it
  did an `i64` one. trynum's `cmp`, `partial_cmp`, `lt`, `le`, `gt` and
  `ge` are `#[inline(always)]`. tryfs hoists `walk`'s level test by
  hand and spells out its hot range checks: a `Word` range's `contains`
  stays a call through core's `&Word` comparisons at fsd's opt-level.
- **Numbers,** against the base: boot +0.22%, creating 2,000 entries
  -2.38%, listing them -0.12%, 1,000 lookups +0.50%, `make benchmark`
  +0.21%. fsd 82,482 to 87,354 trytes (5 pages, 1,219 below a sixth),
  deepest stack 9,570 to 9,681. In the lookups fsd joins limbs twice as
  often as at the base (+453,906 steps), which other savings mostly
  offset; removing the joins is detrytus#112's.
- **Left for later:** fsd's own migration (the rest of #208). fsd's
  `sys::trytes` builds each `Tryte` with `Tryte::new`, whose range
  check stays in the code behind the opaque `tex` (0.31% of lookups);
  an unchecked constructor in trynum would remove it.

### 2026-12-09 · trystd and the small libraries on trynum (#221)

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

### 2026-12-09 · One system-call layer, stage 1: fsd (#241)

Rust made its system calls through three copies of an i32 stub (trystd's
`sys`, fsd's `fs_sys`, ipd's `ip_sys`), and each cut every argument to
32 bits: fsd answered an lseek of 2^31 as -2^31. Shape A of the issue's
design, owner's decisions in the plan
(`docs/superpowers/plans/2026-12-09-trysys.md`):

- **Words through memory.** `lib/rust-sys.s`'s `syscall` loads a0 to a5
  from six words at `tp`, makes the call and stores a0 to a5 back;
  `crates/trysys` stores and loads them with the word builtins. No limb
  surgery in assembly, which detrytus #112 could never remove.
- **One file, a copy each.** `.include` pastes into one symbol table,
  so `tools/server.py` puts the file ahead of the translation of a
  server whose crates include trysys and prefixes it with the rest
  (`fs$syscall`). No label may be `sys`, or the prefixing rewrites the
  instruction. ipd keeps its own `ip$abort` until it takes trysys.
- **E_INTR is called again, in servers too.** fsd never gets it today:
  the kernel cuts a wait short only for a caught signal, fsd catches
  none, diskd ignores `NOTE_INTR`, and `reply` never waits. Were it to
  come, calling again is right, since `E_INTR` means nothing happened.
  The retry reads the words again, so it holds only while no handler
  calls through the same words: a handler shares `tp` with the call it
  cut short. trystd's handler does call (sigreturn), so its signal
  entry must give the handler six words of its own (Granny, plan stage
  2; `tests/test_rust_sys.py` pins it as a strict xfail).
- **A panic exits with `RUST_PANIC` (101)** in servers as in programs;
  fsd exited with `E_IO`, which reads as a disk fault. `RUST_PANIC`
  moved to `include/layout.s`, which both now read.
- **A position stays a word.** With whole words, two seeks of
  `Word::MAX` reach past a word, which no answer can carry, and a write
  there ended fsd (tryfs's `Word::new` aborts); at the base it took about
  1,800 seeks of 2^31 - 1. lseek now refuses such a position, `E_INVAL`.
- **Declared over `Word`.** trysys declares `detrytus.lw` and `sw` over
  `Word`, `repr(transparent)` over the `i64` they take, so the LLVM
  signature is the same and the callers need no conversion. It is not
  what keeps the crate off the baseline: the checker never counts items
  in `extern` blocks, so `i64` there would count nothing either.
- **fsd's adapters stay i64** (`sys::call`, `more`, `exit`) until fsd's
  own move to trynum, so its call sites did not change.
- **Numbers** against a9d6e11: `make benchmark` 191,028,728 to
  191,909,337 steps (+0.46%); fsd 87,354 to 87,867 trytes from `V_USER`,
  706 under its five pages; ipd and every program unchanged. `call`'s
  argument loop, left a loop at opt-level z, first cost +0.98%: written
  out, the stores halved it for 66 trytes.

### 2026-12-09 · One system-call layer, stage 2: trystd (#241)

trystd's word calls take the same road as fsd's
(`docs/superpowers/plans/2026-12-09-trysys.md`, stage 2):

- **Programs carry `lib/rust-sys.s`.** `lib/rust-start.s` includes it,
  and its `abort` replaces the start code's. Each thread's words at
  `tp` grow from three to six: `rt$more` for the first, the block
  `thread::spawn` gives each other. The old `sys` keeps a1 to a3 in
  the first three until #223 retires it with the i32 forms.
- **`call_w` is `trysys::call`.** A call's number and arguments reach
  the kernel whole, so `call_w` no longer refuses one past an i32 with
  `E_INVAL`: the kernel or server answers for it. A seek to 2^31 works;
  a descriptor past an i32 is `E_BADF`; a call number past an i32 is
  `E_NOCALL`. `sysw` and its split of the
  result into limbs went. `receive_w` and `reply_w` stay on `call_w`:
  nothing outside trystd calls them, so trysys's `receive` and `reply`
  wait for ipd (stage 3). No call pairs the old `more` with `call_w`, nor
  `more_w` with an old call: the two layouts at `tp` overlap.
- **Ids stay at i32 until #223.** Whole words let root set an id past
  an i32, but trystd's readers cut a word to 32 bits (`word_at`), so a
  uid of 2^32 would read back as root's 0 (passwd, su and login check
  `getuid` or `geteuid` for root). `setresuid_w`, `setresgid_w`, `chown_w` and
  `setgroups_w` refuse an id outside 0 to i32::MAX with `E_INVAL`
  (`users::check_id`; `KEEP_ID` still keeps one); `setgroups_w`, which
  took groups whole since #221, checks each before the call. #223 widens
  ids together with the readers (Eelco's decision). *Done in #223's ids
  PR (2026-12-12): trystd reads and sets ids whole, and the refusal is
  gone.*
- **A signal handler calls on words of its own.** The words hold the
  call a signal cut short, for `syscall` to make again; a handler's own
  call wrote over them, so a recv came back as the handler's last call
  and lost its message. trystd's entry now calls `signal_words` (start
  code), which points `tp` six words below `sp` and jumps to the Rust
  `run`; sigreturn restores `tp` with every other register. Passing
  `run` from Rust keeps it in the translation, which keeps only what
  `main` reaches. `tests/rsig.rs`'s `call` mode is the check; Granny's
  assembly test stays a strict xfail, showing why the entry must.
- **Numbers** against 8560644: `make benchmark` 191,909,337 to
  191,748,805 steps (-0.08%); programs 40 to 64 trytes larger, none
  changed page (ssh 160 spare, from 224); fsd and ipd unchanged.

### 2026-12-10 · One system-call layer, stage 3: ipd (#241)

ipd takes the road fsd and trystd took
(`docs/superpowers/plans/2026-12-09-trysys.md`, stage 3), which closes
#241:

- **Seven stubs went from `servers/ipd/ipd.s`**: `ip_sys`, `ip_more`,
  `ip_receive`, `ip_reply`, `ip_alarm`, `ip_exit` and `ip$abort`.
  `ip_main` points `tp` at six words; `receive`, `reply` and `alarm`,
  which went through memory to carry whole words, are plain calls.
- **No `trysys::receive` or `reply`, for good.** ipd's own wrappers
  each make one `call`, as trystd's `receive_w` and `reply_w` do, so a
  trysys wrapper would only pass through (the step 1 Ponytail cut).
  This replaces the design comment on #241 and stage 2's "wait for
  ipd": trysys has `call`, `more`, `exit` and `abort`, and no more.
- **A panic exits with `RUST_PANIC` (101)**, the shared `abort`, not
  `E_IO`, as fsd's does.
- **The address guards went.** `copyin` and `copyout` refused an
  address past an i32 themselves, since the stub cut it: cut, 2^32 past
  a good buffer is that buffer, and a write from there read it
  (`tests/test_ip.py`, seen with the guard gone and the old stub). The
  kernel now gets the address whole and refuses it, `E_FAULT`.
- **Every server has trysys**, so `tools/server.py` puts the entry
  ahead of each translation without asking.
- **Numbers** against b0a9e3d: `make benchmark` 191,748,805 to
  191,528,663 steps (-0.11%); ipd 22,344 to 22,248 trytes (7,276 spare
  under its two pages); fsd and every program unchanged; ipd's `sys.rs`
  lowers the subset baseline (int-binary 79 to 62, unsafe-no-safety 18
  to 11).

### 2026-12-10 · Builds name the crates through a link in the project (#248)

The same commit built to different programs in different worktrees:
httpd came out at 62,300 or 62,340 trytes, and the program cache, keyed
by contents, served one checkout's build to another's.

- **Cause:** cargo hashes a path dependency outside the project's
  directory by its absolute path, and that hash is in every symbol the
  crate defines. trystd and the libraries sit outside a program's
  project (in `$TMPDIR`), and tryfs, trysys and trynum outside fsd's and
  ipd's. Different names reorder the translation, and so the image: at the
  paths tried, httpd alone moved (by 40 trytes), and only at some paths;
  the IR of every crate moved at every path.
- **Fix:** each project has a `root` link to the checkout
  (`toolchain.link_root`) and names the crates as `root/crates/NAME`.
  Cargo hashes those relative to the project. `cargo_env` maps `root`
  to `/trylobite`, so the paths in panic messages are the same as
  before. fsd and ipd now build from a copy of their manifest in the
  work directory (`server.project`), since their own directories are
  where cargo found the crates by `../../crates`; the sources, the
  toolchain pin, `include/` and the lock are links, so a lock cargo
  changes is written in the crate's own.
- **Not changed:** the kernel. Its crate hashes never depended on the
  path (its dependencies are crates.io's), and its `trykern.s` differs
  between checkouts only in comments that name the work directory.
- **The check** is `tests/test_path_independent_builds.py`: it builds a
  program's IR and the translation of each server and of the kernel
  from two copies of the checkout at different paths, and the digests
  must match. It failed on c46fdaa for the program and the servers (the
  kernel's case passes, as it should), with every build succeeding. The issue's
  suggestion, to rebuild a sample and compare it with the cache, passes
  inside one checkout, where fresh and cached builds agree.
- **Numbers** at one path, against c46fdaa: every program byte for byte
  the same (99 of 99), `make benchmark` 191,528,948 steps both, the
  kernel's room the same. Other paths may differ from before: one
  now builds what every path builds.

### 2026-12-11 · System-call buffers may cross a page (#256)

`info`, `hartinfo`, `proc`, `getcred`, `setgroups` and `spawnas`'
record refused a buffer that crossed a page with E_FAULT, though it was
all the caller's. A buffer on the stack crosses one whenever it happens
to sit at a page's edge: `os::process` met it whenever its stack was
that deep.

- **Fix:** `mem::span` looks up the buffer's one or two pages and
  `Span::at` gives where each word is. A word never crosses a page, as
  every page starts 2 above a multiple of 3. Misaligned buffers and
  trytes that are not the caller's still get E_FAULT.
- **getcred** copies the PCB's ids in at most two pieces
  (`Span::put`). Word by word through `Span::at` cost it 1,928 steps a
  call against 1,013 before, and fsd asks it on every request: 0.93%
  on `make benchmark`. It now takes 747.
- **The check** is `tests/test_page_buffers.py`: each call writes or
  reads a buffer across the stack page's upper edge, which is the own
  page's lower one, V_USER - 9841. proc, info and hartinfo prefill it
  with 13s and must leave what they leave in an ordinary buffer;
  getcred refills the groups setgroups read with 13s first. All ten
  cases fail with E_FAULT on 064ff5d's kernel.
- **Numbers** against 064ff5d: every program byte for byte the same,
  `make benchmark` 183,176,554 steps against 183,438,505, and the
  kernel's code 52,667 trytes against 51,500.

### 2026-12-12 · trynum's wrapping division by zero traps (#266)

detrytus ISA 0.16 (sgaduuw/detrytus#134) makes `div` and `rem` by zero
trap with cause +10, where they gave 0 and the dividend. trynum's
`Word::wrapping_div` and `wrapping_rem` are those instructions, so the
choice was to check for zero first and keep the old results, or let
them fail as Rust's own `i64::wrapping_div` does.

- **They fail.** On detrytus the `div` traps, with no extra code: the
  process gets SIGFPE, and at its default ends as a fault with cause
  10. On the host, sys.rs's model panics (`a / b`), Rust's "attempt to
  divide by zero". A zero check would cost a branch per division for a
  result nobody asked for; `checked_div` is there for code that means
  to handle zero.
- **`Tryte` follows**, as its division is documented as the machine's:
  `wrapping_div` and `wrapping_rem` are now plain `/` and `%`, which
  panic on zero on the host and on detrytus alike (rustc checks first).
- **`/` and `%` keep their own check** (ruling 4 of 2026-12-06), so a
  panic names `Word` or `Tryte`; only the `wrapping_*` results for zero
  changed.
- **The checks:** host tests that each panics on zero, the trit model
  (crates/trynum/tests/model.rs) expecting a panic for a zero divisor,
  and on detrytus `rtrynum div0`, which must end as a fault with cause
  10 (tests/test_trynum.py). rtrynum's three lines for a zero divisor
  are gone.
- **The word chain** (`test_word_chain_fuses_on_detrytus`) now ends in
  no split at all: since detrytus#123 a word a local function returns
  crosses in one register.

### 2026-12-12 · SIGFPE, the first synchronous signal (#266)

Since detrytus ISA 0.16 a division by zero traps with cause +10. The
firmware now hands that cause to the kernel (`EDELEG_ALL`); before, it
reached ring +1, which powers the machine off. A user process that
divides by zero faults with cause 10, as any fault; one that catches
`SIGFPE` (8, POSIX's number) can handle it.

- **Synchronous.** Every other signal is posted, pending, and taken on
  the way back to user mode by whichever thread lets it in. SIGFPE
  belongs to the thread that divided and to that instruction, so
  `rk_fault` delivers it there and then (`signal::fault`, through the
  same `deliver` as a posted signal), and it is never marked pending.
  Its frame goes on first; a pending signal the thread lets in is then
  taken in `resume` as ever, a frame on it, and runs its handler before
  SIGFPE's starts, as any two waiting signals do.
- **Default, ignored or blocked keep the fault path.** A process that
  does not catch SIGFPE, or whose dividing thread blocks it, ends
  exactly as a fault did before: `wait` says `WAIT_FAULTED` with cause
  10, and the console prints the fault line. So nothing that faults
  today changes, and ignoring or blocking a division by zero (undefined
  in POSIX) cannot loop forever on the same instruction. A frame with
  no room on the stack is a fault too, where a posted signal is a kill.
- **The frame's pc is the faulting `div`.** Returning from the handler
  runs it again and traps again, as POSIX has it; a handler that means
  to go on moves `SF_PC` past it (3 trytes: no compressed form
  divides), and finds the destination register unchanged. The test does
  both: the first return re-runs it, the second skips it.
- **Who reaches it.** rustc checks every divisor before it divides, so
  Rust only reaches the trap through trynum's `Word::wrapping_div` and
  `wrapping_rem`, the machine's instructions (the entry above). It
  matters for assembly and Trice. No `si_code` (`FPE_INTDIV`): the
  signal is the only cause, and the frame does not carry `tval`.
- **In the kernel** a division by zero is `kpanic`, as any trap there.

### 2026-12-12 · trynum::Float, the machine's own floats (#263)

detrytus has ternary float instructions (isa.md 7.11) and builtins for
them in `detrytus ll` (sgaduuw/detrytus#118, pinned at a633d02), so
trylobite's two float programs can leave Rust's binary `f32` and `f64`,
and with them the coprocessor every process pays for. The first step
is the type.

- **`Float` is a word**, private inside, as `Word` is: `+ - * /`,
  `sqrt`, `mul_add`, `min` and `max` are the instructions; `==`, `<`
  and `<=` are `feq`, `flt` and `fle`, a NaN unordered, so it is
  `PartialEq` and `PartialOrd` only, and `total_cmp` is `fcmp`.
  `classify` is `fclass` as core's `FpCategory`. `from_word` is
  `fcvt.f.i`; `to_word` truncates and saturates as Rust's `as` does
  (`fcvt.i.f.rtz`), `to_word_round` rounds (`fcvt.i.f`). Negation is
  `0 − x`, as isa.md says. `from_trits` and `to_trits` reach the
  encoding, named for trits rather than `f64`'s bits.
- **The host's model follows the emulator's structure**
  (`crates/trynum/src/float_host.rs` after detrytus
  `rust/core/src/float.rs`: the quotient's and the root's precision, the
  nearest root, the bottom-of-range rule, the far-apart sum), in exact
  arithmetic: each operation forms its exact result as an integer, a
  power of three and the sign of what lies below, and rounds it once.
  The independent oracle is `tests/ternary_float.py`, exact fractions
  from the specification (below). Held to its answers on 2026-12-12:
  this host model (trynum built for the host) on all 300,000 of
  Granny's adversarial operations, in review; and the machine's float
  instructions (`tests/rfloat.rs` on detrytus) on all 152,000 lines of
  38 fresh 4,000-line runs of her generator, 15,200 of them `show`.
  A tie can only come from a
  quotient, whose truncated quotient already lies toward zero, so the
  model has no tie branch (one written first was found dead by
  disabling it).
- **Three implementations, one file.** `tests/ternary_float.py` models
  7.11 again in Python fractions, from the specification: nearest
  float, ties toward zero, the bottom-of-range exception falling out of
  "nearest" with no case of its own. Its answers to 3,925 operations
  (every class of float, the rounding edges, two encodings no operation
  makes, random operands) are `crates/trynum/tests/floats.txt`. trynum's
  host test checks every line, and `tests/test_float.py` runs the same
  lines through `tests/rfloat.rs` on detrytus (10.7 million steps) and
  checks the file is still what the model gives. All three agreed on
  first contact; the model also gives the words detrytus's own tests
  worked out by hand (½, 2.7, √2, the `fma` residue).
- **Each case earns its place by a broken model.** Disabling the
  bottom-of-range exception fails 14 lines and three unit tests;
  rounding a square root from the floor of its 27-trit root instead of
  the nearest failed nothing until a search found three roots whose
  dropped trits are all `+` with more than half left over, now cases.
  ½ itself is not the exception: 0.+++… truncates straight to E = −1's
  largest. The exception's cases are sums 4/9, 1/3 (a tie) and 2/9 of
  a place under 0.5's E = 0 bottom, and the overflow edge, one place
  over the largest float, which ties and stays finite.
- **The instructions are used**: `tests/test_float.py` finds each of the
  16 in rfloat's translation, so the guest cannot be running the host's
  model.

### 2026-12-12 · A Float in decimal: the shortest that reads back (#263)

`rsqrt` printed its `f64` roots with `{}`, the shortest decimal that
reads back as the same float; the owner chose the same for `Float`
(over a fixed number of digits), so a program prints one with `say!`
as it prints a `Word`.

- **What it writes:** the fewest significant digits that round back,
  under 7.11's nearest, to the same float; of those, the nearest to it,
  and on an exact tie the one toward zero, as the format's own ties go.
  Positional with no exponent and no `.0` on a whole number, as Rust's
  `{}`; `NaN`, `inf`, `-inf`. The smallest subnormal is "0." and 182
  zeros and a 2, so a line can take 187 bytes; `LINE_MAX` is 512.
- **How:** Burger and Dybvig's free-format digit generation
  (`crates/trynum/src/decimal.rs`), exact over a bignum of 44 16-bit
  limbs, enough for the 10^186 it needs. The interval of reals that
  round to a float is lopsided in two places, which the algorithm takes
  as two small integers: at the bottom of an exponent's range (the float
  below is 2/3 of a place down) and at `M_MAX` (the float above is two
  places up). Its low end, toward zero, rounds to the float below and is
  excluded; its high end rounds to the float and is included. A
  significand is a `Word` and a place an `i32` there, since an `i64`
  multiplication or division is a helper call on detrytus.
- **Checked against brute force:** `tests/ternary_float.py`'s `shortest`
  tries the nearest two multiples of each power of ten from the top,
  rounding each back with the model, an algorithm unlike the Rust one.
  808 floats (every class, powers of 3 and 10 across the range, both
  lopsided significands at 34 exponents, square roots, random ones)
  agree on the host and on detrytus (45.1 million steps for them all).
  Every answer, parsed, rounds back to its float in the model.
- **Which rules the cases pin:** breaking either lopsided end fails 6
  and 11 lines, and leaving an unnormalised encoding unnormalised 1.
  Choosing the upper of two decimals on a tie failed nothing until a
  search found floats exactly half way between two shortest decimals
  (47,071,589,535 between ...530 and ...540), now six cases. Whether an
  end is in or out of the interval cannot be seen: an end is
  `X · 3^(q−1)/2` with `X` odd or without a factor 5, so no decimal of
  the digits in question lands on one (the search that found the ties
  found none), and flipping either inclusion changes no answer.

### 2026-12-12 · rmandel draws in ternary floats (#263)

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

### 2026-12-12 · rsqrt in ternary floats, printed shortest (#263)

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

### 2026-12-12 · The kernel no longer keeps a coprocessor bank (#263)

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
  out of the source, but not out of what `core` brings in: see the next
  entries, where the translator refuses them.

### 2026-12-12 · A signal frame says the trap behind it (#263)

The frame a caught signal pushes (docs/kernel.md, Signals) gains two
words where the coprocessor's bank was: `SF_CAUSE` and `SF_TVAL`. For a
fault that is a signal (SIGFPE now; SIGSEGV or SIGILL later) they are
the trap's `stcause` and `stval`, which `signal::fault` reads from the
CSRs (`word::trap`), not from `rk_fault`'s arguments: an `i64` from
assembly would arrive as two limbs, and an instruction word does not fit
the `i32`. For a signal sent they are 0 and 0. trystd's `signal::trap()`
gives them to a Rust handler as `Option<Trap>`, `None` for a signal sent
and outside a handler, without changing `Handler::Catch(fn(i32))` (#223
owns that type): `run` records each thread's frame by thread number
while its handler runs, a nested handler's standing for the outer's.

- **The console's fault line names `tval` per cause.** detrytus isa.md
  8.5 lists causes, not what `tval` holds; the rest of isa.md and the
  emulator at a633d02 say: the instruction word for cause 1 (0 for a
  privileged instruction, privileged.rs) and cause 10 (7.1), and an
  address for 2, 3, 6, 7, 8 (9.6), 5 and 9 (the `brk` or the stepped
  instruction's `pc`, hart.rs). So causes 1 and 10 say
  `instruction <tval>`, the rest `at address <tval>` as before.
- **Tests, red before the kernel side:** the caught SIGFPE frame holds
  cause 10 and the word at `SF_PC`; a SIGUSR1 sent holds 0 and 0; the
  fault line for a division names the `div`'s word, which the child
  sends first; and a Rust handler's `trap()` matches the line for the
  same division left uncaught. The tests that matched "cause 10 " in the
  line now parse it (`tests/kernel.py`, `faults`).
- **Kernel code:** 43,862 to 43,961 trytes (+99); each frame is 6
  trytes longer than after the removal, 18 shorter than before it.

### 2026-12-12 · Every Rust build refuses the binary coprocessor (#263)

Review found a program the subset checker passes that still used binary
floats: `tests/refused/rsecs.rs` has no `f32`, `f64` or float literal, but
`Duration::as_secs_f64` is `f64` arithmetic in `core`, inlined into
`main`. With page −15 unmapped it built and then faulted (cause 8, a
store to −295,254, the coprocessor's operand A). Eelco chose the
long-lived fix over a wider source rule: detrytus gained `ll
--no-binary-float` (detrytus 358a35f, on a branch until it merges),
and tools/fs.py, tools/kernel.py and tools/server.py pass it, as does
`translated` in tests/test_trynum.py.

- **The subset rule is the guide, the option the guarantee.** The rule
  tells a writer what to use instead (`Float`); the translator refuses
  whatever code would reach the device, wherever it came from, naming
  the function and the IR line. `tests/test_float.py` builds `rsecs`
  and parses the refusal: `@main`, `uitofp ... to double` (red with
  the option left out: it built).
- **The kernel and the servers too:** neither may touch the device, and
  both build clean with the option (the full suite).
- **`tests/refused/`, not `tests/`:** the suite's prebuild builds every
  `tests/*.rs` before the workers start, and one that does not build
  stops the run. rsecs sits a directory down, out of that glob; the
  subset checker's guest pattern (`tests/[^/]+\.rs`) no longer covers
  it, which loses nothing, since it passes the subset by design.
- **detrytus.rev** stays at a633d02 until the detrytus pull request
  merges; the pin moves then, as its own commit. Until it does, a build
  with the pinned detrytus fails on the unknown option.


### 2026-12-12 · fs_slot_del by binary search, shi for a power of 3 (#265)

Profiling for detrytus#107 found two asm patterns that cost steps no new
instruction was needed for. Eelco chose the long-lived fix for both.

**fs_slot_del** found its slot by walking the sorted array from its first
entry. It now takes the first entry at or after `pos` by lo/hi halving and
checks it is `pos`; the shift of the entries after it is as before, and a
`pos` no slot has still leaves the record `SL_NONE`. `fs_slot_search`
is not reused: it compares a key read out of the leaf, and here the
position is what is compared, so sharing would put a key walk in a loop
that has the answer in its argument. The shape (lo, hi, a middle by
`div`) is the same. `fs_slot_add` and `fs_slot_resize` scan from the end
where the scan is the shift, and stay. Deleting the last of 1,000 slots:
5,020 steps before, 110 after; the middle, 5,519 before, 3,096 after. The
first of 1,000 went from 6,019 to 6,104: it is all shift, which a binary
search cannot save, and the search costs 85 steps that the scan, finding
it at once, did not.

**Every `li rN, 3^k` and `mul` is a `shi`.** 43 sites in the kernel, init,
the servers and `lib/rust-start.s`, hot or not (the issue's "hot asm
only" would have left the next writer a rule with exceptions). `shi rd,
x, k` is `wrap(x * 3^k)` and `mul` gives the low word of the product, so
a product past a word comes out the same:
`tests/test_shi_not_mul.py` runs both on the machine for 18 values (the
largest and smallest word among them) and k = 1 to 9.

- **A constant that is a power of 3 by name** gets an `.assert` beside the
  shift: `PAGE` (3^9, `log_init`, `nt_main`), `NPROC` (3^5, `resume`),
  `PP_SIZE` (3^6, `pp_serve`, `pp_put`), so a change to it cannot leave a
  shift behind.
- **Not powers of 3, left as `mul`:** `3 * FS_SLOT_STRIDE` (1,104), init's
  `ROW` (12), the 4 and 2^32 in `lib/rust-start.s`, 65,536 in `ip_order.s`,
  256 in `ip_tgetn`.
- **Where the `li` was live**, one site: `lib/rust-start.s` loads 3 for a
  `div` and then multiplies by it. The `div` stays on its `li` and the
  `mul` is a `shi`. Everywhere else the register is overwritten before it
  is read again (by the `mul`'s own result, or a `la`/`lw`/`csrr` after it).
- **The guard reads the assembler's listing**, not the source, so a named
  constant is resolved to the number it is, and finds a `li` several
  instructions above its `mul`, which an adjacent-line scan misses (of
  the 43 sites one has an instruction between, the `div` of
  `lib/rust-start.s`, and it also leaves out the products by a constant
  that is not a power of 3). It assembles `shell.s`, `demo.s`,
  `tests/crash.s` and each `lib/*.s` in a copy whose lines carry
  `#file:line` (and `@gen` for the translator's files, which are not ours
  to write and are skipped), so a failure names the line. A new `.s` that
  none of them reaches fails a test of its own. A basic block ends at any
  branch target or jump; programs load at one run address from different
  places, so a target is a pair of section and address.

Measured on one hart, a build per state, seeds 1958 to 1960 with three
clocks (`--ram-pages 6561`; the benchmark is `make benchmark`; httpd is a
300,000-byte file fetched over the loopback link):

| steps | origin/main | del by search | and shi |
|---|---|---|---|
| boot (`exit`) | 932,866 | 932,866 | 928,435 (-0.48%) |
| `make benchmark` | 166,061,447 | 164,633,411 (-0.86%) | 163,425,123 (-1.59%) |
| httpd, 300 KB | 17,102,625 | 16,900,420 (-1.18%) | 16,772,910 (-1.94%) |

The spread across the seeds and clocks was none for boot and the
benchmark (the same count under every seed and clock tried, so no sign
here of the window-order noise of #261), and for httpd at most 15,125
steps (0.09%), under each change.

**What the translator does about it** (measured, not changed; detrytus is
not ours to change here). The Rust the translator emits multiplies by a
constant power of 3 as `li` and `mul` too: 170 of the 1,021 `mul`s in
`kernel/trykern.s` (98), `servers/fsd/fsd-rust.s` (67) and
`servers/ipd/ipd-rust.s` (5), and 100 of 11,439 in the 64 programs of
`bin/` and `sbin/` (477,815 instructions, 0.02% of them). Dynamically,
after this change, the pattern left is the translator's alone: in a
traced boot 4,680 of 927,501 steps (0.50%) are a `mul` by a register
holding a power of 3; in a traced benchmark 482,930 of 163,417,220
(0.30%), 423,719 of them with the `li` within four instructions before
it (0.26%). Before this change it was 9,114 (0.98%) and 1,703,576
(1.03%): those `mul`s fell by 4,434 in boot and 1,220,646 in the
benchmark. Boot saved 4,431 steps, not 4,434: `lib/rust-start.s`'s
`_start` keeps its `li` for the `div`, so its `mul` becomes a `shi` with
no step saved, once per process start (3 in boot). The benchmark's
1,208,288 also comes from runs other than the traced ones. A translator
that emits `shi` for `mul x, 3^k` would save about the 0.26% of the
benchmark that is left (found by a trace through awk, whose dataflow
ignores a constant that came in through memory).

### 2026-12-12 · What trynum gains for the fsd and ipd migrations (#222, PR 1)

#222 moves fsd and ipd onto trynum. Its survey (PR 1 of 3) listed what the
crate lacked; this change adds exactly that, with no consumer but the
tests. PR 2 migrates fsd and PR 3 ipd.

- **Word and B32 in both directions.** `From<B32> for Word` (exact: 2^32
  is far inside a word) and `B32::from_word -> Option<B32>`, which is
  `None` for a word that is negative or past `u32::MAX`, as `Word::to_u32`
  is, so a client's out-of-range address or mode is an error to answer.
  `B32::wrapping_from_word` is the second form, the value modulo 2^32, for
  a counter that is binary by definition (a sequence number seeded from the
  clock); on detrytus it is one `rem` by 2^32, a compare and, for a
  negative remainder, an `add` of 2^32: 19 instructions in all with the
  joins and the cast, no call, not the 64-bit remainder
  `Word::wrapping_new` calls. (It used `rem_euclid` first, which added a
  run-time `abs` of the constant: 2 instructions more on the negative
  path.) Both exist because the survey found both uses; neither is a
  default for the other, and the checked form is the one to reach for.
- **B32 and B64 shifts take a `usize`** (they took a `u32`), as `bit`
  already does. Every caller passed a literal, so none changed; the count
  past the width still gives 0, and for a count known only at run time
  that needs detrytus#151 (pin da5c615): before it, a `shl` past 32
  divided by zero and trapped. Rotates keep their `u32`, as core's do.
- **`Word::abs` and `Word::rem_euclid`**, with `wrapping_div`'s rules:
  nothing overflows (the range is symmetric, `MIN.abs()` is `MAX`), and a
  zero divisor traps on detrytus and panics on the host.
- **`Neg for Word` is `#[inline(always)]`.** Measured on the fsd
  translation at 0bc6964, `<Word as Neg>::neg` was called 3 times (2 from
  `Server::enter`, 1 from `Server::stat`); with the attribute, none. No
  other trynum-owned function is called out of line from fsd; what is left
  is core's generics over `Word` (`Range::contains`, `&Word`'s `le` and
  `lt`, `[Word]::contains`, `array::IntoIter<Tryte, 3>::next`), which
  trynum cannot mark. `abs` and `From<B32>` are always inline too, by the
  same reason (one or two instructions).
- **`Tryte::from_i32_unchecked`** (`unsafe`, the twin of
  `Word::from_i64_unchecked`; #220 deferred it): for the three trytes of a
  `tex`, where nine trits are in range by construction. Debug builds
  assert the range.
- **Checked by the translation**, in `tests/test_trynum.py`: each new
  operation, in a function of its own in `tests/rtrynum.rs`, reaches no
  call (no trynum function, no `wrapping_new`, no `ll$` helper), and the
  unchecked tryte has no branch where `Tryte::new` has one.

### 2026-12-12 · fsd on trynum's Word (#222, PR 2)

PR 2 of 3 moves the file server onto trynum, with the additions PR 1
made; ipd is PR 3. fsd's three files are at 0 `int-binary` and 0
`unsafe-no-safety` (from 167 and 16), and the baseline has no fsd entry.

- **Word from the call to the store.** Calls go through `trysys::call`
  over `&[Word]`; the call's words, positions, ids and errors are
  `Word`, and the store's edge converts nothing. The asm leaves
  (`fs_find.s`, `fs_sum.s`, `fs_copy.s`) are declared over `usize`,
  `Word` and `B32` and are unchanged. An address or an index is a
  `usize`: the compiler folds and hoists `usize` arithmetic, where
  `Word`'s builtins are opaque calls it cannot move out of a loop over a
  block's words. A caller's address moved by an offset wraps, as the
  machine's add does, to one the kernel refuses with E_FAULT.
- **Modes are `B32` at the inode's edge.** `bits`, `any` and `without`
  in `servers/fsd/src/lib.rs`. A word no `B32` holds (negative, or past
  32 bits, which only damage on the disk makes) has no bits: `without`
  leaves it as it is, and `may` grants no one but root anything. Root
  keeps what it has with no execute bit set: read and write, and search
  on a directory, through `may`'s `is_dir` test. The old code took the
  low 32 bits; no valid mode differs.
- **A counter that is not a number on the disk is a `usize`.** The
  windows' LRU clock as a `Word` sent `touch` out of line and raised the
  boot by 6% (measured); as a `usize`, as the `u32` it was, it costs what
  it did. The residency numbers stay `Word`, as `fs_find.s` compares them.
- **`sys::tryte` is unchecked twice**, `Tryte::from_i32_unchecked` of
  `to_i32().unwrap_unchecked()`: nine trits of `tex` fit by construction,
  and the checked form stays in the code because `tex` is opaque. A trace
  of 200 lookups, split by fsd's listing, put +75,361 steps in
  `sys::trytes` with the check, which doubled it.
- **No out-of-line core or trynum call over `Word`, no `Neg` call and no
  `ll$` division helper**, held by `tests/test_fsd_calls.py` on fsd's
  translation. `[Word]::contains` and `Range::contains` over words stayed
  calls, so fsd and tryfs spell them as loops and comparisons; spawn's
  block count divides words, one instruction, where two `ll$sdiv64`
  calls were.
- **`Store::copy_words` with one slot is a move.** fsd's `copy_words` used
  `copy_nonoverlapping` when both slots were one window and the ranges
  could overlap: undefined behaviour to Rust, though `fs_copy.s` copies
  through a temporary, so detrytus gave the right trytes and no test could
  see it there. It is `ptr::copy` now, and tryfs's default says the same
  case is a move (a tryfs test, seen red with the forward copy). On the
  host, rustc's debug precondition check aborts the old form.
- **Figures**, matched builds, seeds 1958, 2 and 3 identical: boot
  928,410 to 905,915 steps (-2.4%); `make benchmark` 163,425,096 to
  162,839,209 (-0.4%); `make fsbench` create 156,042,603 to 155,010,182
  (-0.7%), ls 152,997,887 to 149,106,594 (-2.5%), lookups 28,637,403 to
  28,203,834 (-1.5%); fsd 77,361 to 75,687 trytes, 12,886 short of a
  sixth page.
- **Word arithmetic on a disk value stops before it wraps.** As
  `i64`s, a sum or bound of two words could not leave the range; as
  words it wraps. Granny's review found `read` taking `size - pos` with
  a damaged size of `Word::MIN`: the count wrapped large, and `read_at`,
  which trusts its caller to stop at the size, handed over the rest of
  the leaf, another file's text. A read at or past the size now reads
  nothing before any subtraction. A sweep of every `Word` add, subtract
  and multiply in fsd found three more on disk values, each now bounded:
  lseek's offset bound from a negative end, stat's sum of extent lengths
  (E_IO past the disk's blocks) and statfs's inode count (saturating).
  The sweep missed one that a guard sat before but did not make
  wrap-free: spawn's block count, `(rest + PAGE - 1) / PAGE`, after a
  check that the header's size fits the file's. For a size near
  `Word::MAX` the sum wrapped, a slice panicked and fsd exited; it is
  `(rest - 1) / PAGE + 1` now (Granny's re-review). A second sweep for
  that pattern, a constant added after a one-sided bound, found no other.
  Stat's bound cannot be reached on a disk only fsd writes after mount:
  the mount refuses a malformed extent, one off the disk, or a block
  used twice, so a mounted file's lengths sum to no more than the disk
  has. A disk rewritten after mount is another matter (diskd takes
  writes from any caller, and a leaf's linear sum can be kept while
  `EX_LEN` changes), so the bound stays, and a test holds the mount's
  refusal of a malformed extent. `tests/test_files_damaged_size.py` writes
  the damage with sound sums, through the host tool's `size` and
  `extent-len` commands and a rewritten superblock.
- **readdir at `Word::MAX` is a new refusal.** A listing whose position
  is `Word::MAX` answers E_INVAL and gives no entry. The i64 code gave
  the entry and kept a position past a word, which a later lseek then
  refused; the `Word` code wrapped it to `Word::MIN`. This is neither:
  a call that worked before now fails, which only an lseek to the
  largest word can reach.
- **`make fsbench`** is #201's workloads, which #220 measured outside the
  tree: 2,000 creates, an `ls` of 2,000 names and 1,000 lookups, net of a
  boot, one hart, fixed seed and clock, no JIT (`tools/fsbench.py`).

### 2026-12-12 · ipd on trynum's Word, B32 and usize (#222, PR 3)

PR 3 of 3 moves the IP server onto trynum, as PR 2 moved fsd. ipd's
eight files are at 0 `int-binary` and 0 `unsafe-no-safety` (from 344 and
15), and the baseline has no ipd entry.

- **The binary/ternary line.** What a frame field holds, or what wraps
  modulo 2^32 or 2^16, is `B32`: addresses, ports, sequence and
  acknowledgement numbers (added and subtracted modulo 2^32 on `B32`),
  the identification, Ethernet halves, checksums. One-octet fields
  (flags, protocol, TTL, ICMP type, option kinds) are `u8`. A length, a
  window, an MSS or an offset once read is a `usize`. What a client or
  the kernel gives is a `Word`, converted once with `B32::from_word` or
  `to_usize`, None being the E_INVAL the old range checks gave. The
  survey's ambiguous cases went by that rule, with three choices: the
  RTO state (`rto`, `srtt`, `rttvar`, `rt_sent`) and every time are
  `Word`, as clock values; the UDP slot numbers and the held count are
  `usize` counters, which wrap after 2^32 as the `u32` did; and the MAC
  halves from NT_ADDRESS take `B32::wrapping_from_word`, the low 32 bits
  as before, rather than a new refusal at startup.
- **The leaves are declared over `usize`, `B32` and `Word`** (`ip_sum`,
  `ip_ngetn`, `ip_nputn`, `ip_tgetn`, `ip_tputn`, `ip_tcopy`, `csrr`,
  `lw`) and are unchanged; rustc gives them the same IR. `csrr`'s CSR
  number is the literal at its two calls.
- **SAFETY that holds on its own.** Every `Frame` access checks the page
  it is in (`get` and `put` at one octet, `get_n`, `put_n`, `tget_n`,
  `tput_n` and `sum` at their length), so no access trusts a caller's
  offset; what comes off the wire is still read only at offsets its
  length was checked to hold, so the checks never change an answer. A
  `Piece` of a frame or of a connection's rings is made only in
  frame.rs, inside its window or ring (`Ring` is made only from room the
  heap gave), so the one copy, `frame::copy` through `ip_tcopy`, is
  sound for any pieces. The windows are made before any frame is
  touched, or ipd has ended.
- **`Frame::copy` moves as through a temporary.** It used
  `copy_nonoverlapping` between two frames that may be one: undefined
  behaviour, though the kernel's memcpy is `tmove`, which copies through
  a temporary, and no caller passes one frame twice, so the machine gave
  the right octets and no test could see it there. It goes through
  `frame::copy` and `ip_tcopy` now (tests/test_ipd_copy.py holds
  `ip_tcopy` over itself). On the host, rustc's debug precondition check
  aborts the old form ("ptr::copy_nonoverlapping requires ... the
  specified memory ranges do not overlap", exit 134).
- **No out-of-line call over trynum, no `ll$` division and no indirect
  call**, held by `tests/test_ipd_calls.py` (seen red on 3948e9d with
  `ll$sdiv64` in `Server::serve` and `ll$srem64` in `take_buffers`).
  The RTO smoothing divides words; the heap's word alignment is a
  `usize` remainder. Range `contains`, `Ord::clamp` and `Time`'s derived
  order were calls at opt-level z and are spelled out;
  `B32::wrapping_from_word` is `#[inline(always)]`. What remains: the
  leaves, trysys's `call`, `more` and `exit`, `abort`, memcpy, memset,
  and ipd's own functions.
- **The wire test** (`tests/test_ipd_wire.py`, `tests/ipd_wire.txt`)
  holds every frame ipd sends to `tests/tcp_peer.py`'s peer in one
  script: ARP both ways, the program's own UDP send ("listening", which
  waits on the ARP), an ICMP echo, the UDP echo service, a connection
  the peer makes to the program's listener (it receives "hello", five
  octets, and sends "world!", six, then both close), the program's
  IP_PING of the peer, an IP_CONNECT to the peer (ipd's SYN with its
  window-scale offer, and its ACK of the peer's SYN+ACK), and a reset
  for a segment no connection takes. It checks every IP, ICMP, UDP and
  TCP checksum in Python, makes sequence numbers relative to each
  connection's ISN and drops retransmissions. The expectation was
  written on 3948e9d and this branch matches it, one and three harts.
  The outgoing half came from review: dropping the window-scale offer
  from an outgoing SYN survived the first version and all of
  `tests/test_ip.py`, and fails this one.
- **Hostile frames** (`tests/test_ipd_hostile_frames.py`, from review):
  malformed TCP options, data offsets past the segment, IP header and
  total lengths at and past their edges, UDP lengths around the
  datagram's, a short ICMP message, a bare Ethernet header, a short ARP
  message and a whole-frame segment for no connection; ipd then still
  answers an ICMP echo and the UDP echo service, and the program's
  receive gets the last datagram. The battery is paced and each echo is
  asked up to five times, as the link can drop a frame in a burst.
  Passes on 3948e9d and on this branch.
- **Wrap sweep.** Every `+`, `-` and `*` on a value from a frame or a
  client, checked against the old code:
  IHL (at most 60, checked at least 20) and the total length (at least
  the IHL, at most the frame past Ethernet, so `total - ihl` cannot
  wrap); the UDP length (at least 8, at most the IP payload and
  `DATAGRAM_MAX`); the TCP data offset (at most 60, at most the
  segment, so the data length cannot wrap); option parsing (stops at a
  length below 2, steps of at most 255, reads past the header stay in
  the window); the MSS (an option of 0 is ignored, others capped at
  `MSS`); the window (a 16-bit field shifted by at most 14, below 2^30);
  acknowledgements and retransmitted data (`ack - una` above the flight
  is ignored, data already taken is dropped by `again < len`); refuse's
  length plus SYN and FIN; the admission check, now `free + (limit - n)
  <= reserved` rather than a subtraction from `reserved`; a client's
  read and write counts (over `usize` they are more than any ring
  holds); a client buffer plus a piece's offset (wraps past a word to an
  address the kernel refuses with E_FAULT, as before); deadlines
  (`Time::later` carries a wrapped low word into the high word, exact
  for any word of ticks). Three were found:
  - IP_LISTEN's limit: the low 32 bits were taken, so 2^32 + 1 listened
    with 1, and the limit was added to the others' before the compare,
    so 2^32 - 1 beside a limit of 4 wrapped to 3 and was taken. Fixed:
    a limit past a `usize` is past the room, and it is compared with
    what the others leave, never added. `test_a_listen_limit_past_32_
    bits_is_refused` was red, `[0, 0, 0, 0, 0]`, before the fix.
  - The RTO smoothing on words: `7 * srtt + r` leaves a word for a
    round trip past an eighth of the largest word (about 5.5 days of
    microsecond ticks), where the i64 did not. The sample is taken as 0
    to `RTTMAX` (that eighth); the RTO, clamped to `RTOMAX`, is the
    same. No test: a peer would have to hold a timed segment for days.
  - A ping's round trip past half of 3^27 ticks (44 days) is now the
    machine's wrapped difference, where the old code gave a value past
    a word. Not reachable in a test either.
  No panic is new: 3948e9d and this branch each have 12 `abort` sites,
  all index checks against `NP`, `NTCP`, `SLOTS` or `ARPS`, matching
  one for one. They sit in six functions here against five there only
  because `ipd_main` now inlines `Server::serve` and `tcp::serve` is
  out of line.
- **Spills in `Server::serve`.** On these types the httpd fetch rose
  0.6%: a trace of ipd's own instructions (the pc and its text, matched
  against the listing's ipd section, as programs from the disk share
  its addresses) put it in `tcp::serve`'s per-entry loops, inlined into
  `Server::serve`, whose counters the translator kept on the stack.
  `tcp::serve` is `#[inline(never)]` now.
- **Figures**, matched builds, seeds 1958, 2 and 3 identical: boot
  906,016 to 905,329 steps (-0.08%); `make benchmark` 162,675,583 to
  162,696,091 (+0.01%; it does not use the network); the 300 KB httpd
  fetch over loopback (#265's) 16,418,984 to 16,338,529 (-0.5%); ipd
  19,488 to 19,602 trytes of its two pages' 29,524, 9,922 spare.

### 2026-12-13 · The roadmap moves to Tryst

The owner wants a language of the project's own instead of a compiler
for a subset of Rust: Tryst, ternary-first, with roughly Rust's features
and safety, compiled straight to detrytus. Its design, its specification
and its first stage live in detrytus (`docs/tryst.md`; detrytus #163,
#168, #169, #170, and detrytus CONTEXT "Tryst, a native ternary-first
language"). `docs/roadmap.md` follows:

- **Why not the Rust subset compiler.** It kept Rust's binary shape:
  `i64` limbs, `u8` strings and `usize` fences, which the trynum
  migration (#210) spends its effort keeping faithful, and which a
  compiler for the subset would have had to carry too. Tryst makes
  `Word`, `Tryte` and `Trit` primitive and leaves binary types to
  libraries.
- **Safety moves into the compiler.** Host rustc cannot read Tryst, so
  "rustc checks in CI" no longer covers ported code. Tryst checks types,
  exhaustiveness, initialisation, moves and exclusivity itself. Stored
  references are gone (parameters are borrowed, `inout` or `sink`;
  borrows end with their block), so there are no lifetimes and the
  checker stays small enough to self-host. The roadmap's open question
  on a borrow checker is answered by it.
- **Milestone 4 follows Tryst's stages:** core language (done), generics
  and traits, closures and the heap, kernel features, then the compiler
  in itself and in the guest. Each stage is proven by porting real
  trylobite code, and crates move as their stage lands.
- **What does not change.** Rust stays until each crate moves, held to
  `docs/rust-subset.md` and checked by host rustc. The trynum migration
  (#223, #224) continues, since ternary-shaped Rust is what porting
  needs. Trice keeps the speed leaves until Tryst can take them, and the
  servers in assembly still move to Rust first (#226). (Superseded
  2026-12-23, see "The assembly servers go straight to Tryst".)

### 2026-12-13 · Only the file server may use the disk (#275)

diskd served `DK_READ` and `DK_WRITE` to any caller that looked up
`disk`, so any user could read every file's blocks, whatever their
modes, and rewrite inodes, extents and superblocks (a leaf's sum is
linear, so a careful writer kept the parent's recorded sum valid).

- **A descriptor, not a pid check.** The disk server serves only
  descriptor calls (`IO_READ`, `IO_WRITE`) on its one handle, and gives
  the descriptor (`DK_OPEN`) only to its parent, init. A descriptor
  cannot be forged (`call` refuses `IO_` operations), so the kernel
  enforces the rule; it is the capability shape descriptors already
  have (2026-11-22, Files in the kernel's descriptors). Chosen over
  diskd being told its client's pid by init, which a restart of the
  file server would race, and over a new kernel call limiting who may
  call a registered server, which would add kernel state for what
  descriptors already do. Plain calls, and `DK_OPEN` from any process
  but the parent, are `E_PERM`. `DISK_PROTOCOL` moves to 2.
- **Init brokers it.** Init opens it each time the disk server
  registers (a server that ends takes its handles), keeps it as
  `DISK_FD` (`NDESC - 1`, clear of the low descriptors programs use)
  marked `FD_NOINHERIT`, and clears the mark only around the spawn of
  the file server. A restart of the file server alone inherits the same
  descriptor; a restart of the disk server restarts the file server
  after it, which init already did. The file server no longer looks up
  `disk`; init checked the protocol when the disk server registered.
- **fsck reads through the file server.** `sbin/fsck` read the disk
  itself through diskd. It now calls `FS_BLOCK(block, buffer)`, root
  only, which reads the block from the disk into a heap page of the
  file server's (taken at the first call, so a machine that never runs
  fsck pays nothing) and copies it out. Not from the server's windows:
  a dirty window, a superblock above all, is ahead of the disk, and
  fsck's check of the commit before and after relies on reading what is
  committed. A new operation, so `FS_PROTOCOL` stays (adding one does
  not move it). Chosen over a read-only descriptor for root, which
  would leave every root process raw read access.
- **The other device servers.** The console server serves everyone by
  design: there is one console, its readers are gated by the foreground
  and `SIGTTIN`, and its handle is a terminal, not a store under
  another server's permissions. The network server has the same hole
  as the disk had (any process can send and read raw frames, under
  ipd's back); it has its own issue, to fix the same way, with ipd
  inheriting the descriptor.
- **Tests.** `tests/kernel.py`'s builds with files open the disk in
  program 0 (`OPEN_DISK`), spawn the file server, then close it, so a
  test still starts with no descriptors; disk-server tests open it in
  program 0 and call it with `disk_io`.

### 2026-12-13 · Only the IP server may use the network (#281)

netd served `NT_SEND`, `NT_RECEIVE` and `NT_LISTEN` to any caller that
looked up `net`, so any user could put frames on the wire in the IP
server's name (ARP, segments into its connections), read its traffic,
or take its frame notices by listening. #275 closed the same hole on the
disk; this applies the same rule.

- **The disk's shape.** netd serves frames only on its one descriptor,
  which `NT_OPEN` gives only to its parent, init; init keeps it as
  `NET_FD` (`NDESC - 2`) marked `FD_NOINHERIT` and clears the mark only
  around the IP server's spawn. `init_opendisk` became `init_opendev`,
  for either device. Any other plain call, and `NT_OPEN` from another
  process, is `E_PERM`. `NET_PROTOCOL` moves to 3.
- **`NT_ADDRESS` stays a plain call anyone may make.** The interface's
  address is no secret (trystd's `mac_address` reads it), and keeping it
  plain spares the tools a descriptor.
- **Listening is a new generic descriptor operation, `IO_LISTEN` (−8),**
  and `IO_FIRST` moves to −8, as `IO_SHUTDOWN` and `IO_TIMEOUT` moved
  it. A descriptor call can only carry an `IO_` operation, and listening
  had to come through the descriptor or anyone could take the IP
  server's notices. Its meaning is general (tell me when a read would
  not wait), so another server may take it later; every server already
  answers an `IO_` operation it does not take with `E_INVAL`. Chosen
  over overloading `IO_READ` (a size of 0 meaning listen), which would
  hide a second operation in an argument. Send and receive are
  `IO_WRITE` and `IO_READ`, so `write` on `NET_FD` sends a frame.
- **ipd** keeps its lookup of `net`, for `NT_ADDRESS`, the protocol
  check, and to know whose `NOTE_SIGNAL` and `NOTE_ENDED` are the
  network's; frames go through `NET_FD`.
- **Tests.** Builds with the IP server open the network in program 0
  (`OPEN_NET`), spawn ipd, then close it; `tests/test_net.py`'s runs open
  it in program 0 and send their calls on it.

### 2026-12-13 · httpd logs X-Forwarded-For (#274)

Behind a reverse proxy, or the emulator's NAT, every request's FROM is
the proxy's or the gateway's, so the access log could not tell visitors
apart. Proxies pass the client on in `X-Forwarded-For`, which NAT leaves
alone; httpd dropped it.

- **`fwd=FWD` after `host=HOST`,** the line's last field, so the
  Combined Log Format prefix, and a parser that stops at `host=`, are
  unchanged. `-` without the header; escaped as `host=` is (printable
  ASCII as itself, `"`, `\` and anything else as `\xHH`, spaces as
  `\x20`, since it is not quoted), so `fwd=(\S+)` reads it whole.
- **Recorded, not trusted.** FROM stays the socket's address. Any client
  can send the header, and only the operator knows which proxy is
  honest, so httpd logs the value whole, multi-hop lists included, and
  leaves which hops to believe to the reader. No trusted-proxy setting
  until someone needs one.
- **Every `X-Forwarded-For` line, joined with `, `,** unlike `Referer`
  and `User-Agent`, where the first one is kept: HTTP reads several lines
  of a list header as one list, and a proxy may add a line of its own
  rather than append, so keeping the first would drop hops.
  `Request::forwarded_for` is a `Vec` of the lines, in order.
- **Not `Forwarded` (RFC 7239).** Add it the same way if a proxy that
  sends only that one turns up.

### 2026-12-13 · Orphaned groups read E_IO (#180)

A background reader whose process group is orphaned was sent `SIGTTIN`
and, keeping the default action, stopped for good: nobody was left to
send `SIGCONT`. Unix answers such a read `EIO` and sends nothing; consd
now does the same.

- **Orphaned, without sessions.** POSIX: no member has a parent in a
  different group of the same session. trylobite has no sessions, so
  any living parent outside the group counts. A parent that ended
  counts for nothing: `bury` leaves its children `NO_PARENT` and does
  not hand them to init, so a group whose outside parents have all
  ended is orphaned. Init's group is, by this rule, but consd never
  judges init's group's reads.
- **A call of its own, `orphaned(pgrp)` (68),** not a word of `proc`'s.
  It was first a `PI_ORPHAN` word, but working it out scans the process
  table, and `proc` is called for every process by `ps` and `top`
  (quadratic), and in tight loops by tests that time a race to the tick:
  `test_busy_signals` went `LATE` on three harts. Now only consd pays,
  on a background read. Worked out when asked, not kept up to date in
  each record. `E_NOPROC` for an empty group, `E_INVAL` out of range.
  Its entry in `CALLS` is a closure over `done`, so that no new
  `-> i32` adds to the `int-binary` baseline (docs/rust-subset.md).
- **Decided before sending, like the rest.** Asked at the read, the
  answer can go stale before the reply (a parent ending just after), as
  `PI_SIGIGN` can; the kernel's own rule still catches that case, since
  a stopped process that loses its parent is sent `SIGHUP` and
  `SIGCONT` (`jobs::orphaned`).

**Tests.** `test_orphaned_refuses_a_group_out_of_range_and_names_an_empty_one`, and
`test_a_background_reader_in_an_orphaned_group_gets_e_io_and_is_not_stopped`,
on one hart and three: `orphaned` says 0 while the reader's parent
lives and 1 after, and the read is answered `E_IO` with the reader
running on. Before the consd change the reader stopped and the machine
deadlocked.

### 2026-12-14 · httpd reads a file's first piece before its head (#233)

Short of memory, httpd answered `200 OK` with a `Content-Length`, then
closed the connection without a byte of body. The cause, measured at
158 RAM pages past `P_PROG0` with `workers=1`: the file opened, but
fsd's first read needed a page for a block window, and `SYS_WINDOW`
had none (`E_NOMEM`). The head had gone out before that read.

- **The first piece goes before the head.** `answer` reads up to
  `CHUNK` bytes, then sends the head and those bytes, then streams the
  rest as before. A failure on that read is answered with a status that
  says so and logged with the path: `503 Service Unavailable` for out of
  memory (it may pass), `500` for anything else. `status_of` gives it,
  so a lookup or open out of memory is a `503` as well, where it was a
  `500`. The read costs nothing extra: it is the read `send_file` made
  first anyway.
- **A later failure cannot be a status.** The head is out; the
  connection ends short of `Content-Length`, which HTTP clients treat as
  a cut reply, and the connection's loop logs the error, as it did.
  Reading the whole file first would bound it by the heap again, which
  the streaming (2026-12-03) was for.
- **No `Retry-After`.** Nothing knows when memory frees.

**Test.** `test_httpd_answers_503_when_the_first_read_runs_out_of_memory`
ran at `SMALL_RAM_PAGES - 2`. On the old httpd it got the 200 with an
empty body. Since #305 it reads from a device whose reads all fail with
`E_NOMEM` (2026-12-15 entry).

### 2026-12-14 · CI fails a program that crosses its page (#270)

A program of `bin/` or `sbin/` that grows into a page more needs that
page of RAM in every process that runs it, and nothing caught one: the
#223 plan's stop condition was checked by a person comparing sizes by
hand before each PR, with `su` 358 trytes and `grep` 681 short of their
next pages (detrytus 011a29d).

- **The kernel's pages, not a flat page.** #270 asked for an image of at
  most 19,683 trytes, but `spawnw` already loads images past their own
  page (`sshd` takes nine), and 41 of the 64 programs of `bin/` and
  `sbin/` take more than one. What the plan stops on is a program ending
  in a later page than it did, by `mm.rs`'s rule: the first `EXEC_LOW`
  (9,843) trytes of the image share the process's own page, and each
  further 19,683 take a page more. So `tests/test_program_pages.py`
  records each program's pages past its own (`PAGES`, absent is none)
  and fails a program that takes more, naming its size and how far it
  is over.
- **The record only falls.** A program that takes fewer pages than
  recorded fails too, until `PAGES` is lowered in the same change, as
  the subset baseline is: otherwise a shrink would leave a page of slack
  for the next growth to fill unseen.
- **`MAY_CROSS`: `ssh`, `sshd`, `ssh-keygen`,** beside the reason
  (decision 11 of the #223 plan). `su` and `ntpd`, which the plan also
  let cross for a time, are back in their pages and held like the rest.
- **Test programs warn** (decision 9): `tests/*.rs` and the like are in
  `PAGES` too, and one in another page is a pytest warning, not a
  failure.
- **Built once.** The sizes come from `built`, the program cache the
  suite's first process fills, so the check builds nothing of its own.

**Test.** Seen red with `grep` grown past its page by a long string
(1,818 trytes over), with `bin/su` recorded a page too high (the
"lower PAGES" message), and with `tests/dhcpsd.rs` grown past its page
(a warning, the test green).

### 2026-12-14 · The kernel and servers take IR by crate hash (#198)

**Problem.** The kernel's and the servers' builds took each crate's
newest `*.ll` by file time. Two rustc of one release and commit
(Homebrew's and rustup's 1.100.1) share a target directory
(`toolchain.cargo_env` keys it by release and commit) but hash `core`
differently, and an up-to-date build writes no IR, so the other
toolchain's `core` could be the newer: undefined symbols, or worse.
Seen while fixing it: `detrytus ll` read a planted `core-*.ll` holding
no IR at all without complaint, beside the other modules, and made a
kernel 5,456 bytes smaller.

**Decision.** One rule for all three builds, the one the programs'
(`tools/fs.py`) already had: build with `--message-format=json`, and
take each crate's IR of the hash cargo's messages name for this build
(`toolchain.crate_hashes`, `toolchain.find_ir`, moved there from
`fs.py`). A staticlib (trykern, a server's own crate) has no hash in
the messages; it is cleaned before each build, so its IR is the one
written since the build started. The kernel's dependencies are the
crates of this build, not every `*.ll` of the directory.

**Rejected.** Keying the target directory by `rustc -vV` whole: the
same IR choice would still rest on file times within one toolchain
(a dependency's old version left beside its new one). Cleaning every
crate's IR before each build: `core` rebuilt every time.

**Test.** `tests/test_rust_work.py`: a newer `core` and `sha2` (kernel)
or a newer IR of each fsd crate beside this build's is not taken; red on
the newest-by-time rule. The kernel, fsd and ipd translations are the
same as main's but for their work directories' names.

### 2026-12-14 · httpd keeps the files it serves (#293)

**Why.** Every request httpd served went to fsd: a look-up, an open
and reads, from fsd's one thread, which httpd's workers queue on. Split
out of #234 as the change that needs nothing from detrytus's parallel
mode.

**Decision.**
- **Checked on every request.** httpd still looks the file up, and a
  kept body goes out only under the stamp it was read with: inode,
  length, mtime and ctime. Any write, chmod or chown moves the ctime,
  and a new file at the path has another inode. The times are to the
  nanosecond, so the racy-file guard git needs (a change within the
  clock's tick) is not: and with it, test disks, whose files the host
  stamps after the guest's fixed clock, would never be kept.
- **Kept only when known whole.** A file is read whole, only if the
  heap has room (`try_reserve`; else it streams as before), and kept
  only if a second look-up after the read finds the same stamp. trystd
  has no `fstat`; a change between the two look-ups moves the ctime.
- **Bounded.** `cache` (2048 KiB) in all, `cache_file` (256 KiB) a file,
  least recently used first out. The defaults hold a small site's pages
  and styles; its downloads stream as before. The heap never shrinks,
  so a full cache keeps its pages.
- **Shared.** The bookkeeping is `tryhttp::Cache`, I/O-free and tested
  on the host, behind a `Mutex`; a body is an `Arc<Vec<u8>>` so that a
  worker sends it without the lock and a dropped one lives until sent.
  That `Arc` is one more `alloc-other` in httpd, under ruling 7 (threads
  sharing ownership).

**Measured.** fsd's time per repeated request of a 56 KB page, pipelined
on one connection: 59,497 with `cache=0`, 37,522 with the cache. The
look-up that checks the stamp is most of what is left. Revalidating at
most once a second instead would save it too, at the cost of serving a
changed file for up to a second; not done, the owner's call. On the
detrytus-site disk over a forwarded port (medians of five): 8 pages one
after another 0.189 s to 0.143 s; a 1.5 MB file, over `cache_file`,
0.248 s to 0.220 s. 24 requests for `/` 8 at a time are bimodal on both
builds (rounds near 0.3 to 0.5 s or near 1.07 s, likely a dropped SYN's
retry), so no conclusion from them.

**Test.** `tests/test_httpd.py`: fsd's time per repeated request with the
cache well under `cache=0`'s (red when bodies are read whole but not
kept: 67,220); a hit, a HEAD and a 304 from memory, then an edit of the
same length and a chmod each seen on the next request (red when the
stamp is ignored); a page over `cache_file` streams. `tryhttp`'s unit
tests hold the bookkeeping (red with eviction or the stale drop broken).

### 2026-12-14 · httpd's `recheck` (after #293)

**Why.** With the cache, the look-up that checks a kept file is
unchanged was most of what fsd still did for each request. The
detrytus-site container's files change only when it is built, so on it
every such look-up finds the same file.

**Decision.** A key, `recheck`, the seconds a kept file is sent with no
look-up after the last one (0 to 86,400; 0, the default, looks every
time, as before). The cache keeps, beside each body, an instant until
which it may go out unchecked; httpd passes it in, so `tryhttp::Cache`
still reads no clock. A body is kept with the file's metadata, which is
all a reply from memory needs. A request for a path ending in `/` tries
its directory's `index.html`. Not the default: inside the window an
edit, a chmod (even one that should now refuse the file) or a removal
goes unseen, which is right only where the files change by a rebuild.

**Measured.** fsd's time per repeated request of a 56 KB page, httpd's
log on a pipe: 33,364 with `cache=0`, 12,345 with the cache, 22 with
`recheck=60`. The #293 entry's figures (59,497 and 37,522) included the
log line httpd wrote to a file on fsd, about 25,000 of each.

### 2026-12-14 · pass: a server hands a held call to another (#297)

**Why.** For `/dev` (#297) fsd keeps the names, and each device has a
server of its own. An open of `/dev/null` reaches fsd, but the
descriptor must be the device server's, and `give`, `reserve` and `fill`
work only for the server holding the caller's call. The owner chose a
kernel primitive over a "redirect" reply that every runtime (trystd,
Trice's library, the asm shell) would retry at the named server: one
place, and no client changes.

**Decision.**
- `pass(pid, to, x, y)`, call 69. The held call goes to `to`'s queue as
  if `pid` had called it there, with the words `PASSED`, the passer's
  process, `x` and `y`, and the passer goes back to `receive`. It never
  waits on the device server.
- `PASSED` (−81) is below every `IO_` operation (asserted in ipc.rs).
  `call` refuses a negative first word, and a descriptor sends only
  `IO_` operations, so `PASSED` cannot be forged. The receiving server
  trusts a passed call by the passer's number: a device server accepts
  one only from `lookup("fs")`, so fsd's permission check cannot be
  skipped by calling the device server directly.
- Failure keeps the call with the passer (no process `to`; `to` the
  passer or the caller itself), so fsd can still answer an error.
  Success frees what the passer reserved and did not fill, as `reply`
  does.
- The caller's `a4` and `a5` come back as `x` and `y`, as `iocall`'s
  are rewritten; keeping the originals would cost kernel state for
  registers no runtime relies on.
- A caught signal already waiting when the call is passed cuts it short
  with `E_INTR` at once (`signal::interrupt_sleeper`). Requeued, it is
  a call that `to` has done nothing of, and left alone nothing would
  ever tell `to` of the signal, since the server was told by a mark
  made for the passer.

**Test.** `tests/test_pass.py`: a front server passing to a back one.
The back sees `PASSED` and the front's number, its reply and
descriptor reach the caller, and `PASSED` from a plain call is refused.
Passing to itself, to nobody or to the caller fails with the front
still holding the call; a reservation the front left is free again (red
without the release: the back's descriptor went to 1, not 0); and a
back server that ends holding the call fails it. A caller with a caught
signal waiting when its call is passed gets `E_INTR` (red without the
cut-short: the back answered it).

### 2026-12-14 · /dev in the file server (#297)

**Why.** Programs need `/dev/null`, `/dev/zero` and `/dev/random`, and a
redirect to `/dev/null` while its server is not running must not make a
file there that fills the disk unseen. The owner chose devices
registered by servers, one process per device, over a `devd` serving
them all, and a capability over any check by user id for who may
register.

**Decision.**
- fsd keeps `/dev` in memory. On the disk it is an ordinary directory,
  root's, 0o755; fsd answers a last name in it from its table only, so
  an unregistered name is `E_NOENT` even with `O_CREAT`, and nothing is
  made, removed or renamed there (`E_PERM`; `/dev` itself `E_BUSY`).
- `FS_DEVICES` gives one devices descriptor to fsd's parent, init, once,
  and makes `/dev` if it is missing. `IO_GRANT` on it gives a grant for
  one name, which init passes to the device's server at `DEV_FD`. The
  server registers with `IO_MKDEV` on the grant. Root without the grant
  cannot register, which is the point: the kernel checks a descriptor,
  not a convention.
- An open of a device is checked against its mode in fsd and handed to
  the server with `pass` (the entry above); a failed pass is `E_NOENT`,
  as the server has gone. A device goes with its server (`NOTE_ENDED`).
- The devices and grant handles sit above fsd's files: `NFILE` drops
  from 243 to 216, leaving handle 216 for the devices descriptor and 26
  for grants, within `NHANDLE` (243). 216 open files is still more than
  any test or service holds.
- A device's inode number is 3^15 plus its slot, past any inode a disk
  can have, so `ls -i` and `stat` never confuse one with a file.
- `IO_MKDEV` (−9) and `IO_GRANT` (−10) are `IO_` operations, so neither
  can be forged with a plain `call`; `IO_FIRST` is −10.

**Test.** `tests/test_dev.py`: init takes the devices descriptor (a
second take is `E_PERM`), grants `tst` to a device server, which
registers it; an open with `O_CREAT` reaches the server and its
descriptor writes and reads; `stat` and a listing show it; an
unregistered name is `E_NOENT` with free blocks unchanged; mkdir,
unlink, rename and rmdir of `/dev` are refused; a second registration
of a held name is `E_BUSY`; the name goes when its server is killed.
Another process asking for the devices descriptor is `E_PERM`. Red
with the overlay off: the open made a file on the disk, whose read was
refused where the device's server answered.

**Next.** Part 3: `nulld`, `zerod` and `randomd`, init's grants from
`/etc/init`, and the shell's `> /dev/null`.

### 2026-12-14 · /dev/null, /dev/zero and /dev/random (#297)

**Why.** Part 3 of #297: the devices themselves, on the file server's
`/dev` and the kernel's `pass` (the two entries above).

**Decision.**
- Each device is a Rust program of `sbin/` (`nulld`, `zerod`,
  `randomd`), not a server of the image. The owner chose disk programs:
  they are Rust through trystd as every program is (the rule of #226),
  take no image page, and a device goes by editing `/etc/init`. They
  need the disk, but `/dev` needs the file server anyway.
- `/etc/init` names them as `device NAME PATH ARGS`. init takes the
  devices descriptor whenever the file server registers (a new one
  knows no devices) and keeps it at `DEVICES_FD`, never inherited;
  before starting a device's program it asks for the name's grant and
  puts it at `DEV_FD`, which it empties again before the next program,
  so each holds its own grant and no other. A device's program that
  ends is started again as any program line's is, and registers its
  name afresh.
- trystd's `device::serve(mode, fill)` is the whole of each server:
  register, close the grant, give handle 0 to each open passed from the
  file server (a pass from anyone else is `E_PERM`: the passer's number
  is the only proof of fsd's check), answer reads with `fill` up to 243
  trytes, and take writes whole. `ReceivedW::Call` now carries the
  call's four words, since a read needs the buffer and its length.
- `/dev/random` gives bytes, 0 to 255 a tryte, as trystd's `random`
  does, so a Rust program reads it into `[u8]` as on Unix. All three
  are 0o666. `ls -l` shows a device as `c` and `stat` as a character
  special file (`FileType::is_char_device`, std's name).

**Test.** `tests/test_devices.py`: with the three device lines, init
starts them; `hello > /dev/null` prints nothing; `ls /dev`, `ls -l` and
`stat` show them; a Rust program (`tests/rdev.rs`) reads 100 zeros, 64
random bytes that are not all alike, writes 500 to `/dev/null` and
reads 0 back; Trice (`tests/tdev.tc`) and assembly (`tests/adev.s`) the
same through the file server's open. Nothing of them is on the disk.
Without the lines, `/sbin/nulld` run by hand as root cannot register,
`hello > /dev/null` fails, and `/dev` stays empty. Red before init knew
`device` lines (`no server named device`, every open `E_NOENT`).

### 2026-12-15 · `DWord` is two words (#299)

This reverses ruling 2 of trynum's PR 3 (2026-12-06), "`DWord` is
backed by `i128`". That ruling waited for a hot user, and sh's
`$((...))` became one (#223): on the `i128`, `$((5 + 5))` cost 274,182
steps where an `i64` cost 10,800, and sh grew past its recorded pages.
The translator carries an `i128` as four limbs and divides through
128-bit helper routines (`ll$sdiv128` and the like).

`DWord` is now `hi × 3^27 + lo`, two `Word`s, so every operation is word
instructions. `hi` is the first field, so the derived order is the
numeric one. Carries come from comparisons, a product from `mul_wide`,
and division is long division in base 3. The API did not change.
Measured against the `i128`:

- `$((5 + 5))`: 274,182 to 11,656 steps. sh (with #223's PR 5) is back
  on its recorded pages, 105,447 trytes.
- `rfact 25`: 7,438,629 to 913,803 steps. rfact, uptime and top are
  each 900 to 1,600 trytes smaller.

`DWord::new` still takes an `i128`. Called at run time, it brings the
128-bit helpers back, so it belongs in a const; trystd's clock constants
are consts for this reason. top still gets the helpers through
`HartInfo::time_w`, which converts an `i64`. #223's PR 6, the time
calls, builds that `DWord` from the kernel's two words instead.

### 2026-12-15 · Images stamped 2026-01-01 (#304)

**Why.** The host tool stamped what it wrote with the host's clock. The
guest's clock in the benchmark starts at 2026-01-01 (`--clock
1767225600`), so a disk built after that date had every file's times
past the guest's, and relatime never wrote an access time; built on
that date or before, each first read wrote and committed one. The step
counts of a boot and the benchmark so moved with the build date, and two
builds of one tree were different images.

**Decision.**
- `tools/fs.py` runs the host tool with `TRYFS_TIME` set to
  `BUILD_TIME`, 1767225600, the benchmark's `CLOCK`, unless the
  environment sets it. Every image goes through `tools/fs.py` (`make`,
  the tests, detrytus-site's build), so one place pins them all; set
  empty, `TRYFS_TIME` gives the host's clock again.
- The tool's own default stays the host's clock: run by hand, outside
  a build, a file made now says now.
- The pinned date is the guest clock's start, so a fixed-clock boot
  reads files whose times are not in its future and the relatime write
  runs on every boot, as it would on a real machine.

**Measured** on main 66405b7 with this change, detrytus at the pinned 011a29d,
`--clock 1767225600 --seed 1958`: two `make` disks are byte for byte
the same. Boot (`exit` at the first prompt): 1,369,157 steps pinned,
1,281,866 with `TRYFS_TIME=` (the host's clock). `tools/benchmark.py`:
153,222,923 pinned, 152,924,317 not. The pinned figures are the
baselines from here on. (#304's own figures, 850,387 and 162,320,961,
were on an older tree and detrytus.)

**Test.** `tests/test_build_time.py`: two builds of the same content are
the same bytes (red before: they differed in their times' nanoseconds),
a file's four times are `BUILD_TIME` and equal the benchmark's `CLOCK`,
and `TRYFS_TIME` in the environment wins.

### 2026-12-15 · httpd's 503 test reads from a device (#305)

**Why.** The 503 test starved the machine of RAM pages, so that fsd had
no page for a block window. That worked only within a page or two, and
program sizes moved it: fsd makes its windows lazily, and how many it
has made by then depends on what it loaded, mostly sh's image. #223's
PR 5 makes sh larger, and then no page count worked: one page fewer
served the file with 200, two fewer and httpd did not start.

**Decision.**
- `IO_MKDEV` takes a size as its fourth word, 0 for none, and fsd's
  `stat` of the device reports it. Below 0 is `E_INVAL`. trystd's
  `device::serve` sends 0, so null, zero and random are unchanged.
- `tests/nomemd.s` is a test device on raw calls. It registers a size
  past what httpd's cache keeps whole, and answers every read
  `E_NOMEM`. The test serves it with `wwwroot=/dev`, so httpd's real
  503 path runs at any program size.
- fsd's own window `E_NOMEM` is likely unreachable at boot after PR 5.
  A tryfs host test holds it instead: a test store whose load of one
  block fails, and the read must say `E_NOMEM`, not `E_IO`.

**Measured** on main fd20553: `tools/benchmark.py` 153,255,464 steps,
153,255,524 with this change (+60).

### 2026-12-15 · sh's call stack fits 40 calls again (#223, PR 5)

**Why.** A function call nests once per compound command it goes
through (`{ }`, while, if): each puts `pipeline`'s and `stages`'s frames
on sh's stack (`STACK`, 177,147 trytes, sh/main.rs) again. PR 5 made
those frames larger, and a function nesting through `{ }`, while and if
ran past the stack at 22 calls, short of `MAX_DEPTH` (40). Past the
stack is the heap, then sh's image: nothing guards it, so sh printed
garbage or died, never "too deep".

**Measured**, stack used per call, with the stack painted (scratch
builds only):

| Function body | main 6f61b0e | PR 5 13b82b7 | fixed |
|---|---|---|---|
| `if` only | 4,458 | 5,088 | 2,372 |
| `{ }`, while and if, with a redirect | 6,687 | ran out at 22 calls | 3,488 |

At 40 calls the fixed shell uses 102,952 trytes for `if` only (74,195
spare) and 150,832 for the three compounds (26,315 spare). Main already
overflowed at 40 with `if` only, by about 7,400 trytes, silently.

**Decision.**
- The cold parts of `pipeline` and `stages` move to `#[inline(never)]`
  helpers: `finish` (the job, waited for or left in the background) and
  `stages_many` (pipelines of two commands or more). A call recurses
  inside `pipeline` and `stages`, which before held those parts' locals.
  Frames: `pipeline` 831 to 87, `stages` 1,014 to 411. `MAX_DEPTH`
  stays 40, and function bodies stay boxed (decision 7).
- `test_functions_nest_to_the_limit_through_compound_commands` calls
  through `{ }`, while and if with a redirect, to 40, and wants "too
  deep". On 13b82b7 it stopped at x22 with garbage and never exited.
- Four compounds a call still overflow at 40. A guard that checks the
  stack left, and says "too deep" before it runs out, is #308.

### 2026-12-17 · Load measurements for detrytus' parallel mode (#114, stage 5)

**Why.** detrytus' stage 5 has to say whether `--threads` serves more
than rounds does, which needs two things trylobite owns: the benchmark
under `--threads`, and httpd under concurrent load. `make benchmark`
added `--max-steps`, which `--threads` refuses, and looked for rounds'
step count, which a threaded run does not have. The httpd figures in
#114 came from commands that were never kept (CONTEXT, #189, #191, #293).

**Decision.**
- `tools/benchmark.py` drops `--max-steps` when `--threads` is among the
  options, ends either mode after `TIMEOUT` (900) wall seconds, and reads
  either `--stats` line: rounds' steps, or the threads line's wall time
  and per-hart `instret`, with a per-hart `compiled` if detrytus gives
  one. The fields are read by name, so one added later is passed over.
  Rounds' output line is unchanged byte for byte (153,276,289 steps at
  60ea6ba). Under threads the count moves with the host's clock and
  scheduling, so only wall time compares; `wc` is the check.
- `tools/httpbench.py` (standard-library Python, `make httpbench`) boots
  a copy of the disk with httpd and dhcp enabled, httpd's shipped config
  plus `recheck=86400` (as detrytus-site runs it), and a file set made
  from a fixed seed (`small.html` 1 KB, `page.html` 56 KB, `big.bin`
  1,476,822 bytes) put by `fs.py`'s www. It runs `detrytus run --live
  --stats --net user --forward PORT:80`, holds stdin, and drives N
  keep-alive clients (asyncio, raw sockets) for a fixed time after a
  warm-up. Closing stdin ends the machine and prints `--stats`. Each run
  reports requests a second, MB a second, p50 and p99 latency, errors,
  detrytus' CPU time (`RUSAGE_CHILDREN`, the whole run: the table's
  `run cpu s`, with `cores` its CPU over its wall time) and the stats
  line.
- **No connection before the guest has settled.** A connection made in
  the first moments of a boot wedged the forward, or the guest's
  listener (not diagnosed), for the rest of the run once in eight boots
  (rounds mode; https://github.com/sgaduuw/trylobite/issues/313). The tool
  waits `--settle` seconds (3), then polls `GET /small.html` for 60 s,
  watching for the process to end. A boot that does not answer is a
  `wedge` line in the output, and a run that comes up and then fails
  (nonzero exit, no `--stats` line, a workload with no answer, a
  timed-out request) is a `failed` line with detrytus' stderr; both are
  run again (`--attempts`, 3), never averaged in. A process that exits
  before it answers is `exited` and is not run again.
- **The warm-up and the measurement are one run on the same
  connections**, the counters starting again at a gate where each client
  has finished its request in flight, so neither a reconnect storm nor a
  request spanning the boundary is in the measurement. A connection idle
  past a second at the gate is replaced, as httpd closes one idle past
  its `keepalive`. Errors are
  counted by kind (`closed, reused`, `closed, fresh`, `short body`,
  `bad head`, status, timeout, each connection-level error tagged reused
  or fresh) with the time since the phase began.
  - `closed, reused` (a kept connection closed before any reply) is
    **MEASURED** to appear only under `--threads`, at the start of the
    measured phase on cold connections: 6, 3 and 3 in three runs of one
    hart with no warm-up, at 0.03 to 0.13 s, and one at about 1.04 s in
    each run. With the 3 s warm-up and the gate there are none in three
    runs. httpd's log, kept for one run, has every request as a 200 and
    no line about them.
  - The cause is **not established**. One candidate is httpd giving up a
    kept connection while its connection queue is not empty (TRACED,
    `sbin/httpd/main.rs`, `keep` at :509 and the give-up at :571; the
    port being full is a separate rule, `full()` at :584). Against it,
    `workers=16` did not remove them (6, 4 and 2 errors with no
    warm-up): the key is in the disk's `/etc/svc.d/httpd`, and
    `tryhttp::config` reads it by name (`config.rs:157`), but httpd logs
    no worker count, so that it ran 16 threads is not shown. The
    recurring error at about 1 s is unexplained.
  - Issue #313 (https://github.com/sgaduuw/trylobite/issues/313, a wedge
    after a connection early in boot) also involves early connections;
    no link is claimed.
- **A matrix is rounds of every configuration once, in random order,
  with a control.** The laptop's speed moves between two levels about 16%
  apart, each steady for minutes (detrytus CONTEXT, PR 4), so a ratio is
  taken inside a round, against the baseline's run of that round, and the
  summary is the median of those ratios with the rounds a configuration
  won. The control is the baseline's options on a second binary built from
  the same commit elsewhere (`--control`); its ratio is 1 unless the speed
  moved between its run and the baseline's. Every run is a JSON line
  (`httpbench.jsonl`, ignored by git), with the host's core mix
  (`hw.perflevelN` on macOS, else the core count).
- Workloads: `small` (small.html, 8 clients, 10 s) is #114's small pages
  served concurrently; `big1` and `big4` fetch `big.bin` with 1 and 4
  clients for 5 s. Each takes `NAME=PATH:CLIENTS:SECONDS` too.
- Results do not live here: detrytus' CONTEXT will have the stage 5 entry that
  answers #114's risks, and pin this tool's commit.

**Not done.** `fsbench.py` still passes `--max-steps` (it counts the
steps of deterministic runs, which mean nothing under `--threads`). The
tool measures `--device-latency` but does not change the 1 ms link poll
of the device thread, which needs a scratch build of detrytus.

**Test.** `tests/test_benchmark.py`: no `--max-steps` with `--threads`
(red before), either stats line with and without the compiled field,
an unknown field passed over, and rounds' report line pinned.
`tests/test_httpbench.py`: the file set's sizes and digest, the argument
lists, percentiles, ratios taken within a round, the host mix, the client
against a stand-in server (keep-alive, a closing server, a 404, a refused
port, a reply cut off after its status line, a short body, a slow answer
whose rate holds wherever the warm-up ends, a client that waited at the
gate on a connection the server closed, the window's length from the
gate), the wedge and its rerun, a run that exits before it answers
(`exited`, not rerun), one that dies or times out under load (`failed`,
not measured), a taken port retried once and not without end, and one
boot of httpd under detrytus, `--net user --forward`, that serves a
second and gets the `--stats` line back. Mutants (timeout rule off, port
retry unbounded, no gate, no idle reconnect, the window from the warm-up)
each turn a test red.

### 2026-12-17 · httpbench's 150 MiB workload, opt-in (`huge1`, `huge4`)

**Problem.** `big.bin` (1,476,822 bytes) is the historical download, not
a large file: a request's fixed costs weigh heavily at that size, and the
slow configurations (threads at its default device latency, about
0.7 MB/s) got 3 to 4 requests in a window.

**Decision.**
- **A file of exactly 150 MiB** (157,286,400 bytes, Eelco's choice), made
  from the fixed seed (`SEED`, its own `random.Random` stream, so the
  other files' bytes and digest are unchanged) and fetched by `huge1` (1
  client) and `huge4` (4).
- **Opt-in, in every way.** It is not among the default workloads (still
  `small` alone: `DEFAULT_WORKLOADS`), the file is made and put on the
  disk only when a workload names `/huge.bin` (`files_for`), and no test
  makes it, builds the large disk or boots detrytus for it (CI runs the
  suite with `-n auto`). Why: **REASONED** from the costs below: a disk
  of about 330 MB, a disk build of minutes, and a run of minutes (215 s a
  fetch at 0.7 MB/s). The tests pin its digest by streaming 1 MiB chunks
  (`huge_chunks`, 0.6 s, 8 MB of memory), and the rest at stand-in sizes.
- **Counted, not windowed.** A fetch takes minutes, so a window of
  seconds cannot hold one. Each client fetches the file `--fetches` times
  (2 by default; `NAME=PATH:CLIENTS:COUNTx` for a workload of one's own),
  with no warm-up, and the rate is the bytes over the time from the first
  request's start to the last one's end (`Span`). p50 and p99 are per
  request as before. The windowed workloads, their defaults and the gate
  are unchanged. A counted workload's tuple is
  `(name, path, clients, 0.0, count)`; the others stay four long.
- **Patience scaled.** `REQUEST_TIMEOUT` (30 s) stays for the windowed
  workloads. A counted client waits it plus `clients * size / 100 kB/s`
  (`patience`: 1,603 s for one client, 6,321 s for four), on the head and
  the body alike, since four clients may queue behind one another in
  httpd. A reply that needs longer is still a `TimeoutError`, and a run
  with one is still `failed`.
- **The disk.** 150 MiB at a tryte a byte, a page (19,683 trytes) a
  block, is 7,991 blocks. **MEASURED:** 1, 1,000 and 2,000 pages put
  took 1, 1,000 and 2,000 free blocks, so the tree costs none worth
  counting. The file system cannot grow (`tryfs` has `new` and no
  resize), and `make`'s 243 blocks do not hold it, so a disk for it is
  built: `make BLOCKS=8400 DISK=disk-huge.img httpbench
  HTTPBENCH="--workload huge1"` (`disk-huge.img` is ignored by git). The
  default `make disk` is unchanged. Given a disk with no room, httpbench
  stops before it boots anything and says the BLOCKS to build
  (`check_room`: the blocks the disk uses, the files', the reserve of
  the disk to be built and 16 spare). The reserve is tryfs's
  `min(RESERVE_BLOCKS, blocks / RESERVE_SHARE)`: 9 on make's 243 blocks,
  27 from 729 up, so `blocks_to_build` takes the reserve of its own
  answer and repeats until it holds (the first version took the current
  disk's 9 and suggested a disk its own check refused; review).
  Computed from the measured default disk (131 of 243 blocks used) for
  the four files: 8,245 (**REASONED**). `FS_MAX_BLOCKS` is 19,683. The 8,400-block disk passes
  the check with room for 8,242 blocks against 8,087 needed.
- **A counted run is a measurement only if it got every file.** A
  counted row carries `expected` (clients times count); `failed()` rejects
  it on any error or fewer answers than that. A windowed row has the
  fields it had, with no `expected`, and is judged as before (a window's
  errors are data). The first version took
  a run whose second fetch failed as one with a request fewer.
- **`fs.py` gets `write_bytes`** (and `put_www` uses it): `write_trytes`
  takes a list with an int a byte and `struct.pack`s them as arguments,
  which cannot do 157 million. It widens the bytes to 16-bit words with a
  slice assignment and puts the file as before, and makes a program of
  `SETUID` setuid as `write_trytes` does.
- **No httpd change.** **TRACED** in `sbin/httpd/main.rs`: files over
  `cache_file` (256 KiB) are not read whole, and a file goes out in
  pieces ("its size is the disk's to bound, not the heap's", lines 6 to
  8); tryfs bounds a file at `FS_MAX_BLOCKS * PAGE` trytes (3^18 =
  387,420,489, `crates/tryfs/src/inline.rs` `FILE_END`; 369 MiB), past
  150 MiB. **MEASURED** by one run each of `huge1` (below): 2 requests
  of 157,286,400 bytes answered, 314,572,800 bytes in all, 0 errors.

**Measured (a smoke run, not a result).** Detrytus 610e8a8 (release),
`--harts 1`, the disk built with `BLOCKS=8400`, 1 round, 2 fetches, load
average 7.1 at the runs and 8.9 to 11.5 before them (another set of
gates was running on the host, so the figures are rough):

| configuration | MB/s | wall | p50 | p99 | errors |
|---|---|---|---|---|---|
| rounds, JIT | 12.01 | 26.2 s | 11.9 s | 14.3 s | 0 |
| threads, `--device-latency none` | 10.12 | 31.1 s | 12.3 s | 18.8 s | 0 |

Putting the file on the disk (`prepare_disk`, once a matrix) took 82 s at
a load of 11.5, with 641 MB of peak memory; the cold `make` of the
8,400-block disk with the kernel took 4 min 47 s (`-j2`, load 7.6).

**Not done.** The default-latency threads rows (about 215 s a fetch) are
not run. `req/s` in the table rounds to 0.1 for huge: read MB/s. The
first fetch includes the JIT's warm-up (no warm-up phase).

**Test.** `tests/test_httpbench.py`: the default workloads leave huge out
and the file set does too; the size and digest of huge by chunks; chunks
equal one piece; huge is in the file set only when asked for; the parsing
of `huge1`, `huge4`, `--fetches`, `COUNTx` and its bad forms; the span's
arithmetic and the rate from it; a counted load against a stand-in server
(count, connections, bytes, errors, a slow reply that the scaled patience
waits for); the patience's growth; the blocks of a file, the room of a
disk and the BLOCKS to build.

### 2026-12-18 · trystd takes std's names (#223, PR 8)

**Why.** Through PRs 3 to 7 every trystd call with a binary integer in
it got a word twin (`getuid_w`), and the programs moved to the twins.
PR 8 deletes the binary forms, with the `print!` family, `write_fmt`
and the `Display` impls, and gives the twins std's names.

**Decision** (the plan, `docs/superpowers/plans/2026-12-10-programs-trynum.md`,
decisions 26 to 33).
- `say!`, `sayln!`, `esay!` and `esayln!` are the only way trystd
  prints. No program's output changed but two test programs':
  `tests/redges`', whose pins held each old form to its twin and went
  with them (plan, step 1), and `tests/rsay`', whose `Line::num` and
  `num_right` lines went with those two. The rename left string
  literals, and so output labels, alone.
- Fields a program reads are getters giving words (`ProcInfo`,
  `HartInfo`, `FsStats`, `Utc`). `Group::Of` holds a `Word`, and one
  past an `i32` is no group; `SocketAddrV4` takes and gives its port as
  one.
- `sys::ticks`, `sleep_until` and `alarm_until` keep a time as a
  `DWord` of the kernel's two words.
- `From<bool> for Word` gives 1 or 0, for exit codes and counts.
- The library's own calls stay on the start code's `sys`, `sysu`,
  `sys_more` and `word_at`, through crate-private `_i32` forms. Moving
  them to trysys touches the benchmark's hot path, so it is a PR of its
  own, 8b (the owner, decision 31): through trysys's six words at `tp`
  the benchmark's pipe reads and writes took 10.3M steps more than in
  registers, so 8b makes `read`, `write` and `brk` trysys entries of
  their own (decision 32).

**Measured** against 4a8b311, fresh caches, two runs each.

| | 4a8b311 | PR 8 |
|---|---|---|
| `make benchmark` steps | 153,399,364 | 154,226,750 (+0.54%) |
| all 104 programs, trytes | 2,111,200 | 2,058,168 (-53,032) |
| `int-binary` | 707 in 34 files | 581 in 33 files |
| `core-fmt` | 23 in 3 files | 0 |
| `fmt-macro` | 2 in 2 files | 0 |

96 programs shrank and 7 grew; `redges` most (-10,000), `vi` the
largest growth (+304). `rclock`, `redges`, `rsig` and `tcplimit` each
take a page fewer; none takes one more. trystd's 241 remaining
`int-binary` are recorded in docs/rust-subset.md (Recorded exceptions).

### 2026-12-19 · trystd calls through trysys (#223, PR 8b)

**Why.** PR 8 left the library's own calls on the start code's `sys`,
`sysu`, `sys_more` and `word_at`, as crate-private `_i32` forms, so
that the port would land with its own measurement (the plan,
decision 31). #241's check 2 asks that every call go through trysys.

**Decision** (the plan, decisions 32 and 35).
- Every call goes through `trysys::call` and `more`, in whole words,
  but `read`, `write` and `brk`, which move from the start code to
  `lib/rust-sys.s` as register entries: a descriptor, an address and a
  length each fit 32 bits, and the pipes' reads and writes are the
  benchmark's hot path. `thread::sleep`'s tick sleep stays the one
  exception (decision 19).
- trysys declares those three with their register types, and trystd
  calls them with the `i32` descriptor and the lengths it holds. With
  descriptors as words and word-typed entries the benchmark was +0.82%
  and `bin/su` left its page; every conversion between an `i32` and a
  word costs steps in the translated code. Descriptors move to words
  once the translator is faster (#112).
- The `_i32` forms and the start code's `sys`, `sysu`, `sys_more`,
  `word_at`, `word_split`, `word_put`, `alarm_ticks` and `alarm_until`
  are gone.

**Measured** against PR 8 rebased onto 8bfac25 (c74a49b), fresh caches,
two runs each.

| | PR 8 | PR 8b |
|---|---|---|
| `make benchmark` steps | 154,226,751 | 153,970,196 (-0.17%) |
| all 104 programs, trytes | 2,059,008 | 2,095,708 (+36,700) |
| `int-binary` | 581 in 33 files | 444 in 31 files |

84 programs grew, most by the six words each call stores; `rstd`, `rsig`,
`redges` and `renv` most. `redges` and `rsig` take back the page PR 8
saved them; no program of `bin/` or `sbin/` takes one more.

### 2026-12-19 · Handles belong to the server's process (#342)

**Why.** `Held::of` recorded the slot of the thread that gave a handle as
the descriptor's server. A thread's end does not clear descriptors
(`thread::bury`), and a process's end clears only those naming its first
slot, so a handle given by another thread outlived it, naming a slot a
later process could reuse: calls for handles it never gave, which
`rk_desc_ended` exists to prevent. Not reachable while only a process's
first thread receives, but #234's route (the first thread passes each
call to one of its own threads) makes it so.

**Decision.** A call is held by the thread that received it; what it
gives belongs to its process. `Held::of` takes `s.space().pid() + 1`, so
the descriptor, its `PCB_REFS` and `PCB_NAMED` count, and `NOTE_CLOSED`
(the space's `PCB_CLOSED`) all name the process, and calls on the
descriptor reach its first thread. `reserved_for` is unchanged: a
reservation is still one (server process, client thread), as a client
thread has one call at a time and `pass` frees the passer's before the
next thread reserves. Unthreaded servers do not change: their space is
themselves.

**Left out.** Calls held per process (any thread receives from one
queue) stays deferred in #234. So does `NOTE_CLOSED` for a thread that
is not the first: `receive` reads the notice flags of the thread's own
record, so only the first thread hears it.

**Tests.** `tests/test_pass.py`: a server thread gets a passed call and
copies from its caller; cannot reply to a call another holds; and a
handle it gave outlives it (the last failed with `E_NOPROC` on the
descriptor before the change).

### 2026-12-21 · tryfs in Tryst

**Why.** Tryst's stage 2 (generics, traits, `Option`, `Result`, `?`) is
proven by porting real code, and tryfs is the code the roadmap names for
it: a filesystem with a test suite, no heap in its core, and a checker
that says what is wrong.

**Decision.** `tryst/tryfs` is crates/tryfs in Tryst, a module to each
Rust module, with every Rust test carried as a Tryst test of the same
name or listed in `tryst/tryfs/STAGE3.md` with what it needs (a disk
sized at run time, binary data, a usize). `tools/tryst-carried`, run by
`make tryst-test`, fails when a Rust test is neither. The choices along
the way:

- The Rust crate stays, and stays what the file server and the host's
  disk tool build on, until its last Rust user moves; the two are kept
  in step by hand until then, and the carried tests hold the Tryst copy
  to the Rust's behaviour.
- `Bits` holds a block a trit, 27 to a word, where the Rust's holds a
  bit: a block's trit is 0 when it is out of the set and + when it is
  in, so union and intersection are the tritwise maximum and minimum,
  and counting a word's blocks or finding its lowest is one instruction
  each. Tryst has no binary integers to hold bits in.
- The tests' random generators are ternary (`Rand`, an LCG modulo 3^27,
  the word's own wrap, drawing from its high trits) where the Rust's are
  binary: a 64-bit LCG in bits.rs's model test and in tests.rs's
  a_mixed_workload_against_a_model, a xorshift in the sweeps' shuffle of
  probe orders, and xorshift64* in model_tests.rs. The draws differ; the
  kinds of call and the assertions that every kind was taken do not.
- Tryst has no debug-only assert, so the guards the Rust keeps to debug
  builds run in every build: put refusing an inline key, and `index`
  refusing a negative word, which here is Bits' assert on each block it
  turns into a word index. Bits is the file server's too, so it cannot
  move to Tryst with that assert on every block it looks up: that needs
  a cheaper guard or a language decision, which is the owner's.
- A MemStore is one of four fixed static disks of at most 729 blocks
  (`mem.tst`), not a heap's Vec, and notes which turn of `new` took its
  disk: a store whose disk a newer one took stops at its next write,
  load or flush. Its `word` is deliberately not checked, for speed (a
  check there cost about 40% more steps), so a slot loaded before the
  disk was taken still reads the newer store's block silently. (Until
  2026-12-23, "A MemStore owns its blocks".)
- The checker keeps what its walk finds in fixed tables, 6,561 rows of
  each kind, and stops, naming the limit, past them. Its messages are
  written as code points (`check::Text`), the same characters the Rust
  writes; which characters a name's `{:?}` writes as `\u{...}` comes
  from Rust's Unicode tables, in `escape.tst`, written by
  `tools/escape-tst.rs`.
- Four test images (five since 2026-12-23, with the reserve's sizing),
  run side by side by `make -j tryst-test`, so that
  none takes much longer than the sweeps: lib.tst's (every module's
  tests but these three), the sweeps' (sweeps_image.tst, tests.rs's two
  longest), the model test's (model_image.tst) and the power script's
  cuts (power_image.tst; its torn superblocks are lib.tst's). A
  panic ends a test image, so each `#[should_panic]` test is a
  `panic_*.tst` program that tools/tryst-panics runs. Each run's budget
  is in steps with about a fifth to spare, so a test that runs away
  fails.

**Left out.** consts.rs's two `#[should_panic]` tests of `index`, which
turns a Word into a usize, and build.rs's test of layout.rs's usize
views: Tryst has no usize, so there is nothing to convert.
`an_image_with_a_tryte_past_its_range_is_refused`: it reads the host's
disk image file, little-endian i16s, and Tryst has no binary data to
read one from, nor a MemStore an image file. The reserve's
sizing on a 7,000-block disk, past a MemStore's: it waits for a disk
sized at run time, the heap's (carried 2026-12-23, "A MemStore owns its
blocks"). The power tests that run the
Rust's script of ops are carried: the Rust holds the script's 25 images
and each state as a map of paths to contents, but each test reads only
the image before an op and the one after it, so here the images roll on
the disks a test keeps and two mounts are compared by walking both trees.

**Tests.** `make tryst-test`: the carried tests on the emulator, the
panic programs, and the carried-or-listed check.

### 2026-12-22 · fsd in Tryst

**Why.** Tryst's stage 3 (closures, iterators, the heap) moves the servers
and programs, fsd first, and fsd is the code that shows whether the
language costs what the Rust build does: it is the hot path of every file
call, and `make fsbench` counts it.

**Decision.** `tryst/fsd` is `servers/fsd` in Tryst, on the Tryst tryfs,
for the same protocol, disk format and permission rules, and it is the
default: `FSD_IMPL` is `tryst`, and `servers/fsd/fsd.s` includes it
through the generated `servers/fsd/fsd-impl.s`. The Rust fsd stays, built
by `FSD_IMPL=rust` and by a CI job of its own (`fsd-rust`, the whole
suite), until the owner removes it (done the same day: The Rust fsd
removed, below); until then a change to fsd's behaviour is made in both,
as tryfs's is (AGENTS.md). The kernel image is the one that differs:
the guest's tests run against either, and the suite passes on both.
What changed shape, and why:

- A mode is a binary set, which the Rust reads as trynum's `B32` with
  binary operators and Tryst has none of. Bit k of a mode is the digit
  `mode / 2^k % 2`, and a set's union, intersection and difference are
  sums of such digits (`mode.tst`). A word no mode can be, negative or
  past 32 bits, has no bits, as `B32::from_word(mode).unwrap_or_default()`
  reads it. The server asks for one named bit (`MODE_SETGID`, `MODE_SETUID`,
  `MODE_STICKY`) on most calls, so `has_one` and `without_one` take it in
  one division rather than a walk of the bits; they trust that the bit is
  a power of two (a check would be steps on the hot path), and a test
  holds each bit the server names to be one. `mode_table.tst`, which a
  host program wrote from the Rust's own functions, holds every mode the
  arithmetic gives to the Rust's answer, row for row.
- Where the Rust lends a value to a closure inside tryfs (`with_inode`,
  `walk_path_with`, `note_read`, `write_at`), tryst/tryfs has its own
  shape (a cache slot read in place, a `Search`, a `Clock`, and a write
  begun and ended around the copy), and fsd's calls follow it.
- The kernel's calls and fsd.s's leaves are `extern fn`s and `extern
  static`s (`sys.tst`). The Rust passes a call's words through six words
  at `tp` because its 32-bit target would cut a word in a register; a
  Tryst word is a register, so `fs_syscall` takes the call in `a0` to
  `a5` as the kernel does. The Tryst section has no start code, so the
  host supplies `tryst_panic` (`servers/fsd/fs_tryst.s`), which ends the
  server as a Rust panic does, and `fs_tmove` and `fs_tfill`
  (`servers/fsd/fs_tcopy.s`), which the Tryst test image shares.
- `Fs::settle`'s two checks that the kept counts of the used and held
  blocks agree with a walk of the words are `debug_assert!`s in the Rust,
  so the release server has neither. The Tryst port had them as `assert`s,
  which run in every build and, on every call that changes the disk, walk
  both sets (about 11,000 steps at 6,300 blocks in use, enough to cost the
  port its lead over the Rust server there), and stop the server where the
  Rust carries on. They
  are gone; `counts_ok` (`tryst/tryfs/common.tst`) holds the counts in the
  tests, and `tests/test_fsd_build.py` fails if the server's section calls
  `Bits::count` at all.
- The Tryst section is checked as the Rust translation is: the deepest
  chain of calls must fit the stack the server maps at boot
  (`tools/server.py`). At 4190fab it takes 5,838 of 29,508 trytes, a write
  through `Fs::put` down to the disk call.
- `tryst/tryfs/layout.tst` is generated and git ignores it, so
  `tools/server.py` writes it when it is missing or older than what it
  is written from, and pytest's own build, which is not make's, no longer
  fails on a clean tree.

**Measured.** `make fsbench` and `make benchmark`, one hart, seed 1958,
no JIT, detrytus pinned at 4190fab, in steps:

| | Rust fsd | Tryst fsd |
|---|---:|---:|
| boot | 1,860,009 | 1,597,490 |
| create (2,000 entries) | 155,279,290 | 125,849,540 |
| ls (2,000 entries) | 149,537,824 | 128,799,677 |
| lookups (1,000) | 27,855,435 | 25,495,283 |
| make benchmark | 152,783,833 | 145,857,714 |

The Tryst build first took 30 to 46% more steps than the Rust. Three
changes in the port closed it: `holding` as an index loop, the single-bit
`has_one` and `without_one`, and the root table read and written by field
(`read_root` and `write_root`), and in detrytus' compiler inlining by
cost, constant folding and `tfill` for repeats (#218) did the rest. #216,
which emits a crate's statics only where code uses them, did not move the
count: without it tryfs's test disks overflowed the image, so the server
could not link.

**Left open.** Removing the Rust fsd is the owner's call. The hand-kept
parity between the two grows with every change until it is made. (Made:
The Rust fsd removed, below.)

**Tests.** The suite on both builds (`uv run pytest -n auto --dist
worksteal`, and again with `FSD_IMPL=rust`: 2,737 passed, 1 skipped and 2
xfailed each), `make tryst-test` (which has
`tryst/fsd/tests.dti`: the mode arithmetic against the Rust's table, and
`who`, `win` and `sys`), and `tests/test_fsd_build.py` for the build.

### 2026-12-22 · The Rust fsd removed

**Why.** With the Tryst file server the default, the Rust one was kept
only as an alternative, and every change to fsd's behaviour had to be
made twice and tested twice (the `fsd-rust` CI job ran the whole suite
on it). The Tryst server is also the better of the two on every measure
taken (fsd in Tryst, above, all at detrytus 4190fab):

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

### 2026-12-22 · Programs in Tryst: echo, head, touch and wc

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

### 2026-12-22 · Programs in Tryst: eight more small ones

`chmod`, `fail`, `hello`, `nologin`, `printenv`, `spin`, `uname` and
`upper`, on the terms of the four before them (Programs in Tryst: echo,
head, touch and wc, above): the Rust copies stay, unbuilt, until part 2 is
in. What they added to `tryst/trystd`:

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

### 2026-12-22 · The file server's costly checks are debug asserts

**Why.** `Fs::settle` checks that the counts of the blocks in use and
held, which it keeps as blocks change and which the free count and the
release read, agree with a walk of the two sets. The Rust has those
checks as `debug_assert!`s. The Tryst port had them as `assert`s, run on
every call that changes the disk, at about 11,000 steps a call on a
disk of 6,300 blocks in use, and they were taken out (fsd in Tryst,
above), so that only the tests' `counts_ok` held the counts. detrytus
1bad71e gives Tryst `debug_assert` and `debug_assert_eq`: emitted only
by `detrytus tryst --checks` and in test images, and in any other build
not at all, though type-checked in every one (detrytus docs/tryst.md,
section 9).

**Decision.** Settle's two checks are `debug_assert_eq`s, the walk
inside them, so the shipped server pays nothing for them: its section
and the kernel image are byte for byte what they were before the checks
went back in. Checks that cost a server's every call go in such asserts;
the server runs them in a checks build:

- `FSD_CHECKS=1` (any value but none) builds the server with its debug
  asserts (`tools/server.py --checks`). The Makefile and
  `tests/conftest.py` both read the variable, so `FSD_CHECKS=1 make` and
  `FSD_CHECKS=1 uv run pytest` build the same server.
- A section built with them says so on its first line (`CHECKS_LINE` in
  `tools/server.py`), and the Makefile builds one of the other kind
  again. The compiler's output does not tell the two apart, and pytest
  builds the section in place without make, so without the line a
  checks build left by the tests would pass for an up-to-date shipped
  one, and the other way round.
- CI's `fsd-checks` job builds that way and runs the file system's guest
  tests on it: `tests/test_files*.py` (the calls that change the disk),
  `test_full_disk.py` (the reserve, and the release settle writes),
  `test_fsck.py` (fsck over what the server wrote) and `test_fsd_slots.py`.
  It is not a required check. A last step checks that the section the
  tests ran had the line, so the job cannot quietly test the shipped
  build. The Tryst test images run the checks too, on every settle of
  tryfs's own tests (Measured, below).

What stayed an `assert`, or unchecked, and why:

- `Fs::format`'s check that the first inode it makes is `ROOT_INO`, the
  Rust's other `debug_assert!` in `fs.rs`, and `Tree::put`'s refusal of
  an inline key, the Rust's `debug_assert!` in `tree.rs`: a compare
  each, kept in every build, by the owner's decision. The format check
  runs once per file system made, so a debug assert would save nothing.
  The put check costs a compare against a put's descent and copies of
  thousands of steps, and it stops a loss that would otherwise be
  silent and written to disk: an inline value put back from an Item
  keeps only its first VALUE_MAX words. `panic_put_inline.tst`, built
  as a program without checks, holds it. The rule: a check whose cost
  matters (settle's walk of every block) is a debug assert; a cheap
  one, or one that guards against damage the disk would keep, stays an
  `assert`, whatever the Rust had.
- `has_one` and `without_one` (`tryst/fsd/mode.tst`) do not check that
  their bit is a single one, for the steps; the test
  `the_named_bits_are_single_bits` holds what callers pass. A debug
  assert there would add the check to a checks build at no cost to the
  shipped one; not done here, as its comment chose the test.
- `MemStore::word` (`tryst/tryfs/mem.tst`) skips the stale-store check
  because it costs about 40% of the tests' steps. The store is the
  tests', and a debug assert would run in every test image, so it
  would cost the same.

**Measured.** At detrytus 1bad71e: the shipped section is unchanged
(`cmp` against the build before the checks went in), image 70,407
trytes, deepest call chain 5,838 of 29,508; the checks build is 70,647
trytes, with the same chain. `make fsbench` is unchanged (boot
1,597,490, create 125,849,540, ls 128,799,677, lookups 25,495,283
steps), as it must be with the same image. The Tryst test images, which
run the checks at every settle, cost little more: `tests.dti` 47,402,480,403 steps against 47,400,849,374, and
`model_image.dti` 46,636,948,823 against 46,633,946,875; the sweeps,
power and fsd images are unchanged (`detrytus run --stats`), all well
inside their Makefile budgets.

**Tests.** `tests/test_fsd_build.py`: the shipped section calls no
`Bits::count`, a checks build calls it from settle and starts with the
line, `make FSD_CHECKS=1` passes `--checks`, and a section built the
other way is built again, each seen to fail with the code under it
broken; `tests/test_server_build.py`: `--checks` reaches the build and
is refused for the IP server. With `Bits::remove_all` made to miscount
by one, `test_unlink_frees_a_file_and_refuses_what_it_cannot_remove`
passes on the shipped build and fails on the checks build, the server
ended at the call after the first commit that freed blocks. Then `make
clean`, `make kernel`, the suite on the shipped build (`uv run pytest -n
auto --dist worksteal`: 2,903 passed, 1 skipped, 2 xfailed), the CI job's
set on the checks build (199 passed, 1 skipped), the Tryst test images,
`make tryst-run-panics` and `make tryst-carried`.

### 2026-12-22 · Single-user: `boot -s`

detrytus' boot ROM has a `boot>` prompt, and `boot -s` there starts the
kernel with `a2` = 1. Init then starts root's shell before it reads
`/etc/init`, and goes on with the boot when that exits (docs/kernel.md,
The shell), as OpenBSD's does. It is the way back in from an
`/etc/init` that does not boot, which matters more once the `login` line
is on.

- **The flag goes to init in `a0`.** Init has no arguments, so argc's
  register was 0 and free. The kernel does nothing with the flag itself.
  Rejected: an argument `-s`, which Unix would use, since spawn copies
  arguments from a parent's memory and init has no parent.
- **Before `/etc/init`, not after it with parts left out.** Whatever is
  wrong in the file cannot matter if it has not been read, and the
  second half of the boot is then the ordinary one, not a copy.
- **The pipe server too**, though `/etc/init` usually decides that:
  without it a repair shell has no `|`. It is still up afterwards, on a
  disk whose `/etc/init` does not name it.
- **No password.** The one who types at the boot prompt owns the
  machine: they could as well edit the disk. A container's console has no
  size, so it has no prompt.
- **It needs `/bin/sh` and a file system that mounts.** With either gone
  init says `cannot start /bin/sh` and powers off, as it always has; the
  host's `tools/fs.py` is for that.

The tests type at a live console (`boot_typing`, tests/test_boot.py),
since the ROM asks nothing of a run with `--input`.

### 2026-12-23 · Programs in Tryst: grep, sort and ls

Tryst has a heap, `Vec`, `String`, `Drop` and print forms (detrytus
0737da9, the second part of its stage 3), and these three programs, which
its design named as the proof, are written on them. The Rust copies of all
fifteen ported programs are gone (the owner's decision); 4457dd2 is the
last commit that has them.

- **The heap's memory is `brk`'s.** Tryst's allocator asks its host for one
  function, `tryst_brk`, and its print forms for `tryst_write`: they are
  `lib/tryst-brk.s` and `lib/tryst-write.s`. `tools/fs.py` adds each only
  to a program whose compiled text names it, so one that uses neither is
  no larger. A program out of memory says so and ends, as for any panic.
- **Text is a `[Tryte]` in `tryst/trystd` now, not an address.** An
  argument, a variable and a name are views that carry their length, and
  the one address a program still handles is `argv`, which it hands to
  `env::args`. A path is copied, with its 0,
  into a buffer of its own for each call: one too long, or with a 0 in it,
  is refused there. An open file closes when its `File` goes out of scope.
  The programs before them moved to these calls. All but `fail` and
  `spin`, which call nothing, grew for it, by up to 378 trytes (`wc`, which
  prints with `write` now); none takes a page more.
- **`grep` keeps off the heap.** Its line is an array of 729 trytes on the
  stack, as the Rust's was, which saves the heap's page.
- **`sort` sorts pairs of numbers,** where a line starts and ends in one
  `Vec` of all the text: an element of a `Vec` cannot hold a borrow, and a
  `String` a line would be an allocation a line.
- **Output is written a buffer at a time,** where the Rust wrote a line at
  a time. So a complaint first writes what was listed before it, and
  `grep` writes before each read, or a line typed would wait for its
  answer.

**What differs from the Rust.** Text past ASCII: the Rust cut each tryte
to a byte, or panicked. Here `sort` orders by code point, two-tryte
characters included, and `grep` finds such a character, but not inside
another, and does not cut one in two at the 729th tryte. A character
whose second tryte is a newline's number (U+1F3D4 is -13 and 10), or a
separator's for `sort`, still ends the line or the field there, as it did
in the Rust and does in `wc`: text on the disk is one code point a tryte
(docs/filesystem.md), and what a line is belongs to the whole system.
`grep -v` no longer says an empty line after a line of exactly 729 trytes,
or a multiple. `ls` without `-a` does not look up the names it leaves out,
so it has no complaint of them.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same
boot with nothing typed; `words` is tools/benchmark.py's, `nums` 10,000
numbers):

| | Rust | Tryst |
| --- | ---: | ---: |
| `grep`, trytes | 9,390 | 3,227 |
| `sort`, trytes | 14,774 | 8,421 |
| `ls`, trytes | 18,106 | 6,153 |
| `sort words`, steps | 303,866,089 | 43,219,216 |
| `sort -n nums` | 340,764,463 | 85,752,434 |
| `sort -u words` | 305,325,642 | 45,922,285 |
| `grep ab words` | 6,419,998 | 5,752,226 |
| `grep -v e words` | 211,238,139 | 14,468,889 |
| `/bin/ls -l bin` | 2,909,208 | 1,956,930 |
| `/bin/ls bin` | 2,581,026 | 1,546,038 |

`sort` and `ls` now share the process's own page, so each takes a page
less (`tests/test_program_pages.py`).

**Tests.** `tests/test_grep.py`, `test_sort.py` and `test_ls.py` were run
on the Rust programs first; those of what differs say so.
`tests/test_trystd_tryst.py` calls each part of the library from inside a
program, a write cut short by a stop among them.

### 2026-12-23 · `fence.i` on a slot's new epoch (#278)

A hart that ran a program's page may still hold its instructions when
another program is copied into that page, so it must `fence.i` before
it runs the new one (detrytus isa.md 5.5, 7.12). Nothing showed the
missing fence: detrytus's rounds mode showed every store to code at
once, and parallel mode nearly always did, as a best effort.

- **Where: `resume`'s epoch branch, beside `fence.vm`.** Every copy of
  a program goes into a slot `claim` has just given a new epoch, so the
  hart that first sees the epoch is the one that may hold stale code.
  The alternative, a `fence.i` on every dispatch, measured about 6x
  slower on httpd under `--threads` (detrytus#203's measurements, on
  #278); this one measured free.
- **The test needs detrytus `--strict-fence-i`** (detrytus#227, pin
  4b53dc1), under which a hart keeps what it decoded until its own
  `fence.i`. `run_image` takes `options` for it. Without the fence the
  test fails at 1 hart and at 3 (program 2 runs program 1's code).
- **`words()` reruns in the debugger without the option.** It reads
  only which page each slot took, which the option does not change.
- **Measured, `make benchmark`, rounds mode, laptop, detrytus 4b53dc1:**
  145,047,183 steps without the fence, 145,047,202 with it (19 more:
  one `fence.i` per new epoch a hart sees). Host instructions, medians
  of five: 602.2M without, 600.3M with, inside the runs' spread.

### 2026-12-23 · logd, the log server (#333)

**Why.** Every service wrote to the console: nothing outlived a reboot,
and nothing bounded what was kept. The design is
docs/superpowers/specs/2026-12-18-log-server-design.md; this is its first
part, `sbin/logd` and `crates/trylog` with no user yet (svcd is the
second, `trystd::log` the third). In Rust, not Tryst: the Tryst library
has no threads or locks yet, and the two threads are the point of it.

**Decision.** Where building it changed the design:

- **`IO_LOGSET` takes an address.** An iocall carries two words, and the
  rules are four.
- **`LOG_DEFAULT` is -1, not 0.** 0 is an age, no limit, and a service has
  to be able to ask for that over an `/etc/logd` that sets one.
- **The console copy is a rule of the log,** and copies the lines as they
  were written: what reads a console already (detrytus-site's server)
  sees what it saw before.
- **Rotation renames first and deletes last.** Deleting `keep` first, as
  the design had it, stops at a file someone reads (`E_BUSY`). Renaming
  an open file is allowed, only replacing one is not, so with the renames
  done highest first no name is ever taken, and what cannot be deleted
  waits past `keep` for the next rotation.
- **`Received::Call` has the caller's process too,** which the kernel
  always gave (`a5`) and trystd dropped: the stamp needs it, and `from` is
  the thread.
- **`current` is opened for each batch** of lines, not kept: the writer
  then holds nothing of a log that is quiet, and there may be many.
- **How a file ends is looked at,** the first time and after a failure. A
  write ends at a block's end, so a full disk or a power cut can leave
  half a line, which the next line would be glued to.
- **Memory is asked for with some to spare.** A `push` that finds none
  ends the program, and init does not restart one that exits. So whatever
  a caller can make grow goes through `trylog::grow`, which first checks
  that 8 KiB would be left. The heap keeps what it has, so those stay
  there for the paths and lists logd and trystd make without asking.
- **After a dropped line, every later one is dropped** until the writer
  takes the queue. The gap is then in one place, and the count can stand
  where the lines are missing.

**Left out.** Compression, a reader tool and logs for users other than
root, as the design has it. A flush at power-off: init kills logd with
the rest, and up to 16 KiB of a log, the queue and the batch being
written, goes with it.

**Tests.** `cargo test` in `crates/trylog`; `tests/test_logd.py`, with
`tests/logc.rs` as the client, reads `/var/log` off the disk when the
machine has stopped. `tests/rcaller.rs` is for the caller's process.

### 2026-12-23 · A MemStore owns its blocks

The Tryst tests' store (`tryst/tryfs/mem.tst`) was a handle to one of
four fixed static disks of at most 729 blocks, from before Tryst had a
heap. It now holds its blocks as the Rust's does, each in a `Box`, so a
disk is any size and a test holds as many as it has memory for.

- **The stale-store check is gone with what it was for.** No store can
  take another's disk, so the turns, the panic at a stale store's next
  use and `panic_stale_discard.tst` went, and so did every `unsafe` in
  the file. `word`, which skipped the check for speed, has nothing left
  to skip.
- **The reserve's sizing is carried**, the last test that waited for
  this: `reserve_size.tst`, a 7,000-block disk in an image of its own
  (`reserve_image.tst`). Its twelve peaks are the Rust's, figure for
  figure (the ones include/layout.s cites), run 2026-12-23.
- **The memory needs nothing said.** The new image has two disks of
  7,000 pages at once, the one the calls start from and the copy a call
  is tried on; `detrytus run` gives 59,049 pages by default.

**Measured**, `detrytus run --stats`, detrytus 4b53dc1, the same tests
with the same output but for the last row:

| Image | Static disks, steps | Heap, steps |
| --- | ---: | ---: |
| lib.tst | 47,258,856,409 | 40,420,108,289 |
| sweeps_image.tst | 74,245,608,806 | 61,890,673,279 |
| model_image.tst | 46,600,548,819 | 43,185,069,415 |
| power_image.tst | 46,896,392,939 | 39,573,466,182 |
| reserve_image.tst | | 26,932,369,702 |

The file server's section and its tests compile to the same bytes: they
use the crate, not this store.

### 2026-12-23 · Programs in Tryst: ten that report, copy and move

`cp`, `date`, `df`, `dmesg`, `free`, `mv`, `stat`, `stty`, `tee` and
`uptime`, on the terms of `grep`, `sort` and `ls` (above). Their Rust went
in the same change; 7c6b385 is the last commit that has it. The tests that
were missing for them were written first and run on the Rust.

- **A call that answers in more than a0 has a symbol of its own.**
  SYS_LOG gives where the next read starts in a1, and the console's size
  comes in a1 and a2. Tryst's `extern fn` gives back one word, so
  `tst_sys2` (`lib/tryst-sys2.s`) leaves the two in memory the caller
  names. `tools/fs.py` adds it only to a program that calls it (`dmesg`,
  `stty`), as it does the heap's and the print forms' calls.
- **`os::info` is a record of SYS_INFO's words now**, as `free` and
  `uptime` ask for four of them; `uname` takes its release from it.
- **`tee` copies 6,561 trytes at a time, as `cp` does,** where the Rust
  copied 243: each write to a file copies and sums its whole block, so the
  number of writes is the cost. A read still gives what there is, so a
  line typed or piped goes on at once.
- **Only `tee` has a heap,** for its list of open files. `cp` and `mv` make
  a path in an array on the stack.

**Two tests had held only for the disk these programs made.** A program of
at most 2,187 trytes is kept in the file system's tree, and five more are
now, so the disk has five blocks more free and another tree. The assertions
stay; what they stood on is fixed instead:

- `test_httpd_sends_a_page_again_without_reading_it` compared fsd's time
  over one request and six, whose request files, kept in the tree too, were
  of two sizes: here, two shapes of tree, and 17,814 ticks between them
  that no request had cost. The file is one size now, and a request
  more for the index, unchecked, costs fsd 4 ticks at one hart.
- `test_what_was_written_before_a_disk_filled_is_not_counted_as_dropped`
  has to have the disk fill between two writes, about 40 ms in which only
  one of its three guessed times had been, at one hart. It searches for
  the time now, and fails if there is none.

What differs from the Rust: `cp`, `mv` and `date` take text past ASCII,
where the Rust panicked; and an error is written whole, where the Rust's
line held 512 bytes.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed; `big` is 59,049 trytes):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `cp` | 10,741 | 4,101 | `cp big b2` | 633,378 | 621,174 |
| `date` | 11,016 | 2,472 | `date` | 183,159 | 177,577 |
| `df` | 5,273 | 1,386 | `df` | 164,847 | 163,670 |
| `dmesg` | 3,085 | 567 | `dmesg > /dev/null` | 339,430 | 336,349 |
| `free` | 3,982 | 1,109 | `free` | 186,569 | 184,293 |
| `mv` | 8,549 | 3,551 | `mv small s2` | 300,545 | 299,501 |
| `stat` | 11,175 | 3,829 | `stat small` | 286,823 | 267,679 |
| `stty` | 4,899 | 1,306 | | | |
| `tee` | 10,442 | 4,461 | `tee t < big > /dev/null` | 8,634,397 | 765,452 |
| `uptime` | 7,170 | 2,018 | `uptime` | 201,779 | 199,917 |

`cp`, `date`, `stat` and `tee` share the process's own page now, so each
takes a page less (`tests/test_program_pages.py`). `ls` grew by 387 trytes
for the times `stat` now gives, the others of the earlier programs by at
most 96; none takes a page more.

### 2026-12-23 · svcd logs every service (#333)

**Why.** logd had no user: this is the second part of its design, in
which a service is logged with nothing in its file.

**Decision.** `sbin/svcd/log.rs` opens the service's log at each start and
lends it to the spawn as svcd's own standard output and error.

- **The wait is 2 seconds, once, at boot.** init starts logd before svcd
  but does not wait for `/dev/log`. Measured (detrytus 4b53dc1, 1 and 3
  harts): as `/etc/init` ships the first look finds it, 20 to 33 ms after
  the program started; with logd listed after, 0.29 to 0.48 s. A wait at each
  start would hold up svctl's calls, which svcd answers in turn.
- **The descriptor is `FD_NOINHERIT`,** so a service has its log as 1 and
  2 only, and logd hears `NOTE_CLOSED` when the last process with it ends.
- **A handle's rules are set once** (logd). The service holds the very
  handle svcd set them on, so one that is broken into could else lift its
  limits and fill the disk. Once, not "root only", so that it holds for
  the handle whoever has it; a service that is root, as sshd, can still
  open `/dev/log` anew.
- **A service called `logd` has no log:** it would write in logd's own.
- **svcd kills itself if it cannot take 1 and 2 back,** as with its groups:
  its messages would go to a service's log for good.
- **What is wrong with the log never stops the service.** A number that is
  none is the default, said; a log that will not open is the console, said.
  A flag that is neither 0 nor 1 does make the file bad, as
  `svc.disabled` always has.
- **trysvc gives the numbers as text.** `trylog::number` reads them, as it
  does `/etc/logd`'s, and logd alone holds the ranges.

**What moved.** httpd's, sshd's and dhcp's lines are no longer on the
console. `log.console=1` brings a service's back, unstamped, which
detrytus-site relies on for httpd.

**Left out.** A new descriptor for the services that outlive a logd.

**Tests.** `tests/test_svcd_log.py`, with `tests/svcsay.rs` and
`tests/svcset.rs` as the services; the keys in `tests/test_svcd.py`, with `tests/svcparse.rs`.

## 2026-12-23 · Programs in Tryst: `whoami`, `id`, `chown` and `ps`

`bin/whoami`, `bin/id`, `bin/chown` and `bin/ps` are Tryst, over
`tryst/trystd/users.tst`: a process's ids, and the names for them.

**A lookup gives a row, not a line's text.** Tryst takes no borrow as a type
argument, so there is no `Option[[Tryte]]`. A `Table` holds a file's text, and
a `Row` where a line is in it, which `field` turns into text on demand. No
line is copied, and each file is read once: the Rust `id` read /etc/group
again for each group it named, which is what its steps went on.

**An id is what the Rust takes for one:** digits, with a `+` before them or
not, to 4,294,967,295. `login`, `su` and `sshd` still read these files with
the Rust. Two differences are left:

- The Rust drops a CR at a line's end; this does not, and nor does Unix.
- **A name with a single character from U+0080 to U+00FF is no one's to the
  Rust.** It is one tryte on the disk and not UTF-8, so two such names would
  read alike there, and the line is skipped. These programs compare trytes,
  and take it as any other name.

**`ps` writes a row at a time and finds the ids once.** Written 243 trytes
at a time, a row could be cut by what others say on the console. Now only
one over 243 can, which takes a user name of some 200. Going through
/etc/passwd again for each process cost less while they all ran as root, on
its first line, and far more when they did not. Steps, with 100 users more:

| `ps` | Rust | again for each | once |
| --- | ---: | ---: | ---: |
| all root's | 736,513 | 347,131 | 527,512 |
| and 12 jobs of the last user | 935,678 | 3,238,794 | 744,483 |

With `whoami` out of Rust, two tests need another small Rust
program to build: `test_path_independent_builds.py` and
`test_rust_work.py` build `bin/rfact` where they built `bin/whoami`.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `whoami` | 11,491 | 4,515 | `whoami` | 265,118 | 261,275 |
| `id` | 15,716 | 5,961 | `id` | 308,206 | 265,805 |
| | | | `id nobody` | 417,043 | 353,567 |
| `chown` | 13,906 | 5,973 | `chown nobody small` | 426,334 | 414,456 |
| | | | `chown 5:6 small` | 336,027 | 333,541 |
| `ps` | 13,253 | 5,952 | `ps` | 374,356 | 342,417 |

Each shares the process's own page now, so each takes a page less
(`tests/test_program_pages.py`).

### 2026-12-23 · `trystd::log`, and ntpd's own log (#333)

**Why.** The third and last part of logd's design: a log for a root
program that svcd does not start.

**Decision.** `trystd::log` is the two calls, `open` and `set`, which svcd
now makes through it too. `set` has the console copy with the design's
three rules, as svcd sets that.

- **ntpd opens its log for each line.** It has a line at its first step and
  at a big one, and after three rounds with no answer. So it needs no wait
  for logd at boot, and finds one that was started again, which a service
  holding its descriptor does not.
- **What cannot be logged goes to the console,** with no word on why.
- **`ntpd -q` and `-n`, and "setting the clock: not allowed", stay where
  they were:** they answer whoever started them. A daemon that root types
  at the shell is a daemon still: that nobody answers it is in the log.

**Left out.** A line for each small step, which would be one every 17
minutes; `log` in Tryst's trystd, until a program there wants it.

**Tests.** `tests/test_ntp.py`; `tests/test_svcd_log.py` for svcd's use.

## 2026-12-23 · Programs in Tryst: `find`, `diff` and `less`

`bin/find`, `bin/diff` and `bin/less` are Tryst. `less` brought
`tryst/trystd/console.tst`, a descriptor for the console and its keys, and
`io::is_terminal`.

**A pattern, a line and a search are trytes.** The Rust ones worked in
octets. So `find -name 'h?'` finds a name with a euro sign, `diff` tells apart
two characters 256 from each other, and `less` shows and finds both. A
character past 9,841 is two trytes on the disk. `?` and `[...]` take a tryte,
so such a character needs two of them; `less` gives the first no column,
since the console prints nothing for it.

**A key in `less` is a tryte.** The Rust had an enum of keys. Here an arrow
is the control character that does the same (Up is Ctrl-P), and Home and End
are numbers below 0. (A character typed past 9,841 reaches a reader cut to a
tryte, which may be below 0; `less` takes that for no key.) With the enum the
program was 10,260 trytes, a page more than it takes now.

**Two differences on `less`'s last row.** `(END)` is cut to the screen's
width as the file's name is, and a search being typed no longer has reverse
video turned on and off before it, which showed nothing.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed). `a` and `b` are 400 lines with 25 lines written over;
`less a` is a session of Space, G, a search and q on 24 rows of 80:

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `find` | 12,019 | 7,824 | `find /` | 1,993,931 | 1,868,320 |
| | | | `find / -name '*s*'` | 2,001,134 | 1,977,308 |
| `diff` | 15,407 | 8,121 | `diff a a` | 666,621 | 638,437 |
| | | | `diff a b` | 1,199,999 | 900,318 |
| | | | `diff -u a b` | 1,435,502 | 982,889 |
| `less` | 15,028 | 9,735 | `less a > z` | 399,610 | 397,370 |
| | | | `less a` | 954,025 | 942,324 |

Each shares the process's own page now, so each takes a page less
(`tests/test_program_pages.py`). `less` has 108 trytes left before it takes
one again.

## 2026-12-23 · Programs in Tryst: `kill`, `sleep`, `xargs` and `top`

`bin/kill`, `bin/sleep`, `bin/xargs` and `bin/top` are Tryst. They brought
`tryst/trystd/signal.tst` (names, and `kill`), `process.tst` (`run`: start
a program and wait for it), and in `time` and `os` the clock in ticks, a
wait until it reaches a time, the load averages and a hart's use of its time.

**`process::run` takes the kernel's own argument block,** strings each ended
by a 0, not a builder as the Rust's `Command`. `xargs` makes that block once,
cuts it back to the command and its ARGs for each run, and copies each
word once. It looks a name up in `$PATH` as `Command` does. Descriptors of the
child's own, stopping and the signal that ended it wait for a program that
needs them, the shell most likely.

**Time in a `DWord`.** `sleep` counts nanoseconds in one, so the wait is a
sum and not seconds and a rest, and `top`'s shares need no halving to stay in
a word. `top` keeps the last screen's sample whole and takes the differences
as it draws.

**Differences.** `xargs` takes any character: the Rust read its input as
UTF-8 and so refused any past ASCII (`stream did not contain valid UTF-8`). `top` says every state in `ps`'s words, where it had `?` for a
stopped process and some others. `kill -l` exits with 1 if its output fails.
`sleep` reads the real clock again after an hour of ticks at most, where the
Rust did after 35 minutes.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed). `words` is 1,000 words of 9 letters and `big` 9,000,
which takes two runs:

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `kill` | 8,802 | 4,317 | `/bin/kill -l` | 310,244 | 285,063 |
| | | | `/bin/kill -USR1 99` | 331,250 | 342,972 |
| `sleep` | 5,334 | 2,040 | `sleep 0` | 212,739 | 232,922 |
| `xargs` | 15,193 | 5,700 | `xargs fail < words` | 1,790,716 | 1,957,318 |
| | | | `xargs fail < big` | 12,365,024 | 13,713,102 |
| `top` | 12,518 | 6,933 | `top -n 1` | 397,454 | 404,594 |

`xargs` and `top` share the process's own page now, so each takes a page
less (`tests/test_program_pages.py`).

## 2026-12-23 · Programs in Tryst: `sh`

`bin/sh` is Tryst, the largest program ported so far. It brought to
`tryst/trystd` a module `fd` (copies, pipes), an environment that changes
(`env::Environ`), waiting for a child with all the ways it can end or stop,
process groups (`process`), signals sent to a group and caught (`signal`,
`lib/tryst-catch.s`), the console's foreground (`console`) and the calls on
directories and the umask (`fs`).

**Tokens are ranges of the source.** The Rust's words were trees of boxed
pieces. Here the lexer gives each token its start and end in the text, and
the parser and the expansion take the text with them. A function keeps its
own text and tokens, and is parsed again at each call, which needs no copy
of a tree.

**No stack of its own.** The Rust moved to 177,147 trytes of heap as it
started. The kernel now maps a stack's pages as the program reaches them, so
the shell recurses on its own: 9 pages of RAM at the first prompt, not 19,
and 16, not 21, with 39 function calls nested.

**Built-ins are a list and a chain.** Tryst has no function pointers, so
`any_name` holds the names, for Tab and for the question whether a word is
one, and `call` compares them in turn. A test holds the two to the same names
(`tests/test_shell_scripting.py`).

**Why a program did not start is said after the redirections end,** as in the
Rust. Said before, `nope 2>&1 | cat` wrote it to a pipe whose reader never
starts, and it was lost. So `nope 2> f` says it on the console, unlike other
shells.

**Three faults the Rust had too,** found in review and fixed here, each with
a test:

- `hello | wc $(true)` at the prompt hung. The pipeline inside `$( )` set the
  outer job's programs going and forgot them, so the one started after it
  stayed stopped. A substitution now sets the outer job going itself, before
  it runs, as it may read from it (`hello | echo $(upper)`), and what starts
  after it starts going.
- `echo a b | upper $(hello | cat > o) | wc` lost its input. Each pipeline
  ended by closing every descriptor it did not know, the outer one's pipe
  among them. That sweep is gone: `start_all` closes what it opened.
- `wait %1` went on to the job that took the ended one's place in the list.

**`trystd::pattern`** is what the shell and `find` match names with, and
`process::search` is the walk along `$PATH` the shell shares with `xargs`.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot with
nothing typed). The image is 73,761 trytes, 105,877 in Rust, and takes 4
pages past the process's own, not 5. `loop` counts to 200 with `while [ ]`
and `$(( ))`, `for` makes ten `$(echo $i)`, and `fact` is `fact 8` by
recursion through `$( )`:

| Steps of | Rust | Tryst |
| --- | ---: | ---: |
| the boot, to `exit` | 521,310 | 509,763 |
| `echo a b c` | 262,293 | 266,139 |
| `echo /bin/*` | 777,821 | 862,377 |
| `hello` | 203,225 | 210,491 |
| `ls bin \| sort \| wc` | 2,114,379 | 2,085,125 |
| `loop` | 7,267,017 | 6,656,257 |
| `for` | 4,365,164 | 4,400,275 |
| `fact` | 3,437,230 | 3,505,711 |

Long values cost more. With 4,096 characters in `x`, the steps a character
are 117 for `y=$x` (53 in Rust), 180 for `export Y=$x$k` (107), 125 for `: $x`
(79) and 9 for `y=${#x}` (none: it copied nothing).

## 2026-12-23 · The assembly servers go straight to Tryst

**Decision (owner).** `init`, `consd`, `piped`, `netd` and `diskd` are
ported from assembly to Tryst, with no Rust version between (#226). This
replaces the part of the language tiers (2026-12-06) that sent them to Rust
first.

**Why.** The Rust step was chosen when Tryst could not hold a server and
ipd's port had shown that Rust could. The file server is Tryst now, smaller
and faster than its Rust was, so a Rust port of these five would be about
2,200 lines written to be replaced.

**What does not change.** One server for each pull request, smallest first
(`diskd`, `netd`, `piped`, `consd`, `init`), and each keeps its protocol
exactly: the messages, the error answers and the signals, held by the tests
that cover it today. The IP server moves to Tryst from its Rust, once
Tryst has an octet layer to read its frames with (#371). What only
assembly can do in a server's start stays assembly, as in `servers/fsd`.

## 2026-12-23 · The disk server in Tryst (#226)

`diskd` is Tryst, `tryst/diskd`, the first server to go there from
assembly. Its protocol is as it was. `servers/diskd/diskd.s` keeps the
start code, the panic and `dk_receive`, since `SYS_RECEIVE` answers in six
registers; every other call answers in `a0` alone and is `builtin::sys`,
in place. The calls that wait and the command in flight are modules of
their own (`queue.tst`, `flight.tst`) with tests that need no kernel: a
process that ends with a command in flight, and another given its number,
is a case no test on the machine reaches.

**The device's registers are plain loads and stores through a pointer.**
The compiler keeps every store, and never reuses a load through a pointer,
but it drops a load whose result nothing uses. The disk server has none of
those; a server that reads a register only for what the read does needs
more. This is from the back end (`rust/tc/src/alloc.rs`), as detrytus'
docs/tryst.md says nothing of it yet.

**Each Tryst server has its own `tryst_panic`.** The compiler calls it by
its bare name, and the image has one symbol table, so the disk server's
panic would have jumped to the file server's address, in a process with
other code there. `tools/server.py` puts the name under the server's prefix
(`fs$tryst_panic`, `dk$tryst_panic`).

**The queue is on the stack,** a local of `serve`, not in statics, so that
the server's state is reached without `unsafe`. It is 2,241 trytes of the
9,840 the first page's lower half has, and the build checks that the
deepest call fits; the server maps no other stack page.

**Measured** (one hart, a lone client, steps a call, the server's and the
caller's):

| | Assembly | Tryst |
| --- | ---: | ---: |
| `IO_READ` | 3,452 | 3,500 |
| `IO_WRITE` | 3,454 | 3,504 |
| image, trytes | 2,728 | 1,412 |

The image had the queue's 2,187 trytes of tables in it.

## 2026-12-23 · The network server in Tryst (#226)

`netd` is Tryst, `tryst/netd`, made as `tryst/diskd` is, and its protocol
is as it was, down to the order in which a call is checked: the handle, the
length, the link. `servers/netd/netd.s` keeps the start code, the panic and
`nt_receive`. The calls that wait (`queue.tst`, one for sends and one for
receives), the send in flight (`flight.tst`) and the frame that has come
(`arrival.tst`) are modules with tests that need no kernel.

**No register is read only for what the read does,** so the loads the
compiler may drop (the disk server, above) are none of this server's.

**No fences, as before.** detrytus' docs/platform.md asks for a fence
between a frame and the command that hands it over when harts run in
parallel. The assembly server had none and neither has this one, nor the
disk server: to be settled for both at once, not inside a port.

**A process's own sends are dropped when it ends, and no test on the
machine sees it:** the unit tests cover the queue and the flight, not that
`notice` tells them. A process's number comes round again only after every
other has been used, when a send is long over; a read can wait that long,
and `tests/test_net_ended.py` has one do so.

**Measured** (one hart, a lone client, a loopback link, realistic
latency, steps a call, the server's and the caller's):

| | Assembly | Tryst |
| --- | ---: | ---: |
| address | 2,074 | 2,093 |
| listen | 1,844 | 1,955 |
| send, 25 octets | 3,049 | 3,308 |
| send, 1,514 octets | 3,515 | 3,774 |
| send and receive, 25 octets | 5,322 | 5,718 |
| send and receive, 1,514 octets | 5,788 | 6,184 |
| image, trytes | 3,758 | 2,192 |

The extra 7 to 9% of a send is calls between small functions and the
registers they save. A listener kept as a number and not an `Option`, and
a queue not asked when it is empty, took 28 steps off a send together, and
were not worth the plainer code. The image had 2,934 trytes of tables in it.

## 2026-12-24 · The drivers fence RAM against their devices (#279)

detrytus isa.md 5.5 orders a hart's RAM accesses against a device's
registers only by a fence, and neither driver had one. Each now gives a
command (`fence rw, o` first) and reads a status (`fence i, rw` after)
through one function each, and through nothing else. The issue asked for
`fence o, w` after a command too, before its buffer is used again: neither
driver uses one again before it has read the status that says the command
is done, so the fence there does. The IP server, which the issue names,
touches no register: its frames go by calls to the network server.

**It mends nothing that can be seen today.** Rounds mode orders
everything, and parallel mode takes one lock for every device access,
which is more than the ISA promises (detrytus docs/platform.md, Fences).
So no run can test it, and `tests/test_driver_fences.py` reads the code.

**The kernel needs none.** Of its own device writes, those that ring or
start another hart are the ones with something in RAM to find, and that
hart takes the kernel lock before it looks.

**In assembly, for want of a word in Tryst,** whose only fences come with
its atomics and are of `r` and `w`, not of device accesses. The compiler
copies a small function into its caller, but not one that calls assembly,
so each access costs two calls. A `builtin::fence` would make that one
instruction; it is the language's to have, and the owner's to decide.

**Measured** (one hart, a lone client, steps a call, the server's and the
caller's):

| | Before | After |
| --- | ---: | ---: |
| `IO_READ` | 3,500 | 3,544 |
| `IO_WRITE` | 3,504 | 3,548 |
| send, 25 octets | 3,308 | 3,374 |
| send and receive, 1,514 octets | 6,184 | 6,351 |
| `make benchmark` | 147,632,823 | 147,768,230 |

The benchmark's is 0.09% more. A fetch of 1,476,822 octets from httpd is
within its noise: three runs of each, 7.7 to 10.8 a second after and 7.0
to 10.4 before.
