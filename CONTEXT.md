# CONTEXT.md

What trylobite's terms mean. The decisions behind it, and why they were
made, are in [`docs/decisions/`](docs/decisions/), a file each, named by
date and title: list the directory to see them all, and search it for a
symbol, an issue number or a word before you undo something.

When you make a decision someone might later want to undo, add a file
there, `YYYY-MM-DD-a-short-title.md`, starting `# YYYY-MM-DD · A short
title`. Refer to another decision by its file name, never as "above" or
"the previous entry". When a decision replaces an older one, add a line
under the older one's title: `Superseded by [title](file.md).`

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
  (`tryst/kernel/ipc.tst`). A caller whose process is stopped
  or held is in them and counted, but `receive` does not take its call
  until it goes on (`signal::halted`).
- **Checks build**: the file server and the kernel's Tryst built with
  their debug asserts (`FSD_CHECKS=1`, which make and pytest read;
  `--checks` to `tools/server.py` and `tools/kernel.py`), which every other build leaves out entirely: the checks too
  costly for every call of the shipped server, such as `Fs::settle`'s
  counts of the block sets. A section built so says it on its first line
  (`CHECKS_LINE`); CI's `fsd-checks` job runs the file system's and
  the kernel's tests on it.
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
  server's own number for what it gave (`tryst/kernel/desc.tst`).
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
  exact model on the host (`crates/trynum/src/float_host.rs`), which is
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
  (`tryst/kernel/signal.tst`, `tell_servers`).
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
  `FS_SLOT_CAP` (1,092) items; none on the disk
  (`servers/fsd/fs_find.s`,
  `docs/decisions/2026-12-06-slot-arrays-for-fsds-leaves-a-prototype-for-201.md`).
  `fs_find` binary-searches it, and walks a leaf of more items.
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
  is dropped (`tryst/ipd/tcp.tst`, `count`, `reserved`).
- **Live entry**: entry 0 of the root table, kind `RT_LIVE`: the
  filesystem's tree.
- **Lookup, server**: a server is a process that answers others' calls
  and registers a name (`SYS_REGISTER`); a client finds it with
  `SYS_LOOKUP` and checks its protocol version (`names.tst`).
- **Notice**: what `receive` gives from `FROM_KERNEL` instead of a
  call, before any call: `NOTE_INTR`, `NOTE_IRQ`, `NOTE_ALARM`,
  `NOTE_CLOSED`, `NOTE_SIGNAL` and `NOTE_ENDED`, in that order
  (`take_notice`, `tryst/kernel/ipc.tst`). A server ignores
  any it does not know.
- **Piece**: what a program prints, written into an `io::Line` by
  `emit` or the `say!` family without `core::fmt`: text, a number, an
  `&io::Error`, or a format value of `io::form` such as `Pad0`
  (`io::Piece`, docs/rust-subset.md, Printing).
- **Process record**: a slot's words, at the `PCB_` offsets in
  `include/layout.s` (`Proc`, `tryst/kernel/proc.tst`).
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
  filesystem's block *reserve* above (`desc.tst`, `Held`).
- **Ring (TCP)**: one of a connection's two buffers in the IP server,
  `TBUF` (four pages, 78,732 octets) on its heap, whose octets start at
  `tstart` or `rstart` and run on past the end to its start; `Tcb::tx`
  and `Tcb::rx` give where some are as at most two pieces
  (`tryst/ipd/tcb.tst`, `Ring`). An entry's pair is taken the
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
  (`include/layout.s`; `RunAs` in `tryst/kernel/cred.tst`).
- **Run-as user**: the ids a child starts as in place of its parent's,
  set by `RunAs::give` (`tryst/kernel/cred.tst`) for a caller whose effective user is root:
  `spawnw` names the user, effective and saved, in `a5`; `spawnas` names
  the group and the real ids as well, in a run-as record. The file
  server applies a setuid or setgid bit this way, always with `spawnas`,
  and the ids a root client names with `FS_SPAWNAS`.
- **Sealing**: filling in a node's `N_SEQ` and `N_SUM` before it is
  written (`node::seal`); the commit seals new nodes children first, so
  each parent can record its child sums (`Fs::seal_tree`).
- **Send ring, sender**: the IP server's second thread and what it
  takes from the first (`tryst/ipd/tx.tst`): TCP's frames, built in two
  block windows by the server's thread and put on the wire by the sender,
  which waits for the network server in its place. The two share only
  the ring and its `Tx` record, with no lock (one writer and one reader
  each way); the `Server` record stays the first thread's alone. The
  sender sleeps in `receive`, woken by `notify`, so the machine still
  powers off (docs/kernel.md, The network).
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
  (`file_as` in `tryst/kernel/spawn.tst`).
- **State times**: where a slot's time went, by kind of state
  (`PI_SYS`, `PI_READY`, `PI_IDLE`, `PI_CALL`, `PI_FUTEX`, `PI_OTHER`, with
  `PI_CPU`), counted by `Proc::enter` as the slot changes state; of
  `PI_SYS`, its waits for the kernel lock, `PI_LOCK`, counted by `ktrap`;
  and each hart's lock waits, `HI_LOCK` (docs/kernel.md, Processes and
  Harts).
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
- **svcd**: `sbin/svcd/main.tst`, the supervisor `/etc/init` starts as root.
  It starts each service with all its user's ids through `FS_SPAWNAS`,
  changing only its own environment and supplementary groups around the
  call, so that no service may signal it, and starts again one that
  faults, `RETRIES` (3) times at most (docs/kernel.md, Services).
- **svctl**: `sbin/svctl/main.tst`, which lists the services and asks svcd to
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
  host tool and its tests (`crates/tryfs`), and its port to Tryst, which the
  file server and fsck run (`tryst/tryfs`), kept in step by hand.
- **service**: trystd's service-file reader in Tryst
  (`tryst/trystd/service.tst`), shared by svcd and svctl so that what one
  starts and the other reports cannot disagree about a file (`check`, `next`,
  `value`, `valid_name`, `GRACE`, and `change` for svctl's edits).
- **trynum**: the ternary number types as one `no_std` crate,
  `crates/trynum`: `Trit`, `Tryte`, `Word` and `DWord` for ordinary
  values, `B32` and `B64` for binary algorithms (docs/rust-subset.md,
  the integer rule), and `Float`. On detrytus `Word`'s operations are the machine's
  builtins; only its `sys.rs` knows the target.
- **trysys**: the system calls of trylobite's Rust as one `no_std`
  crate, `crates/trysys`, over trynum's `Word` and the entry
  `syscall` in `lib/rust-sys.s`: a call's number and arguments go as
  six whole words at `tp`, and a0 to a5 come back there (#241). The
  Rust fsd and the Rust ipd made their calls through it; trystd does.
- **Twin, `_w` form**: the ternary-typed form of a library function,
  field accessor or constant whose old form has a binary integer in it
  (`process::id_w` beside `process::id`). Both have their own bodies
  until #223 moves the programs, deletes the old form and renames the
  twin back
  (`docs/decisions/2026-12-09-trystd-and-the-small-libraries-on-trynum.md`).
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
  `rcv_shift` in `tryst/ipd/tcb.tst`). A SYN's own window is never
  scaled.
- **wwwroot**: a directory `httpd` serves a site from: the default
  site's (`wwwroot=`, `/var/www` if not given) or a vhost's. `tools/fs.py
  www` puts the repository's `var/www` in `/var/www`.

---
