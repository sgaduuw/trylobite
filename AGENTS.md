# AGENTS.md

Instructions for AI coding agents working on trylobite. Read this before
your first change. [`docs/decisions/`](docs/decisions/) records why
things are the way they are, a file for each decision, named by date and
title: search it before you change something that looks odd, and add a
file when you make a decision of the same weight
([`CONTEXT.md`](CONTEXT.md) says how). Do not read it whole.
`CONTEXT.md` is the Glossary, which defines the domain terms: a change
that adds a term or changes what one means updates it.

[`docs/kernel.md`](docs/kernel.md) is the reference: the memory map,
every system call, each server and its protocol, and the shell.
[`docs/filesystem.md`](docs/filesystem.md) is the disk format. A change
to any of those updates the document in the same pull request; the
README is the front page and only needs a change when what it shows
(its sessions, the list of servers) stops being true.
[`docs/roadmap.md`](docs/roadmap.md) says where trylobite is going
(self-hosting, packages, static programs) and the decisions that shape
it; check a change of direction against it.
[`docs/rust-subset.md`](docs/rust-subset.md) is the Rust trylobite code
may use: new code stays within it. The suite enforces it with a ratchet
(`tools/subset.py`, `tests/test_rust_subset.py`): a count over the
baseline fails, and so does one under it until
`uv run python tools/subset.py --update` lowers the baseline in the
same change.

## What this is

A microkernel in detrytus assembly. The machine, its specification
(`docs/isa.md` in the detrytus repository) and its emulator, assembler
and debugger live in [sgaduuw/detrytus](https://github.com/sgaduuw/detrytus).
When the kernel needs something the machine lacks, or a spec rule is
unclear, that is a detrytus change, made there, not worked around here.

## Tooling

```sh
tools/install-detrytus
uv sync
make kernel      # kernel/trykern.s, the kernel's Rust, kernel/kernel-tryst.s, its Tryst, and the Tryst servers (servers/fsd/fsd-tryst.s, servers/diskd/diskd-tryst.s, servers/netd/netd-tryst.s, servers/ipd/ipd-tryst.s, servers/piped/piped-tryst.s, servers/consd/consd-tryst.s, servers/init/init-tryst.s)
uv run pytest    # builds both itself first
FSD_CHECKS=1 make kernel     # the fsd (Fs::settle's counts) and the kernel's Tryst with their debug asserts in
FSD_CHECKS=1 uv run pytest   # the tests against those (CI's fsd-checks job runs the file system's and the kernel's)
uv run ruff check tests tools
uv run ruff format --check tests tools
make tryst-test  # tryst/tryfs (crates/tryfs in Tryst), tryst/fsd (its file server), tryst/diskd (the disk server), tryst/netd (the network server), tryst/ipd (the IP server), tryst/piped (the pipe server), tryst/consd (the console server), tryst/init (init) and tryst/octets (binary data: fields, a 32-bit value, the checksum), their tests built by detrytus tryst and run on the emulator
detrytus run demo.s --ram-pages 81
make BLOCKS=243  # disk.img: the kernel in its boot blocks, bin/ in /bin, sbin/ in /sbin (Makefile)
printf 'hello\nls bin\necho a b | upper\nexit\n' | detrytus run --max-steps 18000000 --input - --disk disk.img
make run         # the shell on detrytus' default 59,049 pages with that disk and the network
make benchmark   # time the emulator: 3 Rust programs sorting 10,000 lines
make fsbench     # the file server's steps on #201's workloads: create, ls and lookups of 2,000 names
make httpbench   # httpd under concurrent load from the host (tools/httpbench.py, HTTPBENCH=options)
                 # huge1/huge4 (150 MiB, opt-in, minutes a run, never in CI) need a disk built for them:
                 # make BLOCKS=8400 DISK=disk-huge.img httpbench HTTPBENCH="--workload huge1"
make clean-rust  # remove this checkout's Rust build directories (1.9 GB, in $TMPDIR)
```

The scripted run names a budget because it is past detrytus' default 10
million for a scripted run: 14,407,107 steps (detrytus `--stats`, one
hart, a fresh `make BLOCKS=243` disk, 2026-12-04, with 6 kernel code
pages), 10,225,842 on another such disk with the `/sbin/svcd` line taken out
of `/etc/init`. The difference is svcd's boot and the services it starts
(`docs/decisions/2026-12-01-svcd-daemons-as-their-own-users.md`);
18 million leaves about a fifth to spare.

`demo.s` is the multi-hart demo (init starts ping and pong); `shell.s`
is the shell build (init starts the servers, then the shell), which CI also runs with a disk made by `tools/fs.py`.

The `detrytus` command is detrytus' Rust tool, installed with cargo at
the commit `detrytus.rev` pins. Move the pin by writing a newer commit
of detrytus' `main` there, in its own commit, reinstall, and run the
tests. CI downloads that commit's published binary, and builds it when
there is none, as for the first minutes after a push
(`docs/decisions/2026-12-24-ci-downloads-detrytus.md`). The tests are Python but drive the binary as a subprocess
(`tests/kernel.py`): `asm` builds a kernel, `run` runs it, and a
`debug` script reads memory afterwards with `xp`. If something about
the machine looks wrong, that is a detrytus change, made there.

The Rust that builds the kernel's crate and the programs is pinned to
an exact release in `rust-toolchain.toml`, so that a build, and `make
benchmark`'s step count, is the same on every machine. Move it in its
own commit, and give the benchmark's step count before and after.

Rust is built in directories of the temporary directory named for the
checkout (`tools/toolchain.py`, `work_dir`), about 1.9 GB each, which
nothing removes: run `make clean-rust` before removing a worktree. (The
older `trylobite-rust-<uid>*`, `trylobite-kernel-<uid>` and
`trylobite-fsd-<uid>` directories, with no checkout digest in the name,
are not used any more and can be deleted, and nor are a checkout's
`trylobite-fsd-*` and `trylobite-ipd-*` ones since the file server and
the IP server stopped being Rust, which `make clean-rust` still removes.)

Judge each check by its exit status, run on its own, never through a
pipe.

## Conventions

- **Every shared number is in `include/layout.s`**: addresses, page
  numbers, page-table flags, system-call numbers, process-record offsets.
  The firmware, the kernel, user programs and tests all read them from
  there; never repeat one as a literal.
- **Failures are negative, and tested by sign or by name.** A system
  call whose result is a status or a non-negative value reports failure
  with a negative number named in `include/layout.s` (`E_...`,
  `GETC_NONE`). Return those names, and compare with them or test the
  sign; never write a bare −1, which on a balanced machine is an
  ordinary value. A call whose result can be any word cannot also carry
  a failure in it: give it a separate status, as `wait` gives an exit
  code in `a1` and `recv` a message, or no failure at all.
- **Labels are run addresses.** Each kernel and user section is loaded
  at a physical address and runs at a virtual one
  (`.section NAME, LOAD, RUN`), so every label is the address the code
  sees at run time: `li label`, `la label` and the debugger all agree.
  Keep that true for any new section.
- **gp reaches the globals.** Every section that addresses data sets
  `.gp` (`include/kernel.s` for the kernel, the top of each program),
  so `la` is one instruction and `lw rd, name` / `sw rs, name` reach a
  global with no address register. The kernel's `gp` is `kgp`, loaded
  at entry and in `ktrap` right after the process's `gp` is saved; a
  process starts with `gp` at `USER_GP`, which `spawn` sets. Never
  change `gp` anywhere else.
- **Register discipline in the kernel**: `s0` is the current process's
  record from trap entry to `resume`, `s1` another process's, and `tp`
  this hart's number (the kernel cannot read `hartid`, a ring +1 CSR).
  Each helper says what it clobbers in its header comment; helpers that
  call others save `ra` on the kernel stack.
- **An ended process keeps its record until its parent waits.** Its
  pages go back at once, but its slot stays `ST_ZOMBIE`, with how it
  ended in its saved `a0` and `a1`, until `wait` reaps it or the parent
  ends (init's stay once it has died, `down.rs`). A program that spawns in
  a loop must wait for its children, or run out of the table's `NPROC`
  (243) slots.
- **Hart 0 handles hot-plug.** It is the hart controller's event hart and
  can never be removed. A hart asked to go only stops itself in `pick`,
  where it holds no process: anything it ran is back in the table.
- **A thread is a slot with another's address space.** `PCB_SPACE`
  names the process whose pages, descriptors and children a record has
  (itself for a process): reach those through `Proc::space()`
  (`mem::user_at`, `desc.rs`, `brk`, `window`), never the thread's own
  record, whose page fields are empty. A process's pages go back only
  after its last thread (`PCB_THREADS`), which `rk_release` and
  `thread::end` see to (docs/kernel.md, Threads). In trystd, `tp`
  points at each thread's own six words (`lib/rust-sys.s`, `syscall`;
  a signal handler gets six more of its own, `signal_words`), and
  library state threads share sits behind a `sync::RawLock` (the heap,
  standard I/O).
- **One kernel lock.** Every path from trap entry to `resume` runs
  holding it (`kernel/lock.s`), and so may touch any kernel data,
  including the one kernel stack. Code before `klock_take` touches only
  the trapping process's own record and its hart's own counters
  (`hart_ran`, `hart_user`, which only that hart writes).
- **Physical memory is reached through the direct map**
  (`physical + DMAP`). Never free a page while it is part of the active
  address space: switch `ptbr` away first, as `release` does.
- **A reused ASID needs a `fence.vm` on every hart.** A process's ASID
  is its slot number plus 1. Spawning into a slot starts a new epoch for
  it, and each hart flushes the ASID in `resume` the first time it runs
  that slot in the new epoch.
- **`NPROG` belongs to the build**, not to `include/layout.s`: each
  top-level file (demo, shell, tests) states how many programs it adds.
  Program images sit in pages from `P_PROG0`, and the free pages start
  after the last. **RAM size belongs to the machine**: the kernel reads
  it at boot (`page_init`), so no build names one; tests choose it with
  `ram_pages=` (`build()`'s default, 40, or `SHELL_RAM_PAGES`, 243, for an
  assembled file such as `shell.s`).
- **Program 0 is init.** The kernel starts it and nothing else. In
  `demo.s` it is `examples/demo-init.s`; in `shell.s` it is `tryst/init`, started
  by `servers/init/init.s` (labels `init_`, the section's `init$`),
  which starts the servers from its table `SERVERS`, waiting for each
  to register: the console, disk and file servers always, then those
  `/etc/init` names (pipe, network, IP in the repository's `etc/init`,
  which `make` puts on the disk, and all of them when there is no such
  file), then the programs it names, then the shell, `/bin/sh` from
  the disk (`bin/sh/main.tst`, through the file server, as the programs), as
  process 7 with the default list; it exits when the shell does, and starts again a
  server that ends (with what needs it), a program or a shell that
  faults, at most `RETRIES` (3) times each (docs/kernel.md, The
  shell). A server init must start is still a program of the image:
  `/etc/init` only chooses among `SERVERS`. A test may give init a
  shell of the image instead (`INIT_SH`, `tests/test_init.py`). The shell finds
  the servers with `lookup(LOOKUP_NOW)`; the programs it runs start at
  process 8. Tests build their own init with `run(init, ...)`, which
  starts the servers they ask for first (`tests/kernel.py`, `SERVERS`);
  `bin_disk(etc_init=...)` gives a `shell.s` test its own `/etc/init`,
  and `bin_disk(services=...)` its own `/etc/svc.d` (`tests/test_svcd.py`).
  Each program line runs in a process group of its own, which init ends
  with it, so `sbin/svcd`'s services go with svcd.
- **A new program goes in `bin/`, on the disk**, unless another program
  spawns it by number (ping, pong and the servers) or the kernel
  starts it (init); the shell is one too (`bin/sh/main.tst`). The programs
  of `bin/` are Rust, but for those with a `main.tst`, which are Tryst
  (below). A Rust one is `no_std` (detrytus `docs/rust.md`), over **trystd**, the system library in
  `crates/trystd`: a crate every Rust program depends on, with std's
  names for files (`fs`), standard I/O (`io`), arguments (`env`), child
  processes (`process`), sockets and the IP server's setup (`net`), the
  kernel's reports on the machine and its processes (`os`), the
  console's foreground (`console`), threads
  (`thread`, `sync`) and the time of day (`time`), the heap for `Vec`,
  `String` and `Box`, and `say!` and its kin for printing. A program says `use
  trystd::prelude::*;` and `trystd::main!(run);` (`bin/rfact/main.rs` is a
  small one, `sbin/svctl/main.rs` a full one, `sbin/httpd/main.rs` a larger).
  **A Tryst program** is a `main.tst` with a `pub fn run(argc: Word,
  argv: Word) -> Word`, over `tryst/trystd`, trystd's part so far:
  arguments and environment (`env`), files and directories (`fs`),
  buffered output (`io`), descriptors and pipes (`fd`), errors in words (`error`),
  the machine, its processes and the kernel's log (`os`), random numbers (`random`), users and groups
  (`users`), the console's foreground (`console`) and its keys (`keys`), the clocks and the calendar
  (`time`), starting programs, waiting for them and their groups (`process`), signals (`signal`),
  file name patterns (`pattern`), addresses, TCP, UDP and the IP server's setup
  (`net`), host names (`names`), calls to and from other processes (`ipc`),
  a device of `/dev` (`device`), the disk's blocks for root (`block`),
  a log of the program's own (`log`), and what logging in takes: a question at
  the terminal (`prompt`), `/etc/shadow` (`shadow`), password hashes
  (`password`) and a user's shell (`session`)
  (`bin/hello/main.tst` is a small one, `bin/ls/main.tst` a fuller one). `Vec`, `String`, `Box`, `print` and `write` are Tryst's
  own. `tools/fs.py` builds it with `detrytus tryst --section prog` and
  `lib/tryst-start.s`, with `lib/tryst-brk.s` if it uses the heap,
  `lib/tryst-write.s` if it uses the print forms, `lib/tryst-sys2.s`
  if it makes a call that answers in more than a0, `lib/tryst-receive.s`
  if it takes other processes' calls, `lib/tryst-catch.s`
  if it catches a signal, and `lib/tryst-end-input.s` if one is to end its
  input, and with the Rust that hashes passwords,
  `lib/tryst-password.rs`, translated, if it calls that (`TRYST_RUST`),
  and gives it three crates,
  `trystd`, `layout`, the numbers of `include/layout.s`, and `octets`
  (`tryst/octets`), the fields of binary data, and, if its source names
  `tryfs::` (`sbin/fsck`), the filesystem, `tryst/tryfs`. A program that
  keeps off the heap needs a page less.
  While a program is being ported its directory may have a `main.tst` and
  a `main.rs`: the Tryst one is the program (`program_sources`). The Rust
  goes in the pull request that ports it.
  Each program is a directory of its own, named as the program is on
  the disk, with its main file in it and its modules beside that
  (`bin/sh/`); a guest test program is `tests/NAME.rs`, with its modules
  in `tests/NAME/`;
  `tests/rstd.rs` tests the library from inside. A program for
  everyone goes in `bin/`; a daemon (a service, shipped off in `usr/share/svc`
  and enabled on the disk by the Makefile's `ENABLED` or `svctl enable`
  into `/etc/svc.d`, which `sbin/svcd` starts as its own user, or a
  program line of `/etc/init`), or a tool for
  running the machine (`fsck`, `ifconfig`), goes in `sbin/`, which
  becomes `/sbin`. **`servers/` holds the programs built into the
  kernel image that run the system**, one directory each: the servers
  that hold calls (fsd, ipd, netd, diskd, consd, piped), and init;
  background programs on the disk (httpd, sshd, ntpd, svcd, dhcp)
  stay in `sbin/`.
  The Rust crates programs share are in `crates/`, and
  `examples/` holds the demonstration programs of the image (ping,
  pong). A program whose source names `trysvc::` (`sbin/svcd/main.rs`,
  `sbin/svctl/main.rs`) is built with `crates/trysvc` too, the service-file
  reader they share (tools/fs.py, `LIBRARIES`), and one that names
  `tryhttp::` (`sbin/httpd/main.rs`) with `crates/tryhttp`, httpd's I/O-free
  logic, host-tested with `cargo test` there, as `trylog::`
  (`sbin/logd`, `sbin/svcd/log.rs`) with `crates/trylog`. **No cryptography of
  our own:** hashing, ciphers, MACs, key exchange and signatures come
  from `crates/trycrypto`, which re-exports audited `no_std` crates
  (RustCrypto, dalek) pinned by its `Cargo.lock`; add a crate there,
  with `default-features = false`, rather than writing one. A Tryst
  program has it too: `lib/tryst-password.rs` gives `trycrypto::password`
  to `tryst/trystd/password.tst` as `extern "C"` functions, with no heap
  and no system calls, as neither would be the Tryst program's own.
  `tools/fs.py` links trycrypto and `crates/tryssh` into a program
  whose source names them (`LIBRARIES`), builds those crates at
  opt-level z, and they are big: curve25519 alone is about 70,000
  trytes, and its arithmetic needs a thread with a deep stack
  (`thread::with_stack(177_147, ...)`). Random numbers are
  `trystd::random`, the kernel's `random()`. Userland is meant to
  be Rust, and in time Tryst, so trystd sits on the kernel's calls with no C library
  under it; its numbers come from `include/layout.s`, which its
  `build.rs` reads, so none is repeated. When a tool needs a call trystd
  lacks, add it to trystd, typed, rather than calling `sys::call` in the
  program. A disk program is built on its own, loading where it runs,
  at `V_USER` (docs/filesystem.md, Program files); `include/layout.s`
  must therefore assemble without `NPROG`. It finds its arguments with
  `env::args()`, the command first (`spawnas`), and has descriptors 0, 1
  and 2 from its parent. Make it behave as its Unix namesake, in a small
  way: operands as arguments, standard input when a filter is given no
  file, complaints on standard error as `NAME: what: why` (an
  `io::Error` says the why), and exit 1 when anything failed. Watch its
  size: a program's image shares its one page with its stack, so one
  over about 9,800 trytes takes a fifth page, and a heap one more. The
  test machine (243 pages) is roomy on purpose, so a test never fails
  for want of memory; keep programs small anyway, as every page counts
  on every machine. core::fmt
  is 6,000 trytes, brought in by `write!`, `format!` or a `Display`
  impl; a `&mut dyn
  Read` brings every default method of the trait. So a program prints
  with `say!`, `sayln!`, `esay!` and `esayln!` (`esayln!("wc: ", name,
  ": ", &e)`), which write pieces (`io::Piece`: text, numbers, an
  `&io::Error`) and the format values of `io::form` (`Pad0`, `Right`,
  `Left`, `Tern`, `Hept`, `Hex`, `Oct`, `Millis`, `Octet`) into an
  `io::Line` on the stack, written at once. The small tools
  also return an exit code, take readers generically and walk
  `env::args()` rather than collecting it: `wc` is 8,000 trytes, `echo`
  3,000. Why tryhttp writes to an `FnMut(&[u8])`:
  `docs/decisions/2026-12-09-trystd-and-the-small-libraries-on-trynum.md`
  and docs/rust-subset.md.
  Assembly (`.s`) and Trice (`.tc`, detrytus `docs/trice.md`) still
  build, for test programs: a Trice program imports `include/layout.s`,
  then `lib/start.s`, which places it at `V_USER` and calls `main(argc,
  argv)`, and `lib/io.tc` and `lib/ip.tc` for helpers (`tests/dnsd.tc`);
  `tools/fs.py` links it with every `.tc` file it imports. A library's
  assembly helpers must be `.global` for a program to call them, and a
  library may not share its stem with the assembly it imports. `tools/fs.py` builds a program with cargo
  (`-Zbuild-std`, with the Rust `rust-toolchain.toml` pins, its
  `rust-src` and the `riscv32imac-unknown-none-elf` target, and paths
  mapped away: `tools/toolchain.py`) and `detrytus ll`, with
  `lib/rust-start.s` as its start code and runtime (`main`'s arguments,
  the clock, `memcpy` and the rest; system calls go through
  `crates/trysys`, over `lib/rust-sys.s`). trystd's parts that make
  no system call (the I/O traits, `copy`, `BufReader`) have host tests,
  `cargo test` in `crates/trystd`; the rest is tested from inside, by
  `tests/rstd.rs`. `bin_disk` in `tests/kernel.py` makes room for every
  program; a test that writes much asks for more blocks.
- **Servers are found by name** (`tryst/kernel/names.tst`): a server calls
  `register` once it is ready, and a client calls `lookup`, with
  `LOOKUP_WAIT` when it may start before its server, and checks the
  version. Never give a server a fixed process number.
- **Files are the file server's, not the kernel's.** The server is a
  program that registers as `fs`, written in Tryst, `tryst/fsd` (the
  Rust one it replaced is gone:
  `docs/decisions/2026-12-22-the-rust-fsd-removed.md`). A file call is
  a `SYS_CALL` to the process `lookup` gives (trystd keeps it in
  `sys::FS`; tests write `CALL_FS`, which `tests/kernel.py` expands, and
  pass `files=True` to `run`). The format itself is the `crates/tryfs`
  crate, which the host's disk tool (`tools/rust/tryfs`, run by
  `tools/fs.py`) builds on, and its Tryst port,
  `tryst/tryfs`, which the server and `sbin/fsck` run: a format change is made in both,
  with the crate's cargo tests (`cargo test --release --features std` in
  `crates/tryfs`), the test carried to the port, and `make tryst-test`
  run. The two are kept in step by hand (`docs/decisions/2026-12-21-tryfs-in-tryst.md`),
  but for the damage only the port refuses (`docs/decisions/2026-12-25-damaged-disks-in-tryst-only.md`),
  and a Tryst test of the same name keeps passing against an unchanged
  port. `tools/server.py` builds the server with `detrytus tryst` into
  `servers/fsd/fsd-tryst.s` (not committed), a section with no start
  code, which `servers/fsd/fsd.s` includes after its start code, its
  leaves and its buffers; `make kernel` builds it, and the tests once
  per run with the kernel (`tests/conftest.py`). Its system calls go
  through `fs_syscall` (`servers/fsd/fs_tryst.s`), a call in `a0` to
  `a5` as the kernel takes it, with what comes back past `a0` left in
  the six words `fs_main` points `tp` at.
  The server shares its build's symbol table, so its compiled labels
  all start with `fs$`, its assembly ones with `fs_`; the `tryst_panic`
  the section calls is `fs$tryst_panic` (`tools/server.py` gives each
  Tryst server its own). Its image is
  `FS_PAGES` (5) pages (the `IMAGE_PAGES` word), so programs after it in
  a build sit `FS_PAGES - 1` pages further on (`shell.s`,
  `tests/kernel.py`), and each extra page costs two of RAM, one for the
  image and one for the process; it also maps `FS_STACK_PAGES` of stack
  at boot (`fs_main`), which the tests' RAM formulas count.
  `tools/server.py` refuses a build whose image outgrows that or whose
  deepest call chain outgrows the stack mapped at boot (a call through
  a pointer counted against every function whose address the
  compiled code stores), so that no page is taken mid-call: keep paths
  on the stack only in the call that uses them, and no recursion but the
  mount's walk. Every call that changes the disk is a transaction
  (`Fs::commit` or `Fs::abort`): change only through tryfs, and never
  reply before the commit. A check too costly for every call of the
  shipped server is a `debug_assert` (Fs::settle's counts of the block
  sets): the Tryst test images run it, and so does a server built with
  `FSD_CHECKS=1`, which make and pytest both read and CI's `fsd-checks`
  job runs the file system's tests on; any other build has none of it.
  The kernel's Tryst is built with its own the same way.
  A cheap check stays an `assert`.
- **Devices are their drivers', not the kernel's.** The disk server is
  Tryst, `tryst/diskd`, which `servers/diskd/diskd.s` starts (labels `dk_`,
  the section's `dk$`; its waiting calls are `queue.tst`, tested in
  `make tryst-test`). It drives the block device: `SYS_DRIVE` maps its registers at `V_DEVICE`, `SYS_ARM` lets
  it interrupt once, and the interrupt reaches the server as a
  `NOTE_IRQ` notice (`tryst/kernel/devices.tst`). Arm only when an interrupt is
  due: an armed source keeps `pick` waiting instead of reporting a
  deadlock. Blocks reach other processes as disk calls (`IO_READ`,
  `IO_WRITE` on its descriptor, tests write `CALL_DISK` and pass `disk_server=True`),
  copied between windows; only a program in the kernel image may drive
  a device, since DMA can write any page. The network server is made the
  same way: `tryst/netd`, started by `servers/netd/netd.s` (labels `nt_`,
  the section's `nt$`). A driver gives a command with `sys::command` and
  reads a status with `sys::status`, never `set_register` or `register`:
  they hold the fences between RAM and the device, and since no run shows
  one missing, `tests/test_driver_fences.py` reads the code for them.
  The kernel calls that two Tryst servers make alike are in
  `tryst/trysrv`; one that a single server makes stays in its `sys.tst`.
- **The console is the console server's**, `tryst/consd`, started by
  `servers/consd/consd.s` (labels `cn_`, the section's `cn$`): programs
  read and print through it (`CN_GETC`, `CN_WRITE`; tests write
  `CALL_CONSOLE` or `GETC` and pass `console=True`), and it
  keeps the foreground that Ctrl-C ends, killing on behalf of the
  process that named it (`kill(pid, for)`, drivers only). The kernel's
  own messages, `SYS_PUTC` and `SYS_PUTS`, still go straight to the
  console's output, as its log; tests print with them. Every code point
  of the log is also kept in a page of its own for `SYS_LOG` (bin/dmesg):
  kernel code prints only through `kout` (`kernel/console.s`), never by
  storing to `V_CONSOLE` itself.
- **System tools read the kernel, the kernel only reports**
  (`info.tst` and `procinfo.tst` in `tryst/kernel`): `SYS_INFO`,
  `SYS_PROC` and `SYS_LOG` fill a caller's buffer, and the bin/ tools
  format. A
  program of the kernel image calls `SYS_NAME` first thing, so ps can
  name it (a disk program is named after its argv[0]); a new one should
  too. `PCB_CPU` counts user-mode ticks, from `resume` to the next trap.
  A process in `SYS_SLEEP` is `ST_SLEEP` until the time in its saved a1
  and a2; `pick` wakes sleepers while `sleepers` is set, and `idle` sets
  the timer for the earliest, so a sleeper is never counted as a deadlock.
- **A time is two words, a length one.** The clock counts in 54 trits
  (detrytus isa.md 8.2), so every deadline the kernel keeps or a call
  takes is a pair, low then high (`word::Time` in the Rust, compared high
  first; `slice_end` and the pair compares in `resume` in the assembly),
  and the timer's compare value is written as `stimecmp` and
  `stimecmph`. Read the clock high, low, high until the high word held.
  A length of time (ticks run, ticks waited) may stay a difference of
  low words where the machine's `sub` takes it, which wraps; Rust's
  arithmetic on a `Word` does not wrap at a word, and a value outside one
  does not survive a store (`docs/decisions/2026-12-04-times-are-two-words.md`).
- **Descriptors are capabilities** (`kernel/rust/trykern/src/desc.rs`). A descriptor is
  (server, handle) in the process record, put there only by that server
  (`SYS_GIVE`, or `SYS_FILL` into one it reserved, to a process whose
  call it holds); `SYS_READ`,
  `SYS_WRITE` and `SYS_IOCALL` become a `SYS_CALL` with an `IO_`
  operation from the rewritten saved registers, and children copy their
  parent's table at spawn. `IO_` operations are negative, and a user
  `SYS_CALL` with a negative operation is `E_INVAL`, so a handle in one
  is always one the server gave. The server keeps no list of holders:
  the kernel posts `NOTE_CLOSED` (`PCB_CLOSED`) when the last
  descriptor naming a handle goes, and clears every descriptor naming a
  server that ends. A descriptor marked `FD_NOINHERIT` (`SYS_FDFLAGS`)
  is not copied to children: the shell marks the pipe ends it keeps, or
  a pipe's reader would never see the end. A server whose work can fail
  or cannot be undone hands a descriptor over last: `SYS_RESERVE`
  before the work, `SYS_FILL` after its commit, with nothing that can
  fail between the fill and the reply (the file server's `open`); the
  reply frees a reservation left unfilled. Never probe the table to
  guess whether a caller has one free.
- **Signals go to a process, masks belong to threads**
  (`kernel/rust/trykern/src/signal.rs`, docs/kernel.md, Signals).
  `kill(pid, for, sig)` takes the signal in `a3` and `alarm(low, high,
  how)` its kind in `a3`, after its time's two words: a caller sets all
  of them. A process that catches a
  signal gets `E_INTR` from a call the signal cut short, and must call
  again: trysys's `syscall` and its `read` and `write` entries do, as
  does `sleep_ticks` in its own loop, so Rust never sees it; an assembly program
  that catches must loop itself. So must one that may be stopped while a
  server holds its call (job control), which the server then answers
  `E_INTR` (docs/kernel.md, Signals). A handler (trystd's or not) runs
  between two instructions of the interrupted code: it sets an atomic
  or ends the process, never takes a lock.
- **Pipes are the pipe server's**, `tryst/piped`, started by
  `servers/piped/piped.s` (labels `pp_`, the section's `pp$`; tests pass
  `pipes=True` and write `CALL_PIPE`).
- **A server asleep in `receive` runs it again when woken**
  (`PCB_RETRY`, `kernel/rust/trykern/src/ipc.rs`), so `receive` must change nothing
  before it finds work. Arguments are read from the saved registers,
  `a3` to `a5` included (`PCB_A3`..`PCB_A5`).
- **The kernel's Rust is being ported to Tryst**, a module at a time
  (`docs/decisions/2026-12-24-the-scheduler-in-tryst.md`). `tools/kernel.py
  --tryst` builds `tryst/kernel` into `kernel/kernel-tryst.s` (not
  committed), a section under `k$` that `include/kernel.s` includes. Its
  entries, what `kernel/*.s` and the Rust call, are in `lib.tst` and
  nowhere else; `kernel/rust/trykern/src/tryst.rs` declares the Rust's.
  Only a record's address or a number from 0 to 2^31 - 1 may cross between
  the two: Tryst's `false` is -1, which the Rust reads as true, and a time
  stays in the record. A bound the code relies on is a `debug_assert`,
  which the shipped kernel leaves out.
- **The kernel's stack is checked at each build** (`check_stack`,
  `tools/kernel.py`): the deepest chain of calls through the Rust and the
  Tryst must fit under `KSTACK_ROOM`. A new ring of calls fails the build
  until `BOUNDS` says how often it can go round, with the reason.
- **The kernel's Rust** came a subsystem at a time
  (`docs/decisions/2026-11-27-the-first-rust-in-the-kernel.md`).
  The Rust part is one crate,
  `kernel/rust/trykern`, with a module per subsystem, as `kernel/` has a
  file per subsystem. `tools/kernel.py` builds it with cargo and
  `detrytus ll --signed-pointers --sections kernel,kdata`, rooted at
  every `rk_*` function, into `kernel/trykern.s` (not committed), which
  `include/kernel.s` includes after `kernel/data.s`; the tests build it
  once per run (`tests/conftest.py`). The assembly calls an `rk_*`
  function with the current record as its argument (`kernel/syscall.s`
  is the pattern: `mv a0, s0; call rk_syscall`), and the
  Rust leaves a system call's result in the record itself. Rust keeps
  `s0` to `s8`, `gp` and `tp`, so the kernel's registers survive a
  call. Rust reaches the kernel's data as words (`word.rs`: a word is
  an `i64`, loaded and stored with detrytus' `lw`/`sw` builtins),
  records by `PCB_` offset (`proc.rs`: the layout stays in
  `include/layout.s`), globals by name (`kdata.rs`), and every number
  through `layout` (trystd's `build.rs`, every one an `i64` here). A
  routine still in assembly that Rust needs is declared `extern "C"`
  and must keep the ABI (only `a0`..`a5`, `t0`..`t6` and `ra` changed);
  one Rust needs that the assembly also calls with its own register
  rules is written again in Rust. Assembly that calls Rust passes no
  negative number: Rust reads an `i32` as its unsigned value. A system
  call's routine returns what to do next (`syscall.rs`: RESUME,
  SCHEDULE or RELEASE). Hot paths avoid table walks with counts kept
  where states change (`nidle`, `PCB_CALLERS`,
  `PCB_PENDING`): keep them right when adding a state change. Arithmetic on a word is 64-bit, done 32 bits at a time,
  and a 64-bit multiplication, division or remainder is a helper call:
  work out indices and offsets in `i32` (`Proc::of`, `Proc::pid`). A word known to be small, such
  as a state, is read with `word::load_small_at` (`detrytus.lw32`) and
  compared as an `i32` (`Proc::is`); loops over the table walk
  pointers, without wrapping (`Proc::table`). Name strings are trytes, not
  bytes (`trytes.rs`). Prefer plain loops to `flat_map` on hot or
  step-counted paths: it is right, but keeps the inner iterator's
  state in memory (`docs/decisions/2026-11-28-flat-map-was-slow-not-wrong.md`).
  The crate is built with `opt-level = "z"`: the kernel's code
  has `NKCODE` pages (`include/layout.s`), and `include/kernel.s`
  checks that it fits (`make kernel` prints the room left): when it
  does not, raise `NKCODE` and remap the
  kernel's leaf table (`kernel/pagetables.s`), which keeps data and
  code just below page −15 (the coprocessor's, which nothing maps).
- **Writing zero to a CSR needs a register holding 0.** A CSR
  instruction whose source is `r0` only reads (detrytus isa.md 7.12), so
  `csrw sie, zero` changes nothing: `li t0, 0` first.
- **User memory is only read with `SUA` on, and only after checking the
  address lies in the process's page.**
- **Code is bundled.** Each kernel and user code file sits between
  `.compress` and `.nocompress`, so the assembler pairs neighbouring
  instructions into compressed bundles (detrytus isa.md 6.1). Labels
  move when code changes size, so never count instructions to reach an
  address; keep anything whose layout matters (data, page tables, a
  vectored trap table) outside. A system call resumes at `stval`, the
  instruction after the `sys`, since `stpc + 3` is wrong inside a bundle.
- **Multiply by a power of 3 with `shi`**, never `li` and `mul`: a word
  index to a tryte offset is `shi rd, i, 1`, a page number to an address
  `shi rd, n, 9`. It is one step, wraps as `mul` does, and needs no
  register. `tests/test_shi_not_mul.py` reads the assembler's listing and
  fails for a `mul` by a register `li` set to 3^k in the same basic
  block (an `li` hoisted out of a loop is not seen); a named constant that
  is a power of 3 (`NPROC`, `PAGE`) gets an `.assert` beside
  the shift, so a change to it cannot leave the shift behind.
- **Comments explain why.** No em-dashes or double hyphens in prose.
- One concern per file, as in `kernel/`.

## Tests

Tests build the kernel with purpose-made user programs
(`tests/kernel.py`: `run(init, prog1, prog2)`, with `files`,
`disk_server`, `console` and `pipes` to add those servers, and `disk`
and `input` for the machine) and read the kernel's console output.
Shell tests build `shell.s` itself, on a disk of `bin/` programs from `bin_disk`.
Run the whole suite in parallel, `uv run pytest -n auto --dist worksteal` (pytest-xdist):
about six minutes on four cores, against 25 one at a time. The first
process builds the kernel, the file server and every program of `bin/`,
`sbin/` and `tests/` (on as many processes as workers), and the host tools
`tools/rust/tryfs` and `tools/rust/subset`, which the workers run as
`$TRYFS` and `$RUST_SUBSET`, before its workers start (a worker that ran
cargo for one would race the others: it replaces the program as they run
it, which shows as "file not found" for tryfs and as `rust-subset exited
-9` on macOS, where Gatekeeper kills a program whose path vanishes while
it is scanned), and `tests/kernel.py` keeps built programs in
`~/.cache/trylobite` (or `$TRYLOBITE_CACHE`) under a digest of what they
are built from, so a later run builds only what changed (`tools/fs.py`'s
`built`, which `tools/fs.py put` and `make` use for the programs of
`bin/` and `sbin/` too). Give it
`--dist worksteal` (CI does: `uv run pytest -n auto --dist worksteal`),
so that a worker that runs dry takes tests from another's queue, and
`tests/conftest.py` starts the slowest modules first under `-n`
(`SLOW_FIRST`); a plain `pytest` keeps the files' order.
CI runs the suite in five jobs, each a fifth of it
(`TRYLOBITE_SHARD=2/5 uv run pytest ...` runs the second), and its `test`
job, the check `main` requires, passes only when every other job did: a
new job goes in its `needs` and in the results it compares. A pull request that
changes only the Markdown of `docs/` and at the root runs `test_decisions.py` alone
(`docs/decisions/2026-12-24-ci-in-shards-behind-one-check.md`).
A program of `bin/` or `sbin/` that grows into a page more fails
`tests/test_program_pages.py`, and one that shrinks out of one fails it
until its number in `PAGES` is lowered in the same change: a crossing is
the owner's to accept (`ssh`, `sshd` and `ssh-keygen` may, `MAY_CROSS`).
The tests' own programs are held to the same record but only warn.
While fixing,
run the files you touched. When you change the kernel, add a test that fails without your
change, and see it fail: break the code it guards, run it, restore.

When a test finds a disk damaged (`Filesystem.load` checks every disk it
reads), `tests/conftest.py` keeps it in `test-failures/<test>/` with the
image, the input, the disk as the run found it, the emulator's standard
error, and in `replay.txt` the command to run the machine again, its
clock fixed at the second the run started. CI uploads that directory as
a `test-failures-*` artifact, one for each job, when the tests fail.
Everything else a test makes (disks, images, typed input) goes in one
`trylobite-*` directory under `$TMPDIR` per run, which the run's first
process removes as it exits, failed or interrupted; xdist workers and
the processes they start work inside it (`tests/kernel.py`).

A fixed clock repeats the run's steps but not its times, and a file's
times are data that go into node sums, so a replay may come out clean.
The first such failure (a node sum within 2^32 of the smallest word,
which `detrytus ll` split wrongly, detrytus#87) reproduced only once
the emulator's host clock reads were recorded in a run and played back.

## Git

`main` holds merged, CI-green work. Branch from it, open a pull request,
and leave the merge to the owner.
