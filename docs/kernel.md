# The trylobite kernel

How trylobite works, for someone writing a program or a server for it:
its memory map, its system calls, and the servers that do what a larger
kernel would do itself. The [README](../README.md) gives the overview;
[`docs/filesystem.md`](filesystem.md) the filesystem's format and the
file server's protocol; [`include/layout.s`](../include/layout.s) every
number named here.

## Booting

A build's image is everything in pages 1 and up, and a jump to the
firmware at address 0. detrytus either loads the image as a file
(`detrytus run shell.s`) and starts at the jump, or boots it from a
disk: `make` (`tools/fs.py new --boot shell.s`) puts the image's pages
in consecutive blocks named by the boot record in block 0
([`docs/filesystem.md`](filesystem.md)), and `detrytus run --disk
disk.img` with no program runs detrytus' boot ROM, which loads them into
pages 1 and up and jumps to `FW_BOOT`. The boot page is the ROM's then,
so the firmware lives in RAM, in the last `FW_ROOM` (243) trytes of
the kernel's last code page, labelled at its physical addresses, and
the image is the same either way.

The firmware enters the kernel on hart 0, which sets up its page
allocator and then says what it found, on its log, before it starts
init (`tryst/kernel/boot.tst`). This is the boot of the `shell.s` build, with
a disk of 243 blocks:

```text
trylobite: version 0.1.0, a microkernel for detrytus, the balanced-ternary machine
trylobite: memory: 59049 pages (1162261467 trytes), 58991 free
trylobite: harts: 1
trylobite: irq0: interrupt controller, 3 sources, at page -13
trylobite: cons0: console, at page -1
trylobite: disk0: block device, 243 blocks, at page -14
trylobite: net0: network device, no link, at page -16
trylobite: process table: 243 slots, 10 programs in the image
trylobite: starting init
```

Memory is the RAM the machine has, read at boot from the platform's
RAM size register (detrytus platform.md; `V_POWER + POWER_RAM`) up to
`MEM_MAX`, the last page the direct map reaches, and free what is
left after the kernel, the program images and the kernel's log (a page,
System tools below), before init has any.
Harts counts those present among the middle nine, which the kernel
starts once init exists. The interrupt controller, the disk and the
network device are read from the devices themselves (their `SOURCES`,
`BLOCKS`, `LINK` and `MAC_HI`/`MAC_LO` registers, detrytus
platform.md); a machine without `--disk` has `no disk`, and one without
`--net` has `no link`, where one with a link shows the interface's
address (`02:00:00:00:00:01` unless `--mac` sets another). Each
line starts `trylobite: `, as all the kernel's lines do, so a reader
of the log can tell them from a program's. Init then says each server
it starts (The shell, below).


Every address space has three regions, all in root entry 0's mid table,
so that every kernel address lies within ±2³¹ and can be a Rust
pointer (detrytus docs/rust.md, Pointers):

| Region | Virtual pages | Contents |
|--------|---------------|----------|
| direct map | mid entries −16 to −1, pages −108,256 to −3,281 | physical memory up to `MEM_MAX`, kernel only: kernel virtual = physical + `DMAP` (−16·3¹⁷) |
| kernel | −22 to −16, −9 to −4 | kernel data (−22), kernel code (−21 to −16, `NKCODE` pages); the block device, the interrupt controller, the hart controller (its slots, and this hart's own), power off, console; page 0 unmapped |
| process | mid entry +1: pages 3,281 to 9,841, `V_USER` (page 6,561) in the middle | its block windows and device registers at the bottom (from `V_BLOCK`); its code, data and stack from `V_USER`, then the pages above its own that a large program's image takes, then its heap |

The first two regions are shared by every address space. A new process
costs four pages: a root, a mid and a leaf table, and its own page,
into which `spawn` copies the program image loaded at boot, or
`spawnw` a program file read from the disk. A program runs from
`V_USER − 1` up and its stack from below its environment and
arguments, just under `V_USER`, down through the lower half of its
page and on into the pages below, which the kernel maps as the stack
reaches them: a page fault there (`space::fault`), or a kernel copy into
it, maps every page from the lowest it has down to that one
(`PCB_STACK`). A load or store fault on a page the process has is a
walk that missed a new entry (detrytus isa.md 9.7) and simply goes on.
The stack may grow down to `STACK_LEAF`, one unmapped
page above the block windows and device pages, some 3,260 pages; a
page past that, or no RAM for it, ends the process with the fault, as
before, unless another thread has mapped the page meanwhile. A program
file's image may go on past its own page through as many pages above
it as it needs, which `spawnw` makes: `sshd` takes nine. Each page past
the first is a page more of RAM for every process that runs it, so
`tests/test_program_pages.py` holds every program of `bin/` and `sbin/`
to the pages it takes (`PAGES`) and fails one that grows into another,
except `ssh`, `sshd` and `ssh-keygen` (#270). There is no
limit but the leaf table's `LEAF_HALF` (3,280) entries above `V_USER`
and the RAM to fill them: a file longer than the caller's windows
arrives in rounds (`loadw`; docs/filesystem.md, Program files). A
program of the kernel image may take more than its page the same way:
its first word, at `V_USER + IMAGE_PAGES` (the far end of the stack's
half of its page), says how many pages its image takes in all, and
`spawn` copies them all (`PCB_IMAGE` counts them). Block windows take
up to nine pages, as a process asks for them, from `V_BLOCK`, at the
bottom of the leaf table, out of the image's way; a driver also has
its device's registers mapped past them, at `V_DEVICE`. Past the
image is the **heap**, from the first tryte of the page after the
image's last: `brk` maps zeroed pages there, up to the leaf table's
last entry (`USER_TOP`), as the process asks, never takes one back
before the process ends, and records only how many it has
(`PCB_HEAP`); the leaf table says which they are, and is the record of
every page the process owns (`user_at` reads it, and `space::free`). trystd's heap
(`crates/trystd/src/heap.rs`) is Rust's allocator over it.

The copied text is new code at addresses a hart may already have run
other code from, so a hart must `fence.i` before it runs it (isa.md
5.5). Each slot counts its tenants, its epoch, and each hart notes the
last epoch it ran in each slot (kernel/trap.s `resume`). `resume` fences
in the branch where a hart first sees a slot's new epoch, beside the
`fence.vm` for the slot's ASID: every copy of a
program (`spawn`, `spawnw`, `spawnas`, `loadw`) goes into a slot `claim`
has just given a new epoch, and the child is ready only after the last
of it. A new thread claims a slot of its own, so each hart's first run
of it costs one fence more. `tests/test_spawn.py` runs a program over
another's page under detrytus `--strict-fence-i`, where a hart keeps
what it decoded until its own `fence.i` (#278).

The binary floating point coprocessor (detrytus platform.md, page −15)
is not mapped: a process's floats are the machine's own ternary ones,
each operation an instruction (`trynum::Float`; detrytus isa.md 7.11),
so a trap has no bank of operands to save. Rust's `f32` and `f64`,
which `detrytus ll` would send to the coprocessor, are outside the
subset (docs/rust-subset.md), and every Rust build, the kernel's and
the servers' too, passes `detrytus ll --no-binary-float`, so code that
would use the coprocessor, from `core` as much as from the program, does
not build.

| Physical page | Contents |
|---------------|----------|
| 0 | the boot page: a jump to the firmware, or detrytus' boot ROM when the kernel boots from a disk |
| 1 | kernel data |
| 2 to 7 | kernel code (`NKCODE` pages from `P_KCODE`); the firmware in the last `FW_ROOM` trytes of page 7, from `FW_BOOT` |
| 8, 9, 10 | the boot address space; the kernel's shared leaf table |
| 11 | the kernel stacks (`P_KSTACK`): nine of 2,187 trytes, one for each hart, reached through the direct map |
| 12 and on | program images 0 to `NPROG` − 1, at most 27 (`NPROG_MAX`; the demo has 3, the shell build 10), one after another, a page each unless an image's `IMAGE_PAGES` word says more |
| after the last image .. the machine's last | free pages, handed out by the allocator |

No kernel structure grows with memory. Free pages are those never yet
handed out, counted by `fresh_page` up to `ram_pages`, plus a list of
pages given back, threaded through their centre words; `take`
(`tryst/kernel/pages.tst`) uses the list first. So boot writes no free
page, and any amount of RAM costs nothing until it is used.

The kernel reaches physical pages through the **direct map**, kernel
virtual address = physical + `DMAP`: mid entries −16 to −1 of every
address space are mid-level superpages (3⁸ = 6,561 pages each) of
physical pages centred on 0, 3⁸, … 15·3⁸. That reaches page 101,695
(`MEM_MAX`), about 2 × 10⁹ trytes. detrytus allows far more RAM, up to
page 193,710,244, but the direct map is kept within ±2³¹ so that the
kernel's Rust can point at any of it (detrytus' Rust
pointers are signed 32-bit addresses), and the rest stays out of reach
and goes unused (a 32-bit Linux's "high memory" problem). Using it
would take mapping it in on demand rather than all the time.

The kernel runs on the boot address space's table (`PTBR_BOOT`) from the
moment a trap enters it until `resume` returns to a process, which switches
to that process's table last of all. It reaches a process's memory through
the direct map alone (`tryst/kernel/mem.tst`), so it needs no process's
table; once the kernel lock is split (#234), a process may end, and its
tables go back as free pages, while another hart is in the kernel. Every system call checks it is on the boot
table, a retried one too, and panics if not (`kernel/syscall.s`).

## System calls

`sys` with the call number in `a0` and arguments from `a1` on (as many
as the call takes); the result comes back in `a0`. A call changes only
`a0` to `a5` (some answer in `a1` and on as well); every other register
is as it was, since the trap entry saves them all. Trice relies on this
(detrytus `docs/trice.md` 8).

| Number | Call | Result |
|--------|------|--------|
| 0 | `putc(c)` | 0 |
| 1 | `send(pid, value)` | 0 sent; −1 mailbox full; −2 no such process |
| 2 | `recv()` | 0, the value in `a1`; waits until one arrives (`E_INTR` if a caught signal cuts the wait short) |
| 3 | `yield()` | 0 |
| 4 | `exit(code)` | does not return |
| 5 | `getpid()` | this process's number; in a thread, its process's (`gettid`) |
| 6 | `puts(address)` | 0; −2 if the string is outside the process's page and block windows |
| 7 | `spawn(program)` | the new process's number; −1 no free slot, −2 no such program, −3 not enough memory, −21 init has died |
| 8 | `hart()` | the number of the hart running the caller, −4 to +4 |
| 10 | `wait(pid)` | how child `pid` ended, once it has: `a0` 0 exited, 1 faulted or 2 killed, `a1` its exit code, trap cause, or the signal that ended it; `a0` −2 if `pid` is not the caller's child |
| 13 | `kill(pid, for, sig)` | sends signal `sig` (Signals; 0 only checks) to `pid`'s process, a child of the caller when `for` is `FOR_SELF` (−1), or, for a driver, a child of process `for`: 0, and it ends before it runs again; 2 (`KILL_CAUGHT`) it goes on, catching, ignoring or blocking the signal; 3 (`KILL_STOPPED`) it stopped (Job control); 1 (`KILL_ENDED`) if it had ended already; −2 if `pid` is not that process's child, −10 no such signal, −21 `for` from a process that drives nothing. With `for` `KILL_ANY` (−2), any process but init that the caller may signal (Users): as before, or −2 none, or it has ended; −21 for init or another user's |
| 15 | `spawnw(window, for, args, n)` | starts the program file whose first block is in block window `window`, and each next block in the next window (docs/filesystem.md), as the caller's child when `for` is `FOR_SELF` (−1), or as the child of process `for`, whose call the caller holds, with the `n` trytes of arguments at `args` in that parent's memory (docs/filesystem.md, Program arguments): as `spawn`, with −2 when there is no window or no program in it, or `for` is not waiting for the caller, −46 (`E_2BIG`) when its image takes more pages than an address space has, −10 (`E_INVAL`) for `n` below 0 or above `ARG_MAX`, −12 (`E_FAULT`) for arguments not all in the parent's memory. When the windows from `window` on do not hold the whole file, the child waits (`ST_LOADING`) for the caller to hand it the rest with `loadw`; `a1` says how many trytes are still to come, 0 when it has started. `a5` is `KEEP_ID` (−1), or a user id the child runs as, effective and saved: a setuid program, which only a root caller may start (−21), as the file server does (Users) |
| 16 | `close(fd)` | empties descriptor `fd`: 0; −8 if it names nothing |
| 17 | `give(pid, handle)` | puts the caller's `handle`, 0 to 242, in the lowest free descriptor of process `pid`, whose call the caller holds: the descriptor; −9 none free, −2 `pid` is not waiting for the caller, −10 no such handle. It is `reserve` and `fill` at once |
| 18 | `dup2(fd, to)` | makes descriptor `to` a copy of `fd`, closing what `to` held: `to`; −8 if `fd` names nothing or `to` is not 0 to 80, −19 (`E_BUSY`) if a server has reserved `to` (Descriptors), which stays as it was |
| 19 | `iocall(fd, op, x, y)` | a call to the server descriptor `fd` names, with `op`, an `IO_` operation (negative), its handle, `x` and `y`: the server's answer; −8 if `fd` names nothing, −10 if `op` is not an `IO_` operation. Leaves `a1` to `a5` as `call` does |
| 20 | `read(fd, buffer, n)` | `iocall` with `IO_READ`: at least one and at most `n` trytes, 0 at the end |
| 21 | `write(fd, buffer, n)` | `iocall` with `IO_WRITE`: how many were written |
| 22 | `fdflags(fd, flags)` | sets descriptor `fd`'s flags: `FD_NOINHERIT` (1), a child does not get a copy, or 0: 0; −8 if `fd` names nothing, −10 another flag |
| 23 | `call(pid, w1, w2, w3, w4)` | sends four words to process `pid` and waits for its reply: the reply's four words in `a0` to `a3`; `a0` −2 if there is no such process or it ends first, −3 if `pid` is the caller, −10 if `w1` is negative (an `IO_` operation, which only a descriptor sends) |
| 24 | `receive()` | waits for a call: `a0` the caller, `a1` to `a4` its words, `a5` its process (the caller's own number, unless it is a thread); or `a0` `FROM_KERNEL` (−1) and `a1` `NOTE_ENDED` (0), `a2` a process or thread that ended, or `a1` `NOTE_IRQ` (1), `a2` a device source the caller drives that interrupted, or `a1` `NOTE_CLOSED` (2), `a2` a handle of the caller's that no descriptor names any more, or `a1` `NOTE_SIGNAL` (3), `a2` a process that notified the caller, or `a1` `NOTE_ALARM` (4), the caller's alarm went off, or `a1` `NOTE_INTR` (5), `a2` the caller whose call it holds, as `a0` named it, which has a caught signal waiting (Signals) |
| 25 | `reply(pid, w1, w2, w3, w4)` | ends the call of process `pid`, which this process received: 0; −2 if `pid` is not waiting for its reply |
| 26 | `copyin(pid, from, to, n)` | copies `n` trytes from `from` in process `pid`, whose call this process holds, to its own `to`: 0; −2 as `reply`, −12 if either range is not all mapped, when nothing is copied |
| 27 | `copyout(pid, from, to, n)` | copies `n` trytes from its own `from` to `to` in process `pid`: as `copyin` |
| 28 | `register(name, version)` | gives the caller the server name at `name` (a string of 1 to 8 code points) with protocol version `version`: 0; −15 another process has it, −16 all 9 names are taken, −10 `version` below 1 or an empty name, −11 a name too long, −12 not in the caller's memory. Registering a name it has again changes the version |
| 29 | `lookup(name, how, pid)` | `a0` the process that registered `name`, `a1` its version; −5 nobody has it (`how` `LOOKUP_NOW`, 0), or with `LOOKUP_WAIT` (1) waits until somebody registers it, or with `LOOKUP_WHILE` (2) waits only while process `pid` lives: −2 once it has ended (or if it never was); −10, −11 and −12 as `register` |
| 30 | `window(k)` | makes block window `k`, 0 to 8, a zeroed page at `V_BLOCK + PAGE × k` (leaf entry `k − LEAF_HALF`), unless the caller has it already: 0; −10 no such window, −3 no memory |
| 31 | `drive(source)` | makes the caller the driver of device source `source` (`SRC_CONSOLE`, 1, `SRC_DISK`, 2, or `SRC_NET`, 3), its registers mapped at `V_DEVICE + PAGE × (source − 1)` until it ends: 0; −19 it has a driver, −10 no such source, −21 the caller runs a program file or is a thread other than its process's first |
| 32 | `arm(source)` | lets the source the caller drives interrupt once: 0; −21 it does not drive it |
| 33 | `phys(address)` | the physical address of the caller's `address`, for a device to use: −12 nothing there, −21 the caller drives no device |
| 34 | `log(buffer, n, from)` | copies the kernel's log from the `from`-th code point it ever printed (the oldest it keeps, if that one is gone) to `buffer`, at most `n`, and as many as fit in its page: `a0` how many, 0 once there are no more, `a1` where the next read starts; −10 `n` below 0, −12 not in the caller's memory |
| 35 | `info(buffer)` | the `SI_` words at the word-aligned `buffer` (System tools): 0; −12 not all the caller's (it may cross a page) |
| 36 | `proc(pid, buffer)` | the `PI_` words of process or thread `pid` at the word-aligned `buffer`: 0; −2 no such process (a free slot), −12 as `info` |
| 37 | `name(string)` | names the caller after the string: its part after the last `/`, at most 8 code points: 0; −12 not in the caller's memory |
| 38 | `sleep(low, high)` | waits until the clock reaches the time `high` × 3^27 + `low` (two words, as the clock counts: System tools): 0 |
| 39 | `notify(pid)` | tells process `pid`, without waiting, that the caller wants its attention: its `receive` gives a `NOTE_SIGNAL` notice naming the caller, once however often it was notified since: 0; −2 no such process, −3 `pid` is the caller |
| 40 | `alarm(low, high, how)` | when the clock reaches the time `low`, `high` (as `sleep`'s), the caller's `receive` gives a `NOTE_ALARM` notice (`how` `ALARM_NOTICE`, 0), or its process gets `SIGALRM` (`ALARM_SIGNAL`, 1); a later alarm replaces an earlier one, and a time below 0, such as `NO_ALARM` (−1) with `high` 0, cancels it: 0; −10 another `how` |
| 41 | `brk(end)` | makes the caller's heap reach `end`, in whole zeroed pages from its start, the first tryte of the page after its image: the break, the first address past the heap (at first, its start); an `end` inside the heap, or `BRK_QUERY` (0), only asks, since the heap never shrinks; −10 (`E_INVAL`) for an `end` below its start or past `USER_TOP`, −3 (`E_NOMEM`) when the pages are not there, and then it maps none |
| 42 | `clock()` | the time of day, from the machine's real-time clock: `a0` whole seconds since 1970-01-01 00:00:00 UTC (Unix time, negative before 1970), `a1` the microseconds past that second, 0 to 999,999; it cannot fail (System tools, The time of day) |
| 43 | `stepclock(seconds, micros)` | moves the time of day `clock` gives by `seconds` and `micros` (−999,999 to 999,999, of the seconds' sign when they are not 0): 0; −10 (`E_INVAL`) for micros out of range or of the other sign, −21 (`E_PERM`) for a caller that is not init's child: only the servers and the programs `/etc/init` names may (The time of day) |
| 44 | `thread(entry, stack, arg, tp)` | starts a thread of the caller's process at `entry`, with `sp` = `stack`, `a0` = `arg`, `tp` = `tp` and the caller's `gp` (Threads): its number; −1 (`E_NOSLOT`) |
| 45 | `thread_exit(code)` | ends the calling thread alone, its code kept for `join`; −21 (`E_PERM`) in a process's first thread |
| 46 | `join(tid, how)` | `a0` 0 and `a1` the code thread `tid` gave `thread_exit`, once it has: `JOIN_WAIT` (0) waits, `JOIN_POLL` (1) gives −19 (`E_BUSY`) while it runs; −2 (`E_NOCHILD`) for what is not another thread of the caller's process, or was joined, −10 (`E_INVAL`) for the caller itself or another `how` |
| 47 | `futex(address, op, value)` | `FUTEX_WAIT` (0): sleeps while the `u32` at `address` (four trytes, low byte first) is `value`, until a `FUTEX_WAKE`: 0, or −27 (`E_AGAIN`) at once if it is not; `FUTEX_WAKE` (1): wakes at most `value` threads of the caller's process sleeping at `address`, whichever way they wait: how many; `FUTEX_WAIT_WORD` (2): as `FUTEX_WAIT`, for the word at `address`, which must be aligned; −12 (`E_FAULT`, also an unaligned word), −10 (`E_INVAL`) |
| 48 | `gettid()` | the calling thread's number; a process's first thread's is the process's (`getpid`) |
| 50 | `sigaction(sig, action, entry)` | what signal `sig` does to the caller's process from now: `SIG_DFL` (0) its default, `SIG_IGN` (1) nothing, `SIG_CATCH` (2) run `entry`, which becomes the process's signal entry (Signals): the action it had; −10 (`E_INVAL`) no such signal or action, or any but `SIG_DFL` for `SIGKILL` |
| 51 | `sigmask(how, set)` | changes the calling thread's set of blocked signals, a bit 2^`sig` for each: `SIG_BLOCK` (0) adds `set`, `SIG_UNBLOCK` (1) takes it away, `SIG_SETMASK` (2) makes it `set`: the set it had; −10 another `how`, or `set` outside 0 to 2^`NSIG` − 1. `SIGKILL` is never blocked, and a signal it lets in is taken before the call returns |
| 52 | `sigreturn(frame)` | goes back from a signal's handler to where the thread was, with the registers and mask the frame at `frame` keeps; does not return, but −12 if `frame` is not word-aligned or the frame is not all in the caller's memory |
| 53 | `monotonic()` | the machine's monotonic clock, for intervals: `a0` whole seconds since the machine started, `a1` the nanoseconds past that second, 0 to 999,999,999; real time, steady, and never stepped; it cannot fail (The time of day) |
| 54 | `environ(address)` | makes the block at `address` the caller's process's environment, which every process it starts from then on gets a copy of (The environment): 0; −12 (`E_FAULT`) if the block is not all in its memory, −29 (`E_2BIG`) if no empty string ends it within `ENV_MAX` trytes |
| 55 | `waitpid(pid, options)` | as `wait`, and with `options` `WAIT_UNTRACED` (1) also when child `pid` stops: `a0` 3 (`WAIT_STOPPED`), `a1` the signal, once for each stop (Job control); −10 another option |
| 56 | `setpgrp(pid, pgrp, held)` | puts process `pid`, the caller (or `FOR_SELF`) or a child of it, in process group `pgrp`: `PGRP_NEW` (−1) a new one it leads, or a group the caller or one of its descendants is in; with `pid` `PGRP_CHILDREN` (−3), chooses the group the caller's next children join, from their first instruction: `PGRP_NEW` (each its own), such a group, or `PGRP_SAME` (−2, the caller's), and with `held` 1 they start held, stopped until released; with `pid` `PGRP_RELEASE` (−4), lets the caller's held descendants in group `pgrp` go: 0; −2 not a child, −21 (`E_PERM`) a group it may not join, −10 |
| 57 | `getpgrp(pid)` | the process group of process `pid`, or the caller's with `FOR_SELF`; −2 no such process |
| 58 | `killpg(pgrp, for, sig)` | sends `sig` to each process of group `pgrp` that descends from the caller (`FOR_SELF`), or for a driver from process `for`, or with `KILL_ANY` each but init and those of other users the caller may not signal (Users): 3 (`KILL_STOPPED`) if one stopped, else 2 (`KILL_CAUGHT`) if one went on, else 0; −2 none, −10, −21 as `kill` |
| 59 | `getcred(pid, buffer)` | the `CR_` words of process `pid`, or the caller's with `FOR_SELF`, at the word-aligned `buffer`: its real, effective and saved user ids, the same group ids, and its supplementary groups (Users): 0; −2 no such process, or it has ended, −12 as `info` |
| 60 | `setuid(ruid, euid, suid)` | changes the caller's process's user ids, `KEEP_ID` (−1) leaving one: a process whose effective id is root (0) may name any, any other only ids among the three it has: 0; −21 (`E_PERM`), −10 a negative id; all change or none |
| 61 | `setgid(rgid, egid, sgid)` | the same for its group ids, root still meaning effective user id 0 |
| 62 | `setgroups(buffer, n)` | makes the `n` words at the word-aligned `buffer` the caller's process's supplementary groups: 0; −21 not root, −10 `n` above `NGROUPS` (9) or a negative id, −12 |
| 63 | `random()` | 32 random bits, 0 to 2<sup>32</sup> − 1, from the machine's `entropy` CSR (detrytus platform.md, The entropy source), for keys: the CSR's words are all equally likely, and the kernel keeps the low 32 bits of those below 2<sup>42</sup> counted from the smallest, passing over the rest; it cannot fail. Unpredictable unless the machine runs with `detrytus run --seed` (trystd `random::fill`) |
| 64 | `loadw(pid, window)` | hands process `pid`, which the caller's `spawnw` or `spawnas` left waiting for the rest of its image (`ST_LOADING`), the program file's next trytes, from block window `window`'s first through the windows after it the caller has: how many it still needs, 0 once it has them all and has started; −2 if no such process waits for the caller, −10 (`E_INVAL`) for a window the caller does not have. With `window` `LOADW_ABANDON` (−1) the caller gives it up instead, when it cannot finish it (the file server, for a block that fails its sum or a disk error): it ends, killed, as nobody's child, so its slot and pages go back once it ends and `wait` on it is −2 (`E_NOCHILD`), since the file server answers the spawn's caller with the error and never the child's number (a child left its parent's would be a zombie the parent could not name, holding a slot until the parent ends); 0 |
| 65 | `spawnas(window, for, args, n, ids)` | as `spawnw` for `window`, `for`, `args` and `n`, its results and its failures, but the child runs as the ids in the record at `ids`, a word-aligned `RA_` record of four words (`RUNAS`, 12 trytes) in the caller's memory: `RA_UID` and `RA_GID`, effective and saved, and `RA_RUID` and `RA_RGID`, real, each `KEEP_ID` (−1) to leave the parent's (the supplementary groups stay the parent's, and the caller's own ids never change). After `spawnw`'s failures, and before anything starts, all four checked together: −12 (`E_FAULT`) for a record not aligned or not all the caller's, −10 (`E_INVAL`) for an id below `KEEP_ID`, −21 (`E_PERM`) for an id named by a caller that is not root. `spawnw` has no register left for a group, and packing one into its `a5` would cap ids at half a word (Users) |
| 66 | `reserve(pid)` | reserves the lowest free descriptor of process `pid`, whose call the caller holds, for the caller to `fill` before it replies (Descriptors): the descriptor; −9 none free, −2 `pid` is not waiting for the caller |
| 67 | `fill(pid, fd, handle)` | puts the caller's `handle`, 0 to 242, in descriptor `fd`, which it reserved for the call of `pid` it still holds: `fd`; −10 no such handle, −2 `pid` is not waiting for the caller (its process ended, say: then nobody has the handle), −8 `fd` is not reserved for that call |
| 68 | `orphaned(pgrp)` | 1 if group `pgrp` is orphaned (no process of it has a living parent outside it, so nothing is left to continue it), else 0; −2 an empty group, −10 out of range |
| 69 | `pass(pid, to, x, y)` | hands the call of process `pid`, which the caller holds, to server `to`, as if `pid` had called it there, with the words `PASSED` (−81), the caller's process, `x` and `y` (Messages for servers): 0; −2 if `pid` is not waiting for the caller or there is no process `to`, −3 if `to` is the caller or `pid`, and then the caller still holds the call |
| 70 | `conout(buffer, n)` | prints the `n` trytes at `buffer` on the console, whole, under the console's lock, but not into the kernel's log (The console): 0; −21 for a caller that does not drive the console (a thread of its driver included, as for `arm`), −10 for `n` below 0, −2 if any of it is outside the caller's memory, and then nothing is printed |

Numbers 9, 11, 12 and 14 are free: console input, blocks and
files are not system calls but calls to the console server, the disk
server and the file server (below and docs/filesystem.md), which fail with their own negative numbers, −2 and
−4 to −14: no filesystem, no such file, not a
directory, a bad descriptor and so on, each named in `include/layout.s`
(`E_NOENT`, `E_BADF`, ...).

A call whose result is a status, or a value that is never negative,
reports failure with a negative number; `include/layout.s` names each
one (`E_FULL`, `E_NOPROC`, `GETC_NONE`, ...). Programs test the sign or
use those names, never a bare −1, which is an ordinary value on a
balanced machine. `hart` can return negative values that are not
failures. A word that can be any value comes apart from its status:
`recv` returns the message in `a1` and 0 or `E_INTR` in `a0`, and
`wait` an exit code in `a1` and its status in `a0`. A process that
ends keeps its slot until its parent waits for it, or until the parent
ends too.

The `IO_` operations `iocall` takes run from `IO_READ` (−1) down to
`IO_FIRST` (−12): `IO_READ` and `IO_WRITE` (what `read` and `write`
send), `IO_LSEEK` and `IO_READDIR` (files), `IO_SHUTDOWN` and
`IO_TIMEOUT` (TCP connections, The network), `IO_LISTEN` (the network server), `IO_WINSIZE` (the
console), `IO_GRANT` and `IO_MKDEV` (devices, docs/filesystem.md), and
`IO_LOGNAME` and `IO_LOGSET` (the log server, Logs). A server answers one it does not take with −10.

Process numbers are handed out round-robin, so a number is not reused
until the table of `NPROC` (243) wraps around. The table lives in
pages of its own, which the kernel takes at boot right after the
program images (`tryst/kernel/pages.tst`).

## System tools

`bin/` has tools that look at the system as Unix's do: `ps`, `top`,
`kill`, `free`, `uptime`, `uname`, `dmesg`, `sleep`, `df` and `date`. The kernel
only reports; the tools read it with a few calls and format it
(`info.tst` and `procinfo.tst` in `tryst/kernel`; the `os` module of
`tryst/trystd` reads the calls' words for the tools), and `df` asks the file server
(`FS_STATFS`, docs/filesystem.md).

**The log.** Everything the kernel prints (its own lines, and `putc` and
`puts`, which programs use as the log) also goes into a page of its
own, which keeps the last `LOG_SIZE` (19,683) code points; `log` reads
it back by position, so a reader that loops until it gets 0 has all of
it. `dmesg` prints it: the boot report, init's lines, and how each
process ended.

**The machine.** `info` fills `SI_TIME` and `SI_TIMEH` (the clock, its
low and high words), `SI_TICKS` (timer
interrupts taken), `SI_PAGES` and `SI_FREE` (memory, in pages),
`SI_NPROC` and `SI_PROCS` (the process table and the slots in use,
zombies included), `SI_HARTS` (harts present) and the kernel's version
as a string from `SI_RELEASE`: `uname -a` says `trylobite 0.1.0
detrytus`, `uptime` `up 00:00:01, 1171367 ticks, 9 processes, 1 hart`
(the time by the monotonic clock, then the ticks), and `free`
memory in pages and in trytes. It also gives `SI_BOOTED`, the real-time
clock at boot in Unix seconds (so uptime in seconds is `clock()` less
it), and the load averages `SI_LOAD1`, `SI_LOAD5` and `SI_LOAD15`:
the processes ready or running, averaged as Unix's `calc_load` does,
in `LOAD_ONE` (19,683) parts of one process. `pick` samples them every
`LOAD_PERIOD` (5,000,000) ticks, which is Unix's 5 seconds at a
microsecond a tick. A busy hart picks every quantum, so periods that
passed with no pick were ones every hart idled through: they count as
no load, and only the last as what is runnable at the late pick. Once
every average is 0, the periods before the last change nothing, and the
pick passes them in strides rather than one at a time (a machine idle
for days has hundreds of thousands). The `time` CSR counts one tick per step
(detrytus platform.md, Time), so the times `ps` and `top` give a
process are in ticks, as is `sleep TICKS`; `sleep 2s`, `uptime`, top's
uptime and `ping` measure real time with the monotonic clock (The
time of day).

The clock counts in 54 trits, read as two words: `timeh` × 3^27 +
`time` (detrytus isa.md 8.2). Every time the kernel keeps or takes is
two words too, low then high: the timer's compare value, each slice's
end, sleep's and alarm's times, the earliest sleeper's and when the
next load sample is due. A time in one word would be in the past for
good once the low word passed the largest word, +H27, some 44 days of
idle time at a microsecond a tick ([Times are two words](decisions/2026-12-04-times-are-two-words.md)).
Lengths of time, such as the ticks a process ran, are still differences
of low words, which the machine's `sub` gets right across that wrap.
trystd's `sys::ticks`, `sleep_until` and `alarm_until` keep a time as
a `DWord` of the two words, which the start code's `ticks` and the
calls give and take as they are (#223).

**Harts.** `hartinfo(hart, buffer)` fills, for one of the middle nine
harts, `HI_TIME` (the clock as it read the rest), `HI_STARTED` (when
the kernel started the hart, 0 for hart 0), each with its high word in
`HI_TIMEH` and `HI_STARTEDH`, `HI_USER` (ticks it has run
processes in user mode: `ktrap` adds each stretch from `resume`, as it
does to the process's `PI_CPU`) and `HI_IDLE` (ticks it has waited for
work in `idle`, up to the moment its `wfi` ends) and `HI_LOCK` (ticks
it has waited for the kernel's locks: `ltake` reads the clock only when
it finds a lock held, and the hart adds what it waited in its counters'
window, at `ktrap`, `resume` and after `idle`); the
rest of `HI_TIME - HI_STARTED` it spent in the kernel. A stretch of user
mode or idle still under way counts up to `HI_TIME`, a lock wait only
once it ends. Each hart writes only its own counters, in a window of
its sequence count (`hart_seq`, kernel/lock.s), and `hartinfo` and
`proc` read them between two looks at the count, again if a window
overlapped; before a trapped or woken hart holds the lock it only leaves
the time it stopped (`hart_left`, `hart_woke`). A reading counts an open
stretch up to that time, or up to its own clock if the time is later or
not yet there, and raises a floor to where it counted (`hart_seen`,
`hart_dozed`, with `lr` and `sc`) before it looks at that time again;
the hart stores the time before it reads the floor, and counts the
stretch at least that far (design section 5.5). So no reading passes its own `HI_TIME` or shows less
than an earlier one, and a tool that subtracts two readings gets each
hart's shares of the time between them; an absent hart is `E_NOHART`.
A process's stretch under way is its hart's, so `proc` ends it the same
way.

**The time of day.** `clock` reads the machine's real-time clock
(detrytus platform.md, The real-time clock): Unix seconds and
microseconds, in UTC, with no time zones. It is a system call rather
than a server's: it is two loads from the power page, which the kernel
maps anyway, with no state to keep and nothing to wait for. trystd's
`time::SystemTime::now()` calls it, and `time::Utc` turns seconds into
a date; `bin/date` prints it (`date`, `date +%F_%T`, `date -d
@SECONDS`). The clock is the host's, unless detrytus runs with
`--clock SECONDS` (as the tests do), which starts it at a fixed time
and moves it a microsecond a tick.

`monotonic` is the clock for intervals: the machine's monotonic clock
(detrytus platform.md, The monotonic clock), seconds and nanoseconds
since the machine started, read as `clock` is. Nothing sets it, so
`stepclock` does not move it, and the host's time being set does not
either; with `--clock` it moves a microsecond a tick too. Ticks are
steady but not seconds: how fast they pass in real time depends on how
the machine runs. trystd's `time::Instant` calls it (`now`, `elapsed`,
`duration_since`, adding and taking away a `Duration`), as do
`time::uptime()` and `thread::sleep(Duration)`, which sleeps a tick a
microsecond and again for what is left until the monotonic clock says
the time has passed (without a live console idle ticks take no time,
so it spins). `ping` times replies with it, `uptime` and `top` count
the uptime with it, `sleep 1.5s` (or `ms`, `us`) waits with it, and
`ntpd` measures round trips and remembers when it last heard from each
source by it, so a step does not upset either.

`stepclock` moves it. The machine's clock cannot be set, so the kernel
keeps an offset from it, which `clock` adds, and a step changes the
offset; it is gone at power off, as the machine has no battery to keep
it. Only init's children may step it, the servers and the programs
`/etc/init` names, which the person who wrote that file chose: what
the shell runs may not (`E_PERM`), as on Unix only root may. `sbin/ntpd`
keeps the clock right over the network (SNTP, RFC 4330): started from
`/etc/init` (the repository's starts it), it looks up `pool.ntp.org`,
or the server it is given, and each round asks up to four of its
addresses, its sources, steps the clock by the offset the one with the
shortest round trip found, says so in its log (`/var/log/ntpd`, Logs;
the console with no logd) the first time and for a step of 128 ms or
more, and waits 1,024,000,000 ticks (about 17 minutes on a live machine;
64,000,000 after a round nobody answered, which it reports once three
have come in a row, and which looks the name up again). `ntpd -q SERVER`
steps the clock once and exits, and `ntpd -n SERVER`, which anyone may
run, only prints each source's offset, round trip and stratum.

Between rounds ntpd serves as `ntp` (`NTP_PROTOCOL` 1), and
`sbin/ntpctl` asks it, as OpenNTPD's `ntpctl` or `ntpq -p` do: `ntpctl
-s status` says how many sources answer, whether and from which the
clock was set, and when it was last stepped and by how much; `ntpctl
-s sources` lists each source's address, its own reference, stratum,
when it last answered, the poll interval, which of the last 8 rounds it
answered (reach, in octal), the round trip and the offset, the one the
clock was set from marked `*` and one that missed the last round `?`;
`ntpctl` shows both. Its one call, `NTP_STATUS(buffer, size)`, copies
ntpd's state as text, so the two need share no layout:

```text
server pool.ntp.org 1024000000 1 1795833000 3600087488
source 10.0.0.2 2 1 1795833000 3600087488 280430 1 192.0.2.1
```

`server NAME POLL SYNCED STEPPED-AT STEP` (the poll interval in ticks,
1 when the clock has been set, when it was last stepped in Unix seconds
or 0, and by how many µs), then a line for each source, `source ADDRESS
STRATUM REACH WHEN OFFSET DELAY SELECTED REFID` (reach as a number,
the newest round lowest; when it last answered, Unix seconds or 0; µs;
1 for the source the clock was set from; its reference, four letters at
stratum 1 and an address above, `-` for none yet).
It steps rather than slews: the clock jumps, and may go back. Files
keep no times yet.

**Processes.** `proc` fills, for one process, `PI_STATE` (an `ST_`
value), `PI_PARENT` (`NO_PARENT`, −1, for none), `PI_PAGES` (its four,
its image's pages above its own, its block windows and its heap; 0
once ended), `PI_CPU` (the ticks it has run in
user mode: the kernel adds the time from `resume`'s return to user mode
to the next trap) and
its name, 8 code points and a 0 from `PI_NAME`, then three signal sets
(bit 2^sig for each): `PI_SIGMASK`, those the slot's own thread blocks,
and `PI_SIGIGN` and `PI_SIGCATCH`, those its process ignores and
catches. `PI_SIGIGN` and `PI_SIGCATCH` are the same for each of its
threads. Then where the slot's time went, as of `PI_TIME`, the clock's
low word as `proc` read it: `PI_SYS` (running in the kernel, waiting
for its lock included), `PI_READY` (ready, waiting for a hart),
`PI_IDLE` (waiting for work: `receive`, `recv`, `lookup`), `PI_CALL`
(its call waiting for a server to take it or answer), `PI_FUTEX` (a
futex or a `join`) and `PI_OTHER` (any other state: `sleep`, `wait`,
stopped, loading). With `PI_CPU` these are every tick since the slot's
first change of state, the stretch it is in now included, so two
readings' differences add up to the difference of their `PI_TIME`
exactly. The kernel counts them as it changes a slot's state: every
change goes through one function (`Proc::enter`, proc.tst), which adds
the ticks since the last to the word of the state it leaves. Each word
goes past the largest word, +H27, after some 44 days at a microsecond a
tick, as `PI_CPU` does. `PI_LOCK` is the part of `PI_SYS` the slot
waited for the kernel's locks. A slot waits for the kernel lock as it
enters the kernel from user mode, but for a timer trap, a device
interrupt, a load's or store's page fault and a call that runs without
it (`send`, `recv`, `notify`,
`futex`, `call`, `receive`, `reply`, `read`, `write`, `iocall` and the
copies; `yield`, `sleep`, `alarm`, `clock`, `monotonic`, `arm`,
`random`, `log`, `info`, `proc`, `hartinfo`, `getpid`,
`gettid`, `hart`, `getpgrp`, `getcred` and `orphaned`; `brk`, `window`,
`thread`, `drive` and `phys`: `free_calls` in
kernel/data.s), and `ktrap` adds the wait once
it holds the lock, in its hart's window (`lfold`, kernel/lock.s); a
trap that runs without it waits for it only if the slot was killed
(`on_kill`) or a page fault ends it (`on_fault`), and adds the wait the same way; a wait for
any other lock is added as the slot leaves `ST_RUNNING` (`kfold`, from
`Proc::enter`) or as its hart resumes it, and what a hart waits as it
picks the next is its own (`HI_LOCK`, no slot's), so a wait under
way counts as kernel time until it ends and neither word ever shows less
than it did; kernel work is `PI_SYS` less `PI_LOCK`, which one reading
may show high by a wait not yet ended. The harts' `HI_LOCK` together are
at least the slots' `PI_LOCK` together: a hart also waits with no slot,
after its `wfi`, as it starts and as it picks. A process's name is the
last part of the first argument `spawnw` gave it (`/bin/ps` is `ps`), or
for a program of the kernel image what it gave `name` as it started:
`init`, `consd`, `diskd`, `fsd`, `piped`, `netd`, `ipd`. Init starts
the shell from the disk with `sh` as its first argument, so it is `sh`. `ps` adds
the user each runs as, its effective id (`getcred`), by its name in
/etc/passwd, or as a number when that has none (Users).

```text
$ ps
  PID  PPID USER     STATE   PAGES       TIME NAME
    0     - root     receive     4      27426 init
    1     0 root     receive     5       9279 consd
    2     0 root     receive     5      26130 diskd
    3     0 root     receive    20     478552 fsd
    4     0 root     receive     9       3406 piped
    5     0 root     receive     6       1550 netd
    6     0 root     receive    19      22930 ipd
    7     0 root     receive     6      17565 logd
    8     - root     futex       4       1013 logd
    9     0 root     receive     4        761 nulld
   10     0 root     receive     4        764 zerod
   11     0 root     receive     4        764 randomd
   12     0 root     receive     6       4236 ntpd
   13     0 root     reply       7      46714 svcd
   14     0 root     wait        9      28040 sh
   15    14 root     run         5      64479 ps
```

`ps -o COLUMN,...` names the columns instead, in its order, each headed
by its name in capitals: `pid`, `ppid`, `user`, `state`, `pages`,
`time` and `name` are those above, and `sys`, `ready`, `idle`, `call`,
`futex` and `other` are the `PI_` state times, and `lock` is
`PI_LOCK`, a part of `sys`. With `time` the first six are a
process's every tick, so between two runs each process that lived
through both gains the same number of ticks, and the columns say where
they went (three harts, a `spin &` running; a thread is a row of its
own, as ipd's sender, 7, is):

```text
$ ps -o pid,name,state,time,sys,ready,idle,call,futex,other
  PID NAME     STATE         TIME        SYS      READY       IDLE       CALL      FUTEX      OTHER
    0 init     receive       7832      43599      45671    2302683     241878          0          0
    1 consd    receive      73410     314919      58730    2199385          0          0          0
    2 diskd    receive      12167      76730      33115    2523294          0          0          0
    3 fsd      receive     246882      63621      33207    2194730     100974          0          0
    4 piped    receive       3430      12407      20363    2413428          0          0          0
    5 netd     receive       1404      17359      22667    2407102          0          0          0
    6 ipd      receive      22220      18359      24424    2374400       2256          0          0
    7 ipd      receive        209       6490      24715    2391113          0          0          0
    8 sh       wait        138572     380694      78300          0     447328          0    1314046
    9 spin     run        2037511     113751      44949          0          0          0        469
   11 ps       run          95672      14031       9096          0      31679          0       9096
```

`top [-n COUNT]` clears the terminal and shows a header in the shape
of GNU top's, then the same table with each process's share of the
clock since the last screen (`CPU%`), every million ticks, until Ctrl-C
or COUNT screens (here the second of `top -n 2`, a `spin &` running, on
three harts):

```
top - 08:48:05 up 00:00:00, trylobite 0.1.0, load average: 0.08, 0.02, 0.01
Tasks:  11 total,   2 running,   0 ready,   9 waiting,   0 zombie
%Cpu-1:  95.9 us,   4.0 sy,   0.1 lk,   0.0 id
%Cpu0 :   9.8 us,   5.8 sy,   0.4 lk,  84.0 id
%Cpu1 :   0.1 us,   0.8 sy,   0.1 lk,  99.0 id
Mem   :    243 pages total,     96 free,    147 used  (19,683 trytes a page)
```

The time of day is the real-time clock's, the uptime the monotonic
clock's,
the load averages the kernel's, and a `%Cpu` line gives each hart's
shares of the ticks since the last screen in user mode, in the kernel,
waiting for the kernel's lock (`lk`, `HI_LOCK`) and idle (`hartinfo`). It reads all a screen shows first, and then
writes the screen in one write. It waits with `sleep`,
whose time is absolute, so the screens keep step. A sleeper is woken
by the hart that next schedules, and a hart with nothing to run sets
its timer for the earliest sleeper, so sleeping is neither a busy wait
nor, with nothing else running, a deadlock. A busy hart's slice is
`QUANTUM` (10,000 ticks, 10 ms at a microsecond a tick), counted from
when `pick` dispatches the thread (`PCB_SLICE`), not from each return
to user mode: a thread that keeps making system calls is preempted as
one that never makes any, and its slice includes its own calls, the
lock waits in them and the interrupts hart 0 serves while it runs. A
slice ends at the earliest sleeper's time if that comes first, so a
sleeper beside a busy process still wakes on time.

`kill [-SIGNAL] PID...` sends each process `SIGTERM`, or the signal
named (`-INT`, `-SIGUSR1`, `-s HUP`, `-9`), to any process but init
(`KILL_ANY`) that its user may signal.
`kill -l` lists the signals. A server ended this way is started again
by init, with what needs it, the shell included. `bin/kill` is Tryst,
over its trystd's `signal`.

## Messages for servers

A server is a process that serves others'
calls, as the file, disk, console and pipe servers do: `call` sends it four words and sleeps
until it replies with four of its own. The server takes calls one at a
time with `receive`, which says who called; while it holds a call, it
may copy to and from the caller's memory with `copyin` and `copyout`,
which is how a path or a buffer named in the call travels. A copy of
more than `COPY_UNLOCKED` trytes (`tryst/kernel/ipc.tst`) is made with
the caller's lock given (the copies run without the kernel lock): both
ranges are checked whole under it, which may grow a stack, the caller is
pinned (`PCB_PINNED`), and the lock is taken again once the trytes are
across. While pinned, the caller's pages stay:
only the server thread holding its call can answer it, a signal never
cuts a held call short, and a kill leaves it held until the copy unpins
it, which then readies it to end. Pages, once mapped, stay while their
process lives, so the walk without the lock finds what the check did.
Calls that
wait together are taken round robin by slot: the first process calling
after the one taken last, wrapping from the table's last slot to its
first, so none waits longer than a lap of the others (tests/test_ipc.py
pins the order). To find it, each server's record holds its calling
set (`PCB_CALLING`), a tryte for each slot, 1 while that process waits
to be taken, so the walk reads the server's own record, never its
callers'. The kernel also keeps the lowest and highest slots that may
be calling it (`PCB_CALL_LO`, `PCB_CALL_HI`) and walks the set between
those alone, the same lap; should it find nobody there while one calls,
it walks the whole set, so a mistake in them costs time, never a call. A process
that has called `receive` is told of every process that ends, before
any later call, so it can forget what it kept for one; a parent is told
of its own children ending even before it first calls `receive`, which
is how init learns of a server that ends while init waits for another
to register. A call to a
process that ends fails. A server asleep in `receive` with nobody left
to call it does not keep the machine from powering off.

Two notices let a server hear of things without a call, so it never
has to block anywhere but in `receive`. `notify(pid)` marks the caller
in process `pid`'s notices and returns at once; the next `receive`
there gives `NOTE_SIGNAL` naming the caller, once, however often it was
notified since. A server may notify a client that is calling it, and a
client a server it calls, without either waiting on the other: this is
how the network server tells the IP server a frame has come. `alarm`
gives a `NOTE_ALARM` from `receive` once the clock reaches its time, for
timeouts; a process has one alarm, and setting it again replaces it.
A process waiting for an alarm keeps the machine on, as a sleeper
does.

A `receive` gives one notice, and when several wait it takes them in
turn: an interrupt's, the alarm's, and the rest (a closed handle's, a
notification's, an ending's, in that order), starting from the one after
the turn that gave last. An alarm set again before each `receive`, and
already due by it, therefore cannot keep a notification waiting more
than one `receive`; in a fixed order it could keep it waiting for ever,
which once stopped the IP server hearing of frames while it sent a
window again.

A third tells a server that a caller whose call it holds has a caught
signal waiting: `NOTE_INTR`, naming the caller (Signals). The server
may answer the call now with what it has done so far, `E_INTR` if
nothing, or go on holding it.

A server acts on the notices it knows and ignores any other, going
back to `receive`: the kernel may give a notice a server was never
written for, and taking one for another (an ending, say) loses a
caller's call. A server need not answer `NOTE_INTR`; one that ignores
it holds the call until it would have answered anyway.

A server may hand a call it holds to another with `pass(pid, to, x,
y)`, and go back to `receive`: the call waits for `to` as if `pid` had
made it there, and `to` answers it, gives it descriptors and copies to
and from its memory as for any call. Its words are `PASSED`, the
passer's process, `x` and `y`. `PASSED` is below every `IO_` operation,
so no `call` and no descriptor sends it: a server that gets it knows
the passer named was the one that passed the call, which is how a
server trusts a check another made (the file server's permissions, for
the devices of #297). What the passer reserved for the call and did not
fill is free again, as after a reply. When `pass` fails the passer
still holds the call and answers it itself. The caller's `a4` and `a5`
come back as `x` and `y`, as a descriptor call's are rewritten. A
caught signal waiting for the caller when its call is passed cuts it
short with `E_INTR` at once, as it would a call just made: the new
server has done nothing of it yet.

A call is held by the thread that received it, not by the thread's
process: calls go to the slot they were addressed to, and `reply`,
`copyin`, `copyout`, `reserve`, `fill`, `give` and `pass` from any other
thread are `E_NOPROC`. A thread of a server may still answer a call it
did not receive if the thread that did passes it. What the call gives is
the process's: a descriptor it gives names the server's process, whichever
thread gave it (Descriptors), and `NOTE_CLOSED` for it comes to the
process's first thread. That fits a server whose first thread receives
every call and passes it on: it owns the handle table, and the other
threads only answer what they are passed.

`receive` never gives a server a call that is still waiting to be taken
from a process that is stopped or held (Job control): taken, the call
could be handed what comes for whoever runs next, such as console input
typed after Ctrl-Z. The call waits, whole, and when the process goes on
the kernel wakes the server to take it. Until then the caller is counted
in the server's calling set; a `receive` with nothing else to take walks
the calling slots, and sleeps without the walk of the whole set when
every caller counted is one it found there stopped or held.

## Names

A server makes itself known with `register(name, version)`
once it is ready for calls, and a client finds it with `lookup(name)`,
which gives the server's process number and its protocol version, so
the client can refuse a version it would misread. With `LOOKUP_WAIT`, a
client that starts before its server sleeps until the name is there;
with `LOOKUP_WHILE`, only while a given process lives, which is how init
waits for a server it has just started without hanging on one that ends
first.
The kernel keeps the names and drops a server's the moment it ends, so
a name that is found belongs to a live process; there is no separate
status.

There are 9 names, and 8 are spent: `console`, `disk`, `fs`, `pipe`,
`net`, `ip`, `ntp` (`sbin/ntpd`) and `svc` (`sbin/svcd`, protocol
`SVC_PROTOCOL`, which `sbin/svctl` asks; Services). One is left, so the
next server to want one should ask first whether it needs a name at all,
or can be reached through one of these.

## Drivers

The kernel keeps no device. A process
from the kernel image may `drive` a device source: the device's
registers are mapped into it, and the kernel only passes its interrupts
on. The driver `arm`s the source when it expects an interrupt, such as
after starting a command; the interrupt masks it again and reaches the
driver as a `NOTE_IRQ` notice from `receive`. While a source is armed
and some process waits on something (a call, a child, a name), the
kernel waits for the device, rather than call a client stuck whose
server waits on it. Once every process is asleep in `receive`, an
armed source does not keep the machine on: a frame or a key could only
reach servers with nobody left to serve. A device like the disk moves memory by physical
address, which `phys` gives; it could write any page, which is why a
program file read from the disk may not drive one.

When a driver ends, the kernel resets its devices (`device_reset`,
detrytus `docs/platform.md`, Resetting a device) before it frees the
driver's pages. Until then a device may still hold a buffer: the network
device nearly always has one, and would write the next frame into it,
whoever has the page by then. A command in flight and frames waiting in
the device are dropped, and the next driver finds the device as at boot.
The console moves no memory by itself and ignores a reset.

## Random numbers

The kernel keeps an entropy pool, as Linux does, and every random byte
a program gets comes from it (`kernel/rust/trykern/src/random.rs`). It
is in the kernel rather than a server because only the kernel can read
the machine's entropy source and see when interrupts come, and because
randomness has to work from boot, before any server runs, and go on
working whatever server dies. Its cryptography is not ours: ChaCha20
and SHA-256 are RustCrypto's `chacha20` and `sha2` crates.

- **The generator** is ChaCha20 under a 32-byte key. Each draw runs it
  from the key, keeps the first 32 bytes of the stream as the next key
  and gives out the bytes after them ("fast key erasure"): the key left
  behind tells nothing of the bytes already given.
- **Events** are the times of external interrupts (a frame arriving,
  a key pressed, a disk transfer ending): the hart's `cycle` count and
  the monotonic clock's nanoseconds, with the interrupt's source. Each
  is xored into the next two words of a ring of sixteen, which only
  collects them, so an interrupt costs a dozen instructions. Hashing
  each one would cost tens of thousands of steps with interrupts off,
  since SHA-256's 32-bit arithmetic is long on a ternary machine (and
  did: it made a ping to the machine's own address time out). Xoring in
  a value an attacker knows or picks takes nothing from what the ring
  holds; the hash at the reseed does the mixing.
- **Reseeding** makes the next key the SHA-256 of the old key, the ring
  of events and eight fresh words (some 342 bits) from the `entropy`
  CSR (detrytus platform.md, The entropy source). The first draw seeds
  the generator, with the boot's interrupts in it, and later draws
  reseed first once 1, 2, 4 ... seconds have passed since the last
  reseed, then every 64. Not at boot: a reseed is some 100,000 steps,
  which every boot would pay for a pool most runs never draw on.
- **`random()`** (63) gives 32 bits: four bytes of 32 drawn ahead, as
  Linux batches `get_random_u32`, so most calls run no ChaCha20 block.
  `trystd::random` fills buffers from it.

The `entropy` CSR is the hardware source: the host's `/dev/urandom` in
the emulator, and on real hardware a noise source (an FPGA's ring
oscillators, say) behind the same CSR, with nothing here changing for
it. Another source, such as a device of its own, would hand its bytes
to `random::stir`, which hashes them in for the next reseed. The output is
good while any one input is: with `detrytus run --seed N` the entropy
source is a repeatable stream, no use for keys, but interrupt timings
still go in; with `--seed` and `--clock` both, as the tests run, every
draw repeats exactly.

## Descriptors

Each process has `NDESC` (81), 0 to 80, in its record, and
each names a server and a handle that server gave out. The server is its
process, not the thread that gave the handle (Messages for servers). Only the server
puts one there, with `give` (or `fill`, below), into a process whose call it holds: the
console server's `CN_OPEN` gives `CONSOLE_HANDLE`, and the file server's
`open` hands over a handle for the open file. `read`, `write` and `iocall` on
a descriptor are calls to its server with an `IO_` operation and the
handle. `call` refuses those operations, so a server that gets one
knows the kernel brought it from a descriptor it gave out: a handle
cannot be forged. A process can copy its descriptors (`dup2`) and close
them, and a child starts with copies of its parent's, but those marked
`FD_NOINHERIT` (`fdflags`; `dup2` makes an unmarked copy); copies share the
open file, and its position, as after Unix's `dup`. When the last
descriptor naming a handle goes (closed, overwritten by `dup2`, or its
process ending), the kernel tells the server with a `NOTE_CLOSED`
notice, so a server never has to know who holds its handles; a server
that ends takes its handles with it. A call another thread had made on
the handle before it closed, and the server has not yet taken, fails
with −8 (`E_BADF`) as the notice is given: from then on the server may
give the number to something else, and no call from before reaches that. The shell opens the console as 0
and copies it to 1 and 2 (`STDIN`, `STDOUT`, `STDERR`), and every
program it runs reads and prints through them: `bin/hello` is a single
`write(STDOUT, ...)`. A console `read` gives what has been typed, at
least one code point and at most `n`, one to a tryte; `getc` is still
there for a code point too large for a tryte.

A server whose work can fail, or cannot be undone, reserves the
descriptor first and fills it last: `reserve(pid)` keeps the caller's
lowest free descriptor for it, and `fill(pid, fd, handle)` puts the
handle there once the work is done, just before the reply. A caller
with no descriptor free hears `E_MFILE` before anything is done, and
one that has the descriptor has all of what it asked for: the file
server's `open` empties (`O_TRUNC`) or makes (`O_CREAT`) nothing unless
it hands the descriptor over. A reserved descriptor names nothing:
`read`, `write`, `iocall`, `close` and `fdflags` on it are −8, `dup2`
onto it is −19 (`E_BUSY`), a child does not get it, and `give` and
`reserve` pass over it, so another thread of the process cannot take
it in the meantime. It is reserved for the server and the one thread
whose call it holds, and goes back to free when that call ends
unfilled: the reply, the server ending, or the caller's process ending.
In that last case `fill` is −2 (`E_NOPROC`) and the server knows nobody
has the handle; but a caller that ends after the fill, before the
reply, ends with its work done and unheard of. `give` is `reserve` and
`fill` at once, for a call with nothing to undo.

## Threads

A process may run more than one thread: `thread(entry, stack, arg,
tp)` starts one at `entry`, with `sp` = `stack`, `a0` = `arg`, `tp` =
`tp` and the caller's `gp`. A thread is a slot of the process table of
its own, so its registers, state, messages, alarm and name are its
own, every call that blocks blocks it alone, and two
threads run on two harts at once. Its number is its slot's, so calls,
sends and kills reach it by that number; `gettid` gives it, while
`getpid` gives its process's. What a process has as a whole, its threads
share through the record's `PCB_SPACE` (`tryst/kernel/thread.tst`):
its memory (its pages, block windows and heap, which `brk` grows for all
of them), its descriptors, its children (a thread's `spawn` makes a
child of the process, and any thread may `wait` for it) and its end. A
server's `receive` gives a caller's process in `a5`, so the file server
keeps one current directory per process, whichever thread asks.

`exit`, a fault or a kill in any thread ends the whole process, as on
Unix (a division by zero the thread catches as SIGFPE excepted, Signals): every thread is killed, and goes the next time the kernel would
run it, as a killed process does; the process waits as `ST_DYING` until
the last has gone, so no hart still runs in its address space when its
pages go back, and only then does its parent's `wait` see it end (with
the status the end began with). Killing a thread's number kills its
process. `thread_exit(code)` ends one thread alone, though not a
process's first, which owns the pages; the thread stays as a zombie
until another thread of its process collects its code with
`join(tid, JOIN_WAIT)` (or `JOIN_POLL`, which says `E_BUSY` while it
runs), or the process ends.

Threads wait for each other with `futex(address, op, value)`, under the
locks Rust's atomics make (detrytus docs/rust.md, Atomics): the word
at `address` is a `u32` as Rust lays one out, four trytes low byte
first. `FUTEX_WAIT` sleeps there while it holds `value` (`E_AGAIN` at
once if it does not), and `FUTEX_WAKE` wakes at most `value` of the
process's threads sleeping there. `FUTEX_WAIT_WORD` is `FUTEX_WAIT` for
a whole word, an aligned one (its address a multiple of 3, `E_FAULT`
otherwise), as Tryst's `AtomicWord` keeps its value: a lock there needs
no `u32` view of its word. A wake finds a thread by the address it waits
at, so `FUTEX_WAKE` serves both. The process's futex lock makes the
test and the sleep one step, and the wake takes it too, so a wake after
the holder's store is never missed.
Threads asleep on futexes or in `join` with nothing left to wake them
are a deadlock. trystd's `thread` and `sync` (`spawn`, `JoinHandle`,
`Mutex`, `Condvar`, `Arc`) are built on these. `bin/primes` counts primes
in threads that run on several harts at once. A Tryst program's are `thread::tst_thread`,
which starts each thread at the program's `fn thread(arg)` on a stack the
caller gives (lib/tryst-thread.s), `join` and `me`, and `sync`'s `RawLock`,
`Mutex` and `Condvar`, which sleep with `FUTEX_WAIT_WORD`. The IP server is the first server
with a second thread, its own start code making it (The network, Its two
threads).

## Signals

Signals are POSIX's, kept small (`tryst/kernel/signal.tst`),
and numbered as Linux numbers them: `SIGHUP` 1, `SIGINT` 2, `SIGQUIT` 3,
`SIGFPE` 8, `SIGKILL` 9, `SIGUSR1` 10, `SIGUSR2` 12, `SIGPIPE` 13, `SIGALRM` 14,
`SIGTERM` 15, `SIGCHLD` 17, and for job control `SIGCONT` 18,
`SIGSTOP` 19, `SIGTSTP` 20, `SIGTTIN` 21 and `SIGTTOU` 22, any of 1 to
`NSIG` − 1 (30) being one. A
set of signals is a word with the bit 2^`sig` for each. `kill(pid, for,
sig)` sends one to a whole process; who may send to whom is as `kill`
always allowed.

Each signal does one of three things to a process, which `sigaction`
sets: its **default**, which ends the process (and its parent's `wait`
says `WAIT_KILLED` with the signal in `a1`), for the stop signals
stops it (Job control), or for `SIGCHLD` and `SIGCONT` nothing;
**nothing** (`SIG_IGN`); or it is **caught** (`SIG_CATCH`). `SIGKILL`
always ends the process, and `SIGSTOP` always stops it: neither can be
caught, ignored or blocked. The kernel keeps, in the process's record,
the signals sent and not yet taken (`PCB_SIGPEND`), the sets it catches
and ignores, and one **signal entry** for every caught signal, the
address the last `SIG_CATCH` gave: which handler runs for which signal
is the program's own business (trystd keeps a table). A child starts
with what its parent ignores and blocks, and every other signal at its
default, as across Unix's `fork` and `exec`; a thread starts with the
mask of the thread that started it.

Each **thread** has its own mask of blocked signals (`sigmask`); a
signal goes to the process, and is taken by whichever of its threads
does not block it. One every thread blocks waits, pending, until a
thread lets it in. Sending marks the signal pending and sets
`PCB_SIGNOTE` in each thread that lets it in; `resume`, on its way back
to user mode, looks at that one word and calls `k$take_signal`, which takes
the lowest signal waiting and acts on it. A signal that ends the process
ends it at once, as `kill` always has, when some thread lets it in.

A caught signal runs the entry in that thread, between two of its
instructions: the kernel pushes a **signal frame** (`SIGFRAME` trytes)
below the thread's `sp`, holding its registers as the record keeps them
(`PCB_SP` to `PCB_T6`), its `pc` (`SF_PC`), mask (`SF_MASK`), the
signal (`SF_SIG`) and the trap behind it: for a fault (`SIGFPE`) the
trap's cause and `tval` (`SF_CAUSE`, `SF_TVAL`), for a signal sent 0 and
0; blocks the signal; and
starts the entry with `a0` = the signal, `a1` = the frame and `sp` just
below it. The entry ends with `sigreturn(frame)`, which puts everything
back, the mask too, so the thread carries on as if nothing had happened.
A stack with no room for the frame ends the process instead.

A thread waiting in a system call when a caught signal comes is woken
to run its handler at once, and the call then returns −28 (`E_INTR`):
any wait but a call a server has received (`ST_REPLY`), whose reply is
still to come. Such a call had not happened yet, so calling again is
always right, and trystd's system-call entry does, as Unix's
`SA_RESTART`. A call can also end with `E_INTR` without a handler: a
server's answer to a held call of a stopped process (below, and Job
control), and the console server's to a background read it sends
`SIGTTIN` (The console). Either way nothing of the call happened, and
`E_INTR` always means: call again. trystd's entry keeps a call's
arguments to call again with, since a descriptor call (`read`,
`iocall`) comes back with its registers made a `call`'s. trysys's keeps
them in the thread's six words at `tp`, so trystd's signal entry runs
the handler with `tp` at six words of its own (`signal_words`), and
sigreturn gives the thread its `tp` back.

A call a server holds is not cut short: part of it may have happened
(some of a write gone into a pipe), and only the server knows. When no
thread of the process can take a caught signal now (none running,
ready, or in a wait the kernel may cut short), the kernel tells the
server holding the call of each held thread that lets it in: each
such thread is marked (`PCB_INTR`) and its server roused
(`PCB_INTRS`), and the server's `receive` gives `NOTE_INTR` naming the
thread, before any other notice. The notice is checked as `receive`
gives it: it names the thread only if the server still holds its call
and a signal its mask lets in still waits, so a call answered in the
meantime, or a signal another thread took, gives none. Each mark names
a call at most once, so one signal gives each held thread's server at
most one notice, and a server that ignores it hears no more of that
signal. Every held thread's server is told, so that one which ignores
the notice cannot keep the handler waiting behind a call another would
answer; the first answer lets a thread take the signal, and the other
notices then name nobody. Two servers that answer before the handler
runs may both answer `E_INTR`, which is true of each call. A notice may
also come for a signal taken, or masked, just as the server looks: the
kernel reads the signal words without their locks, so the answer is an
`E_INTR` for nothing, which calling again puts right. The server
answers as the call stands: `E_INTR` for a call nothing of has
happened, so that calling again is right, or what has happened, such
as a write's count. The handler runs as the reply takes the thread back
to user mode. A caught signal to a stopped process is told of too, as
the kernel cuts short its other waits: the thread parks on its way out
of the call and runs its handler once it goes on.

A thread running or ready when a signal comes, which lets it in, takes
it on its way back to user mode, so the kernel wakes nobody and tells
no server then. If that thread blocks the signal first (`sigmask`, or
`sigreturn` putting back a mask that blocks it) or ends (`thread_exit`),
the kernel does then what it would have done without that thread: wakes
a thread in a wait it may cut short, or tells the server of each held
thread that lets it in, once for that signal. Blocking a signal already
blocked gives nothing up, and tells nobody again.

A stop tells the servers as well (Job control): stopping a process
marks each of its held threads, and the notice names one while the
server still holds its call and the process is still stopped, so a
`SIGCONT` before the server looks gives none. A stopped process must
not keep a call that takes what comes for whoever runs next, such as
console input typed after Ctrl-Z. A call the process has made and no
server has taken yet is not taken while it is stopped (Messages for
servers). An ignored or blocked signal tells no server. The pipe and
console servers answer `NOTE_INTR` (Pipes, The console).

Where the signals come from: Ctrl-C is `SIGINT` and Ctrl-Z `SIGTSTP`
to the console's foreground, and a background read of the console
`SIGTTIN`; the pipe server sends `SIGPIPE` to a process
writing to a pipe nobody can read, as well as failing the write with
`E_PIPE` (or answering how much went in, if some did before the
reader went); `alarm` with `ALARM_SIGNAL` sends `SIGALRM`; a child's end
or stop sends its parent `SIGCHLD`; `bin/kill` and the shell's `kill`
send any. A fault is not a
signal: it ends the process as `WAIT_FAULTED`, with the cause in `a1`.
No signal reaches one thread alone, but for `SIGFPE`, and nothing sends
`SIGTTOU` yet: a background job may write to the console.

`SIGFPE` is the one fault that is a signal, and the first taken
synchronously. A `div`, `rem`, `divr` or `remr` by zero traps with
cause 10 (`CAUSE_DIV_ZERO`, detrytus ISA 0.16). If the process catches
`SIGFPE` and the thread that divided does not block it, that thread
takes it at once: its frame goes on first, below any for a signal
waiting, whose handler then runs first, as one waiting signal's frame
goes on another's. The frame's `SF_PC` is
the division itself, so a handler that returns with `sigreturn` runs it
again, and it traps again, as POSIX has it. A handler either ends the
process or moves `SF_PC` past the division (3 trytes: no compressed
form divides), where the destination register is as it was. The
frame's `SF_CAUSE` is 10 and its `SF_TVAL` the `div`'s instruction word,
the word at `SF_PC`; trystd's `signal::trap` gives both to a Rust
handler. At its default, ignored, or blocked by that thread, or with no
room for the frame, it is a fault as before: the process ends, its
parent's `wait` says `WAIT_FAULTED` with cause 10, and the console says
so.

The console's line for a fault gives the trap's cause and `tval`, named
for what it is (detrytus isa.md 8.5): `process 3 faulted, cause 10
instruction 1907798` for an illegal instruction (cause 1, whose `tval`
is 0 for a privileged one) or a division by zero, and `cause 7 at
address -78732` for the rest, a page, access or alignment fault, a
breakpoint or a single step. Rust checks
a divisor before dividing, so only assembly, Trice and trynum's
`Word::wrapping_div` and `wrapping_rem` reach it. In the kernel a
division by zero is a panic. `kill` may send `SIGFPE` too, as any
signal.

The shell catches `SIGPIPE`, so that a built-in writing into a pipeline
whose reader has gone gets `E_PIPE` and the shell lives on; catching
rather than ignoring leaves its children `SIGPIPE`'s default. It says
nothing of a program `SIGPIPE` ended, as Unix shells do not.

trystd's `signal` module has it for Rust: `signal(sig,
Handler::Catch(f))` (or `Ignore`, `Default`; `f` takes the signal as a
`Word`), `kill(pid, sig)`,
`raise`, `block`, `unblock` and `set_mask` over a `SigSet`, `alarm`,
and `Child::signal` and `ExitStatus::signal` in `process`. A handler
should only set an atomic or end the process: printing or allocating
can wait forever on a lock the interrupted code holds. `tests/rsig.rs`
tries each.

## Job control

A process **stops** at `SIGSTOP`, and at `SIGTSTP`, `SIGTTIN` and
`SIGTTOU` unless it catches, ignores or blocks them, and goes on at
`SIGCONT`, whatever `SIGCONT` itself then does (`signal.tst`); a stop
and a continue each throw away the other waiting. Stopping sets
`PCB_STOP` to the signal and the note of each thread, and each thread
parks as `ST_STOPPED` the next time `resume` would take it back to user
mode, so one running on another hart stops within a timer slice. One
blocked in a call parks once the call ends; for a call a server holds,
the server is told of the stop (`NOTE_INTR`, Signals) and answers it as
it stands, `E_INTR` or what it has done, so a thread waiting on a
server parks then rather than whenever input or a reply would have
come, and after `SIGCONT` trystd makes the call again. A server that
ignores the notice holds the call until it answers anyway, as before.
A call the process made that no server has taken yet stays untaken
while the process is stopped, and is taken after `SIGCONT`, with no
`E_INTR` of the stop itself (Messages for servers).
Signals sent meanwhile are posted as to a running process: one whose
action ends the process ends it at once, stopped or not (`SIGKILL`,
`SIGTERM` by default). Caught and blocked ones wait, but a caught one
still cuts short what Signals says it cuts short: a thread queued for a
server or in a wait the kernel may cut short parks on its way out of
the call with `E_INTR`, and runs its handler after `SIGCONT`; one held
by a server is told of it as for any caught signal. Only a thread
already parked as `ST_STOPPED` takes nothing until `SIGCONT`.
`proc` reports a stopped process as `ST_STOPPED`
(`ps` says `stopped`), whatever its threads were doing.

Its parent hears of each stop once: `waitpid(pid, WAIT_UNTRACED)`
answers `WAIT_STOPPED` and the signal, at once if the stop has not been
told yet, and the parent is sent `SIGCHLD`. `wait`, and `waitpid`
without the option, go on waiting for the end. A stopped process whose
parent ends is sent `SIGHUP` and `SIGCONT`, as Unix does to a stopped
group its session leaves, since nobody is left to set it going.

**Process groups** (`tryst/kernel/jobs.tst`) are named by the leader's number, kept
in each member's record (`PCB_PGRP`). Init leads group 0, which the
servers join; a new process joins its parent's group unless the parent
chose another for its children with `setpgrp(PGRP_CHILDREN, ...)`
(`PCB_CPGRP`), and `setpgrp` moves the caller or a child to a new
group or one its own family is in. `killpg` signals a group's members,
those that descend from the sender (or, for a driver, from the process
it acts for), and `getpgrp` says which group a process is in.
`orphaned` says whether a group is orphaned, as POSIX has it: no process
of it has a living parent outside it that could continue it. With no
sessions, any parent outside the group counts; one that has ended
counts for nothing, since a process's children are left `NO_PARENT`,
not handed to init.

The shell starts a foreground job's first program in a new group and
the rest in that one, all **held** (`PCB_CHELD`, `PCB_HELD`): stopped
from their first instruction, with nobody told. It gives the group the
console, then releases it (`setpgrp(PGRP_RELEASE, g)`), so no program
of the job can read the console before its group has it. Held is not
stopped: a Ctrl-Z that reaches the group before the release stops it
for real, and the release leaves it so. A background job is started
in a new group, not held.

trystd has it as `process::set_group`, `set_children_group`,
`release_group` and `group`, `signal::kill_group`, `Child::wait_or_stop`
and `ExitStatus::stopped`, and `os::State::Stopped`.

## Users

Each process runs as a user and a group (`tryst/kernel/cred.tst`): a real, an
effective and a saved user id, the same three group ids, and up to
`NGROUPS` (9) supplementary groups, in its first thread's record
(`PCB_RUID` to `PCB_GROUPS`), so its threads share them. A new process
starts with its parent's, and init's record starts zeroed, so init and
everything it starts, the servers and the shell, run as root, user 0,
until a program changes its own: a login program checks a password,
then becomes the user and starts a shell. The kernel gives no number a
meaning but root's; names are for /etc/passwd and /etc/group, which
programs read (trystd's `users`) and the kernel never does.

The effective ids are the ones that count. `setuid(r, e, s)` and
`setgid(r, e, s)` change the three ids as Unix's setresuid and
setresgid: root may name any id, anyone else only one of the three it
has, so a setuid program can drop to the real user and back. Only root
may `setgroups`. `getcred` reads any living process's ids: the file
server asks it for each caller's, since it checks permissions itself
(docs/filesystem.md), and `ps` for its USER column.

A user signals only its own processes: `kill` and `killpg` with
`KILL_ANY` reach a process only for root, or when its real or saved
user id is the sender's real or effective one, as on Unix. A parent
signals its own children whatever they run as, and a driver acting for
a process (the console's Ctrl-C) is root anyway. `spawnw`'s `a5` starts
a child as another user, and `spawnas` as another user or group or
both, effective and saved, and with other real ids, for a root caller
only. The file server uses `spawnas` for a program file with the
setuid or setgid bit, leaving the real ids the caller's (it uses it
for every program file, `KEEP_ID` for a bit that is clear); a root
supervisor names the real ids too, so that its daemon has no 0 left
among its ids to setuid back to, and the supervisor never changes its
own real id, which would let the daemon kill it in between. `spawnas`
reads its record from the caller's memory as `getcred` writes its
buffer, and that may grow the caller's stack, as `getcred`'s buffer can.
A root client of the file server may name any of them for a program
file with `FS_SPAWNAS` (docs/filesystem.md); `sbin/svcd` names all
four to start a service.

trystd has the calls as `users::cred`, `getuid`, `geteuid`,
`getgid`, `getegid`, `setresuid`, `setresgid`, `setuid`,
`setgid` and `setgroups`, and reads `/etc/passwd` and `/etc/group`
(`user_by_uid`, `user_by_name`, `group_by_gid`, `groups_of`): lines
of `name:x:uid:gid:gecos:home:shell` and `name:x:gid:member,member`.
Its ids are whole words, as the kernel holds them (#223). A line of
`/etc/passwd` or `/etc/group` gives an id from 0 to u32::MAX; one with a
larger id is skipped. A field that is not UTF-8 on the disk, as one with a
single character from U+0080 to U+00FF is not, is read with substitutes, and
the line skipped if that field is its name, as two such names would read
alike. The other fields and lines are read as they are. The programs in
Tryst read a name as the trytes it is, whichever they are.
`bin/id` and `bin/whoami` say who a process is.

**Logging in.** Passwords are in `/etc/shadow`, a line per user,
`name:hash`, which only root may read or write (mode 600). A hash is
PBKDF2 over HMAC-SHA-256 (RFC 8018), written as passlib's
pbkdf2_sha256 writes it, `$pbkdf2-sha256$ROUNDS$SALT$HASH`, with a
random 16-byte salt from the kernel's `random` and 2,000 rounds; each
hash keeps its rounds, so a later default can be higher. None of it is
our own: `trycrypto::password` puts the RustCrypto crates' `pbkdf2`,
`hmac` and `sha2` together, and compares in constant time with
`subtle`. The programs, which are Tryst, are linked with it
(`lib/tryst-crypto.rs`). A password is hashed as UTF-8, also one typed
at the console with characters past ASCII; past U+4CE2 the console gives
another character than the one typed. `tools/fs.py hash PASSWORD` makes the same hash on the host
with Python's hashlib. An empty hash is no password; one that is not a
hash (`*`, `!`) is an account no password opens. While `/etc/shadow` is
there and cannot be read, no password opens any account, and no account
counts as having none.

- **`bin/login`** reads a name and a password, not echoed, checks
  the hash, then becomes the user (`trystd::session`: their groups,
  as `/etc/group` lists them and their own, then their group and user
  ids, all three), goes to their home, sets `USER`, `LOGNAME`, `HOME`
  and `SHELL` and runs their shell. A user with no password needs
  only their name. Every failure says only `Login incorrect`, a name
  with no such user asked for a password all the same. At the console,
  where it stays root to ask again, it starts each session from a
  process of its own (`login -s NAME`), since a child inherits all
  three of its parent's ids.
- **`bin/passwd [NAME]`** and **`passwd -d NAME`** change a password,
  or remove one (root only). They are setuid root (mode 4755, as
  `tools/fs.py` makes them): anyone may change their own, giving the
  old password first if there is one, root anyone's. The file is
  written anew beside the old, as `/etc/shadow.lock`, and renamed over
  it, by one `passwd` at a time (`trystd::shadow`); another waits up to
  5 seconds for it, and then says `busy`.
- **`bin/su [-c COMMAND] [NAME]`**, setuid root too, becomes NAME (root
  if none) and runs their shell or `sh -c COMMAND`, asking for NAME's
  password unless root runs it. A user with no password cannot be
  become by anyone else.

The console stays root's shell unless `/etc/init` says `login`, so a
new disk and the tests start as before; root has no password there,
and `sbin/sshd` lets root in by key only, and a user by key or by a
password once they have one.

## The environment

Each process has an environment: `NAME=value` strings, each ended by
0, and an empty string after the last, so that an empty environment is
a single 0, at most `ENV_MAX` (59,049) trytes in all. Its record holds
where the block is in its memory (`PCB_ENVP`, in the process's first
thread's record). Every spawn, of an image program (`spawn`) or a
program file (`spawnw`, `spawnas`), copies the parent's block to the
top of the child's stack, just below `USER_SP`, above its arguments,
makes that the child's, and starts it with `a2` pointing at it; with
`spawnw` or `spawnas` for another process the parent is that process,
so the file server, which starts programs with `spawnas`, gives each
its client's environment. A spawn whose parent's block has no end
within `ENV_MAX` fails with `E_2BIG`, or `E_FAULT` if it is not all in
its memory, and starts nothing. Init, with no parent, starts with an
empty one, and gives it to the servers and the shell.

`environ(address)` names another block in the caller's memory, checked
as a spawn checks it; the kernel reads it only when the process
spawns, so the process keeps it there, unchanged, until it names
another. A program that never calls it passes on what it was given.
trystd (`trystd::env`) reads the environment with `var`, `var_bytes`,
`vars` and `vars_bytes`; `set_var` and `remove_var` build a new block on
the heap and name it, and `Command::env` and `env_remove` change a
child's for its start alone. `Command` looks a name without a slash up
in the directories of `$PATH`, as the shell does, `/bin:/sbin` if it is
not set.

## The console

The console belongs to a process, the **console server** (`tryst/consd`,
started by `servers/consd/consd.s`), which drives it and registers as
`console`, protocol `CONSOLE_PROTOCOL`. A call to it with `CN_WRITE`, a buffer and a count
prints that many trytes and answers the count. The server copies the
buffer in and prints it 243 trytes at a time (`CHUNK`), so when part
of it is not the caller's, what came before that part is already
printed: the answer is then how many trytes were, as a pipe write's is,
and `E_FAULT` only when none were, so a caller that writes the rest
again prints nothing twice. With `CN_GETC` it answers with the next code
point typed, holding the call until there is one, and `GETC_NONE` once
the console has closed, or `E_INTR` if a caught signal or a stop ended
the wait, which means call again: of getc's negative answers, only
`E_INTR` is not the end of input. The reader takes no hart while it
waits: input reaches the server as an interrupt notice. `detrytus run
--input FILE` closes the console behind the file; `detrytus run` at a terminal
without `--input` passes each key as it is typed and closes at Ctrl-D;
in `detrytus debug` the console stays open, `input TEXT` types more
while a program waits, and `eof` closes it. The kernel still writes
its own messages, and `putc` and `puts`, to the console's output
directly: they are its log. The server's output goes through the kernel
too, a chunk at a time (`conout`, which only the console's driver may
call), but not into the log: each chunk is printed under `C`, the
console's lock, as the kernel's own lines are, so that on several harts
neither lands inside the other. Each hart gathers the kernel's lines in
a line of its own and prints it under `C` at its newline, when it fills,
or when the hart leaves the kernel (kernel/console.s), so a line of
up to `CON_LINE` code points is never cut by another hart's, whatever
locks it holds while it composes it. The server stored each tryte to the output
register itself before, from user mode, and a kernel line printed on
another hart meanwhile came out mixed into a program's
(docs/decisions/2026-12-25-the-console-server-prints-through-the-kernel.md).

Ctrl-C (code point 3) sends `SIGINT`, and Ctrl-Z (26) `SIGTSTP`, to
the console's **foreground**, which `CN_FOREGROUND` names: a process,
or, when it leads its process group (init's excepted), the whole group
(Job control), so that Ctrl-C ends every program of a pipeline. The
shell gives it each job it runs and takes the console back after, and
the server lets go of a foreground process that ends (a group's
leader only when the process that named it ends). The server sends
it with `kill`, or `killpg` for a group, on behalf
of the process that named it, which the kernel allows a driver, so it
can reach only that process's descendants. `SIGINT`'s default ends the
process, and the console is nobody's after; a foreground that catches,
ignores or blocks it (`KILL_CAUGHT`), or stops (`KILL_STOPPED`), keeps
the console. The server ends none of its reads itself: the kernel
names each held read whose thread is to run a handler for the signal or
whose process it stopped (`NOTE_INTR`, Signals), and the server answers
it `E_INTR`, so a handler runs at once, or a stopped reader leaves what
is typed after the key to the shell, and trystd reads again after the
handler or once the reader goes on. A read whose signal is ignored or
blocked goes on as if no key had come. A key read from the console ends
the server's pass over its input, and the kernel's notices come before
the console's next interrupt, so those reads are answered before
anything typed after the key is given out. A read is answered once,
with all it gets, so a held read has had nothing and `E_INTR` loses no
input; what is typed after the key goes to the next read. A member of a
stopped job that ignores `SIGTSTP` keeps its read while its group has
the console, as it would on a Unix terminal; once the shell takes the
console back it reads from the background, and gets `SIGTTIN` (below)
rather than the shell's input. `CN_KEYS` names a foreground as
`CN_FOREGROUND` does, but with Ctrl-C and Ctrl-Z read as keys: the
shell's, at its prompt.

While the console has a foreground, a process of another group that
reads it (init's group aside) is a background job, and is answered as
a Unix terminal answers one. If its process ignores `SIGTTIN`, or the
reading thread blocks it, the read fails with `E_IO` and no signal is
sent: it would stop nothing, and `E_INTR` would have the reader call
again for ever. So too, as on Unix, if its group is orphaned
(`orphaned`): no process of the group has a living parent outside it,
so a stop would never be continued. Otherwise the server sends its group `SIGTTIN` and
answers the read `E_INTR`, whatever `killpg` said: by default that
stops it, and it reads again once it goes on, in the foreground or to
be stopped again; a reader that catches it reads again after its
handler. The server decides before it sends, from `proc` on the
reader's slot (`PI_SIGIGN`, `PI_SIGMASK`) and `orphaned` on its group, since what a
kill returns comes after the signal; a reader gone by then gets `E_IO`.
To see a Ctrl-C while nobody reads, the server reads
console input into a buffer of its own, but only while a reader waits
(as much as the readers need) or a foreground process runs (all of it).
Ctrl-C and Ctrl-Z throw away what was typed before them, as a terminal does; with no
foreground process it is an ordinary code point, and one that ended
nothing (the process had ended already) waits in the buffer for the next
foreground process.

Input reaches a reader as typed, one code point per key, unechoed: the
server cooks nothing, so a program that edits a screen, as `vi` does,
reads keys straight from standard input and draws with ANSI sequences on
standard output. Any process may name `NO_FOREGROUND`; `vi` does, so
that a Ctrl-C reaches it as a key instead of ending it with a file
unsaved, and the shell names the next program it runs as usual.
When its input ends with changes not written, `vi` saves them beside the
file, as `FILE.save` (`FILE.save.1` and on if that is there), which only
its owner may read; `SIGTERM`, `SIGHUP` and `SIGPIPE` end its input
(`signal::end_input`, `tryst/trystd`).

**The console's size.** `iocall(fd, IO_WINSIZE)` on a console
descriptor answers 0, with the terminal's rows and columns in the
reply's next two words (a1 and a2 after the call), as the machine's
console registers say them: detrytus keeps them the size of the
terminal a live console runs in, following a resized window, and
`detrytus run --console-size ROWSxCOLUMNS` sets them; otherwise both are
0, not known. Asked of a file, a pipe or a connection, the call is
`E_INVAL`, so it also says whether a descriptor is the console, as
Unix's `isatty`. trystd's `io::terminal_size()` asks it of standard
output; `vi` asks before each screen and fills the console (24 by 80
when the size is not known), the shell's Tab list fills its width,
and `stty size` says it as `ROWS COLUMNS`.

## The disk

A block is one page, and a process's own page holds its code, so blocks
travel through **block windows**: up to nine pages, window `k` at
`V_BLOCK + PAGE × k`, at the bottom of the process's leaf table, clear
of its image and heap, each made by
`window` and freed when the process ends. The disk belongs to a
process, the **disk server** (`tryst/diskd`, started by
`servers/diskd/diskd.s`), which registers as
`disk`, protocol `DISK_PROTOCOL`: `IO_READ` or `IO_WRITE` on its
descriptor, with a block and a buffer (a window's address), fills the
buffer from the block or writes it to the block.

Only the file server may call it. The disk server serves descriptor
calls alone, on its one handle, and gives that descriptor (`DK_OPEN`)
only to its parent, init; every other call, and `DK_OPEN` from any other
process, is `E_PERM`. Init keeps it as `DISK_FD`, marked
`FD_NOINHERIT`, and clears the mark just for the spawn of the file
server, which inherits it; it opens it again each time the disk server
starts, since a server that ends takes its handles with it. A
descriptor call cannot be forged (`call` refuses `IO_` operations), so
no program can read or write the disk under the file server's
permissions, however it finds the server by name. `sbin/fsck`, which
reads the disk itself, asks the file server for each block
(`FS_BLOCK`, root only). The server has the disk move
the block into or out of a window of its own, by DMA, and copies it to
or from the caller with `copyout` or `copyin`; it takes other calls
while the disk works, and starts them in turn. Run with `detrytus run
--disk FILE --disk-blocks N`; the file keeps what was written for the
next run.

A driver's memory and its device's registers are ordered only by fences
(detrytus isa.md 5.5): `fence rw, o` before a command's store, so that the
device finds in RAM what the driver put there, and `fence i, rw` after the
load of a status that says a command is done, before the driver touches
that memory again. The disk server and the network server each have one
function for either access, with its fence (`dk_command`, `dk_status`,
`nt_command`, `nt_status`), and make those accesses no other way.

## The network

The network device (detrytus `docs/platform.md`, page −16) belongs to a
process, the **network server** (`tryst/netd`, started by
`servers/netd/netd.s`), which drives source
`SRC_NET` and registers as `net`, protocol `NET_PROTOCOL`. It moves
Ethernet frames, octets one to a tryte from the header on, and nothing
above them: ARP, IP and TCP are for a network stack to build on it.
Frames pass only through its descriptor: `IO_WRITE`, a frame and its
length, puts the frame on the wire and answers once it has left;
`IO_READ`, a buffer and its size, answers with the length of the next
frame to arrive, holding the call until there is one. A receive's buffer must hold the longest frame,
`FRAME_MAX` (19,683, a page) octets, or the call is `E_INVAL` as it arrives, so
that no frame is ever too long to give. A frame leaves the server only
when its reader has it: one whose copy to the buffer fails is answered
`E_FAULT` and stays for the next reader, and so does one whose reader
ended before its answer; either way it is news to the listener again
(below). `NT_ADDRESS`, a plain call anyone may make, gives the
interface's address, 24 bits in each of the reply's next two words. Frames pass through two block
windows of the server's, by DMA, and are copied to and from the caller,
as the disk server's blocks are. Sends wait their turn one per process,
and so do readers; a frame that arrives while nobody reads waits in the
server, and the device keeps nine more behind it. A network stack,
which must keep taking calls of its own, makes an `IO_LISTEN` call
instead of waiting in a read: the server then notifies it (`notify`)
once for each frame that waits with nobody reading, and its `IO_READ`
takes the frame at once. The server arms the device only while somebody waits
on it or listens, and an armed device keeps the machine on only while
some process waits on something, so a machine whose processes have all
finished still stops. Without a link, sends and receives fail with
`E_IO`.

Only the IP server may send and read frames, as only the file server
may use the disk (The disk). The network server gives its descriptor
(`NT_OPEN`) only to its parent, init, and answers `E_PERM` to every
other plain call but `NT_ADDRESS`, and to `NT_OPEN` from any other
process. Init keeps it as `NET_FD`, marked `FD_NOINHERIT`, clears the
mark just for the spawn of the IP server, and opens it again each time
the network server starts. So no program can put frames on the wire in
the IP server's name, read its traffic, or take its frames by listening,
however it finds the server by name.

Above it, the **IP server** registers as `ip`, protocol `IP_PROTOCOL`:
the TCP/IP stack. It is Tryst, `tryst/ipd`, built as the file server
is (`tools/server.py`), with `servers/ipd/ipd.s` its start code and its
system calls, and `tryst/octets` its binary data: a header's fields in
network order, a 32-bit value, and the checksum over `bsum`. It speaks
ARP and ICMP
echo over IPv4. It answers ARP requests for its address and keeps what
ARP tells it in an eight-entry cache, and answers pings. `IP_PING`, an
address, a sequence number and a time limit in ticks sends an echo
request, asking ARP for the next hop first if the cache lacks it, and
answers with the ticks the reply took, or `E_TIMEDOUT` (its `alarm`
ran out), `E_NOROUTE` (off the network with no gateway), or `E_BUSY`
(one ping is under way at a time). `IP_ADDRESS` gives its address,
prefix length and gateway, `10.0.0.2/24` and `10.0.0.1` at boot, and
`IP_CONFIG` sets them. An address is a word, a.b.c.d being
a × 2²⁴ + b × 2¹⁶ + c × 2⁸ + d.

It carries UDP too. A process binds one port with `IP_BIND` (0 picks a
free one from 49152 up). `IP_SEND` takes a buffer that starts with the
address and port it goes to, four octets and two, then the data, up to
`DATAGRAM_MAX` (1,472) octets, what an Ethernet frame of 1,514 carries
(a longer datagram that arrives is dropped). The data must be octets:
it goes into the frame as it is, and the network device refuses a frame
holding a tryte that is not one, so such a send is `E_IO`. `IP_RECEIVE` fills a buffer
the same way with the sender's address and port, waiting up to a time
limit in ticks, or for ever with 0. Its buffer must hold the longest
datagram, `DATAGRAM_MAX` + 6 (1,478) octets, or the call is `E_INVAL`
and takes nothing, so that no datagram is ever too long to give. A
datagram that comes while its process is not receiving is kept, in one
of ten slots in one of the server's block windows, for its next receive;
when the slots are full it is dropped, as UDP may. A receive whose copy
into its buffer fails is `E_FAULT` and leaves the datagram for the next
receive, kept as any other, so dropped if it came to a waiting receive
when the slots are full. A datagram to port 7 that nobody has bound is
sent straight back: the echo service. A port goes with its process. A
send to a host whose Ethernet address is not known waits for ARP, one at
a time, and fails with `E_TIMEDOUT` if nobody answers.

And it carries TCP. A connection is a descriptor, reserved before the
work and filled last (Descriptors): `IP_CONNECT`, an address and a port,
answers with one once the handshake is done, or with `E_REFUSED` (the
other end reset it: nothing listens there), `E_TIMEDOUT` or `E_NOROUTE`,
or `E_NOSPC` (no connection free that a listener has not reserved, or the
server's heap cannot grow for a new one's buffers). Its descriptor is reserved when the call
arrives, so a caller with none free hears `E_MFILE` before anything is
sent, and keeps it reserved through the handshake; another thread of the
process can connect meanwhile, with a descriptor of its own. A process
listens on one port with `IP_LISTEN(port, limit)` (port 0 stops, and
ignores the limit), and `IP_ACCEPT` waits for a connection to it: the
descriptor, then the other end's address and port. An accept with no descriptor free is `E_MFILE` and leaves the
connection queued as it was, with what came on it, for a later accept;
the other end hears nothing of it. The handshake does not wait for
accept: up to `NTCP` (32) connections at once, in use or waiting to be accepted,
shared out by the listeners' limits (below). `read` on a connection waits for data and gives 0 once the
other end has closed; `write` waits until all of it is queued; either
fails with `E_RESET` once the other end reset the connection, or
`E_TIMEDOUT` once it stopped answering, except that a write with some of
it queued when that happens answers how much went in, since the other
end may have had some of it; the next write is the error (a read gets
anything still unread first). A read after the other end's `FIN` gives
the end of the data, 0, even if a reset or a timeout came later: the
`FIN` is answered before the error is looked at, and nothing on the read
side is lost. Only an error before any `FIN` fails a read. A read whose
copy fails takes nothing, and a write adds only what was copied before
the failure. A read whose copy into the caller's buffer fails is
`E_FAULT` and leaves the octets for the next read, and so does a read
whose caller is killed before the server's answer reaches it: the read
happens when the answer arrives, and only then does the window the
server offers grow by what it took. A write goes in as the connection's
buffer has room, each part copied from the caller before it is queued:
one whose copy fails before any of it is in is `E_FAULT`, and one that
fails part way answers how much is queued, which is sent. What is
written must be octets: the server queues and copies trytes as they
are, the network device refuses a frame holding one that is not an
octet, and so every segment carrying it fails and is sent again until
the connection times out and the writer gets `E_TIMEDOUT`. `iocall(fd,
IO_SHUTDOWN)` ends writing, so the other end reads to its end while this
one still reads, and closing the last descriptor closes the connection
once what was written has been delivered. A listener that ends resets
what it had not accepted. A connection to port 7 that nobody listens on
is the echo service.

**Listener limits.** Every listener has a limit, `limit` in `IP_LISTEN`:
the most connections its port may hold at once, waiting to be accepted,
accepted or closing, each counting until its entry is free again (the
echo service's and outgoing connections do not count to a listener, even
on its port). 0 is `LISTEN_DEFAULT` (4), below 0 is `E_INVAL`. A SYN
past the limit is dropped, never answered with a reset, so the client
sends it again as it does when ipd has no entry free; it is taken once
one of the port's connections is gone. A limit is also a reservation:
ipd keeps the port's limit in entries for it, and what the port does not
hold is held back from everyone else, so one busy port cannot take the
entries another needs. The limits of all listeners together may be at
most 28, the 32 less `UNRESERVED` (4), which no reservation may cover.
An `IP_LISTEN` that would pass it is `E_NOSPC`, and changes nothing: a
caller that listened before keeps its port and limit. A listen again
replaces the port and limit, checked as if the old reservation were gone.
`IP_LISTEN` with port 0, and the end of the process or thread that
listened, free the reservation at once, but not the entries. After a
stop, the connections not yet accepted stay queued to that process or
thread, each holding its entry, until it ends (or accepts them, having
listened again); its end resets those at once and frees their entries.
Accepted connections hold theirs, after a stop or an end, until each is
free. An outgoing connection (`IP_CONNECT`)
or a SYN to the echo service is taken only while more entries are free
than the listeners hold back, so a connect with none is `E_NOSPC` and
such a SYN is dropped; with 28 reserved, that is the 4 unreserved
entries and no more. A SYN to a listener under its limit takes an entry
only while more are free than the other listeners hold back: it may use
what its own port holds back and what nobody does, never another
port's. Entries counted to no listener (a thread's accepted connections
once it listens on another port, the unaccepted ones of a stopped
listener, a stopped service's closing ones) can leave fewer free than
are held back, and the SYN is then dropped until some are free.
Counting walks the 32 entries on each SYN and connect. A SYN to port 0 is refused, as one to any port nobody listens
on. A reservation is of entries only: an entry's rings are taken from
ipd's heap when it is first used, so a machine too small for the heap to
grow still drops SYNs.

**Time limits.** `iocall(fd, IO_TIMEOUT, read, write)` gives the
connection a limit for each, in ticks: from then on a read that waits
`read` ticks with no data answers `E_TIMEDOUT`, takes nothing and leaves
the connection as it was, so a later read can still have what comes;
a write that waits `write` ticks with none of it going in answers how
much went in, or `E_TIMEDOUT` if none did, and the connection stays
open. A write's wait starts again each time part of it goes in, so a
peer that keeps reading is never cut off, however long the whole write
takes. 0 waits for ever, as a new connection does; below 0 is −10. The
limits are the connection's, not the descriptor's or the caller's:
every descriptor naming it and every thread sees the same ones, and a
call already waiting keeps the deadline it was given (a write until
part of it goes in). The server's one
alarm covers held calls with a limit along with the connections' own
times; one without a limit sets none, so an idle machine stays idle.
`E_TIMEDOUT` is also what a connection that stopped answering gives, and
a caller cannot tell the two apart. The ticks are the time CSR's, a
microsecond each by convention (trystd's `TcpStream::set_read_timeout`
and `set_write_timeout` take a `Duration` that way) but steps of the
machine, which the server's own work spends too: sending one window
takes about a million on a looped link, so a limit near that can pass
before the server sees an acknowledgement already on its way.

Each connection holds 78,732 octets each way, four pages, in rings on
the server's heap: the room left in its receive ring is the window it
offers. A connection's two rings are taken from the heap the first time
its entry is used and kept for the next connection in that entry, so the
heap grows only to the most connections open at once, up to 256 pages
with all 32 open (8 each); when it cannot grow, a connect is `E_NOSPC`
and a SYN to a listener is dropped (the other end sends it again). A
segment carries up to 19,629 octets, what a page-sized frame holds (the
MSS the server asks for), or less if the other end's MSS says so (536 if
it says nothing). Windows are scaled
(RFC 7323) when both SYNs offer it: ours by 2, so the window field
counts four octets and offers a whole ring, the other end's by what its
SYN says (at most 14); a SYN's own window is never scaled. A scaled
window offers up to 3 octets less than the room. The window slides: as
many segments go as the other end's window takes, and each
acknowledgement makes room for more. If the oldest octet out is not
acknowledged in time, everything from it is sent again (go-back-N:
segments that come out of order are dropped, and a segment partly
received before keeps only its new part), the timeout doubles, and after
six tries the connection gives up. The timeout comes from measured round
trips, as RFC 6298 has it: 1,000,000 ticks until one is measured, then
the smoothed round trip plus four times its variation, from 100,000 to
2,400,000 ticks; one segment at a time is timed, and never one sent
again. A closed window is waited for, since the other end says when it
opens; if it stays closed past the timeout, one octet probes it, and
probing does not count as a try. Sequence numbers start from the clock.
There is no TIME-WAIT: a connection is forgotten once both ends have
closed, so a late copy of the other end's FIN gets a reset. A connection
the program has closed gets five minutes of real time to end, and is then
reset: an other end that keeps its window closed, or takes an octet at a
time, and answers every probe would hold its entry for ever. A read or
write in which another thread waits when the last descriptor closes, or
which is still on its way to `ipd`, is answered then: the write with how
much went in, if some did, else `E_BADF`.

**Its two threads.** The IP server does all its work on one thread, and
a second, its sender, only puts TCP's frames on the wire
(`tryst/ipd/tx.tst`), so that the server goes on serving while the
network server sends one, which it answers only once the device has. A
segment is built in a slot of a two-frame ring, block windows 3 and 4,
and queued; the sender sends the slots in order. They share only the
ring and its record, with no lock: the server's thread alone moves the
ring's tail, the sender alone its head, both sequentially consistent,
and a slot's length is written before the tail passes it. The sender, with nothing queued, sleeps in `receive`, woken
by the server's thread's `notify`, so that it counts as a server asleep
in `receive` when the machine powers off; the server's thread, with both
slots queued, sleeps in a futex until the sender has sent one. ARP's,
ICMP's and UDP's frames are sent by the server's thread from window 0
and waited for, so a ping still answers with a send's failure. The
sender is a slot of the process table (`ps` lists it as `ipd`), so every
process started after the IP server has a number one higher than
before.

Names come from a name server, whose address the IP server keeps for
programs but never asks itself: `IP_NAMESERVER` with an address sets
it (0 for none) and with `NS_KEEP` only reads it; either way the answer
is the one it was, 10.0.0.3 at boot, where detrytus's `--net user`
plays one. trystd's `net::lookup_host` is the resolver, a stub as on Unix, and
`names::lookup` of the Tryst trystd the same one for Tryst programs: it
binds a free UDP port, sends one query for the name's A records with
recursion desired, and waits 200,000 ticks for the answer, three times
before `E_TIMEDOUT`; it gives up to as many addresses as asked for, or
`E_NOENT` (NotFound) for a name that does not exist or has none (in Tryst all
there are, or a `Failure` that says which). `net::host_address`
(`names::address` in Tryst) takes a.b.c.d as it stands and resolves anything else, which is how
the tools take names.

A datagram sent to 255.255.255.255 goes to every host on the wire
(Ethernet address ff:ff:ff:ff:ff:ff), with no route and no ARP, and a
datagram to 255.255.255.255 comes to its port as if to the machine's own
address (its checksum taken over that address); nothing else to
everyone is taken, and the echo service answers no broadcast. That is
what DHCP needs: **`sbin/dhcp`** broadcasts a DISCOVER from port 68, takes
the first OFFER, REQUESTs it, and gives what the ACK says to the IP
server (`IP_CONFIG` and `IP_NAMESERVER`): the address, the prefix length
from the mask, the first router and the first name server. It asks from
the address the machine has, not 0.0.0.0 as RFC 2131 says, so the
machine works on while it asks; servers answer to everyone. `dhcp -n`
asks and prints, setting nothing; `dhcp -d`, which svcd starts as `_dhcp`
(`/usr/share/svc/dhcp`, Services),
keeps the lease, asking again (a REQUEST for the address it has) at half
of it, and starts over after 60 s when nobody answers; with no answer
at all the machine keeps 10.0.0.2. detrytus's `--net user` leases
10.0.0.15/24.

**`sbin/sshd [-p PORT] [-n COUNT] [-h HOSTKEY] [-a AUTHORIZED_KEYS]`**
is a secure shell server (SSH 2, RFCs 4251-4254) on port 22, and
**`bin/ssh [-p PORT] [-i IDENTITY] [-l USER] [-T] [USER@]HOST
[COMMAND...]`** its client; both speak to OpenSSH. They speak one modern
suite and nothing else: curve25519-sha256 key exchange with OpenSSH's
strict key exchange, ssh-ed25519 keys and chacha20-poly1305@openssh.com.
The protocol is ours (`tryst/tryssh`), the cryptography is not:
`crates/trycrypto` holds audited crates (RustCrypto's sha1, sha2,
chacha20 and poly1305, dalek's curve25519, x25519 and ed25519), with random
numbers from `random()` (call 63). sshd makes its host key,
`/etc/ssh/ssh_host_ed25519_key`, when its first client connects
(making one is some 9 million steps, too long to hold up boot), and takes
any user of `/etc/passwd`: by public key, from the user's
`~/.ssh/authorized_keys` (`-a` takes a pattern, `%h` the user's home
and `%u` their name, as OpenSSH's AuthorizedKeysFile; root's home is
`/`), which counts only if it is the user's or root's and nobody else
may write to it. A line's options hold, as OpenSSH's (`sbin/sshd/allowed.tst`):
`command="..."` runs in place of what is asked, which the program finds in
`SSH_ORIGINAL_COMMAND`; `from="..."` takes addresses, `*` and `?` in them,
`ADDRESS/PREFIX` and `!` (host names match nothing); `expiry-time="..."` is
in UTC; `restrict` and `no-pty` give no terminal. Options about what sshd
does not do, forwarding among them, change nothing, and a line with one
that is damaged or not known, or a `cert-authority`, lets nobody in: sshd
says why. A user may also sign in by password, checked against `/etc/shadow` as
`login` checks it. A user with no password cannot sign in with one,
and root signs in by key only
(OpenSSH's `PermitRootLogin prohibit-password`); a name that is no
user's is refused after as long a check as a wrong password. A client
that has not signed in after ten minutes of real time is dropped, by a
thread that waits for that and ends the process, so that those that say
nothing cannot hold the port's four connections (`LISTEN_DEFAULT`) for
ever. Each
connection gets a process of its own (`sshd -i FD`, the connection its descriptor FD),
which, once the client has signed in, becomes the user for good (their
groups, group id and user id), goes to their home and runs the command
it asks for with their shell's `-c`, or the shell, with `USER`,
`LOGNAME`, `HOME` and `SHELL` set, and standard output and
error on one pipe, as a terminal would have them; with a terminal
asked for, Ctrl-C reaches the program as `SIGINT`. The client checks
the server's key against `~/.ssh/known_hosts`, adding a host it has
not seen and refusing one whose key changed. A line's names may be patterns
(`*`, `?`, `!`) or hashed, as `ssh-keygen -H` leaves them, and a key on a
`@revoked` line is refused for the hosts it names, whatever other lines say;
a `@cert-authority` line is passed over. A host known only by a key of another
type is refused as well. It signs in with
`~/.ssh/id_ed25519`, or a password typed on the console if the server
takes one, and asks for a terminal when it runs on the console: `~.`
at the start of a line ends it. It exits with the remote program's
code, or 255. **`bin/ssh-keygen [-f FILE] [-C COMMENT]`** makes a key
(`~/.ssh/id_ed25519` and `.pub`, in OpenSSH's own formats, so either
side's keys work on the other), and `-l -f FILE` prints a key's
fingerprint, `-y -f FILE` its public line. Keys protected by a
passphrase are not read. There is no rekeying yet: a second key exchange,
which OpenSSH starts after about a gigabyte, ends the session. Text goes over
the connection as octets: one from 0 to 255 as it is, any other
character as its UTF-8.
svcd starts `/sbin/sshd`, as root (`/usr/share/svc/sshd`, enabled by the build); with `--net user`, detrytus'
`--forward 2222:22` lets the host's `ssh -p 2222 root@localhost` in,
and the machine's `ssh 10.0.0.1` reaches the host's own sshd.

`bin/ping HOST [COUNT]`, `sbin/ifconfig [ADDRESS/PREFIX [GATEWAY]]`
(`ifconfig nameserver ADDRESS` sets the name server), `bin/host NAME
[SERVER]` and `bin/nc` are its tools in the shell; a HOST is an address
or a name. `nc HOST PORT` connects,
sends its standard input, shuts down writing and prints what comes
back until the other end closes; `nc -l PORT` accepts one connection
and prints what it sends; `-u` before either does the same with UDP
datagrams. One direction at a time: there is no waiting on two
descriptors at once, so a peer that sends a lot back before it has
read everything waits for nc as nc waits for it. What nc sends must be
octets, 0 to 255: it refuses other input, which the network device does not
take, and which TCP would send again until it timed out.

Run with `detrytus run --net loop` for a link that hands every frame
back, where pinging the machine's own address runs the whole exchange,
or `--net udp:LOCAL,PEER` to carry frames over UDP to another machine
(detrytus `README.md`): give the second one another `--mac` and
another address with `ifconfig`, and run both with `--live` so that
their clocks keep to real time. `--net user` reaches the host's
network through a gateway detrytus plays at 10.0.0.1, the default
gateway, which translates to the host's sockets and stands for the
host itself, answers names at 10.0.0.3 from the host's resolver,
leases addresses by DHCP, and forwards host ports into the machine
with `--forward` (detrytus `docs/platform.md`). The tests start the servers with
`run(..., net=True, link="loop")`, or `ip=True` for both.

## Files

The disk can hold a filesystem, shaped like a Unix one: inodes with
permissions, owners and times, nested directories with `.` and `..`,
and files reached by path through file descriptors, all kept in one
copy-on-write B-tree ([`docs/filesystem.md`](filesystem.md)). The
kernel knows nothing of it: a process, the **file server**
(`tryst/fsd`, in Tryst on `tryst/tryfs`, the port of the `crates/tryfs`
crate that the host's disk tool builds on, with `servers/fsd/fsd.s` its
start), reads it into its block
windows and answers `call`s to open files and to make and
remove files and directories, and descriptor calls to read, write and
list what was opened, keeping each open file and each process's current
directory and umask; each call that changes something is a transaction,
on the disk before the reply or not at all. It registers as `fs`,
protocol `FS_PROTOCOL`, and clients find it by that name. It
also starts program files: a program from the disk is the file server's
doing, not the kernel's (`spawnw`). `tools/fs.py` makes and changes
filesystems on the host, and stores a `.s` or `.dti` file as a program,
in `/bin`, or in `/sbin` for one of the repository's `sbin/`. trystd's
`fs` gives a program the modes: `OpenOptions::mode`, `DirBuilder` (with
`mode`) and `umask`/`get_umask`; `create_dir` and a create that names no
mode ask for 0o777 and 0o666, so the default umask makes them 0o755 and 0o644.

**`/dev`.** The file server keeps `/dev` in memory: the devices that
their servers registered, each a process of its own, and nothing else,
so a name no server has registered cannot be made there. init holds the
one descriptor that grants names; an `open` of a device is checked
there and handed to its server with `pass` (docs/filesystem.md,
Devices). `/dev/null`, `/dev/zero` and `/dev/random` are
`sbin/nulld`, `sbin/zerod` and `sbin/randomd`, which `/etc/init` starts
(The shell, below), as it does `sbin/logd`, which serves `/dev/log`
(Logs, below).

**`/bin` and `/sbin`.** As on Unix, `/bin` holds the tools anyone uses
and `/sbin` the system's own programs: the daemons (`dhcp`, `ntpd`,
`sshd`, `httpd`, and `svcd`, which starts most of them), the
device servers (`nulld`, `zerod`, `randomd`, `logd`), the
tools for running the machine (`fsck`, `ifconfig`, `ntpctl`, `svctl`) and
`nologin`, the shell of an account nobody logs in to. Their sources are in `bin/` and
`sbin/`, and `make` and the tests put each directory's programs in its
namesake on the disk. Both are on the default `$PATH`, `/bin:/sbin`:
there are no users yet, so everyone is the administrator.

**fsck.** `sbin/fsck [-v]` checks the filesystem the file server has
mounted, with `tryst/tryfs`'s checker, the port of the one behind the host's
`tools/fs.py check IMAGE` (docs/filesystem.md, The host tool): what
mounting found wrong with either superblock, each node's sum and the
one its parent records, levels, no block used twice, keys in order,
entries, links and sizes, extents, every inode reachable, the
superblock's counts. It reads the
disk itself, into its own block windows, through the file server's
`FS_BLOCK`, which reads each block from the disk, not from its cache,
and serves only root (only the file server holds the disk: The disk);
it writes nothing. That is safe while the file server works on, because
the tree a superblock names is never written over until a newer
superblock is on the disk: `fsck` reads the newer commit number
(`SB_SEQ`) of the two superblocks before and after (they are written in
turn, so one alone stays still across every other commit), and if a
commit came in between it checks again, up to three times. It prints
each problem on a line and exits with 0 (sound), 4 (problems found) or
8 (it could not check), the BSD and Linux numbers. It could not check
when there is no filesystem on the disk, when a read failed for any
reason but a block past the disk's end (`fsck: cannot read the disk`,
whichever block it was, the comparison's reads included, and whether
a server refused it or was gone: a disk not read is not a
damaged filesystem; `fsck: only root may read the disk` for another
user), or when the disk changed under every
try. With neither superblock usable it says `both superblocks are
unusable`. `-v` adds the inodes and blocks in use. It repairs nothing.

## Pipes

Pipes come from a process, the **pipe server** (`tryst/piped`, started
by `servers/piped/piped.s`, registered as `pipe`): `PP_PIPE` gives the
caller a read end and a write end as descriptors. It reserves both
before it takes a pipe and fills them last (Descriptors), so a caller
with fewer than two free hears `E_MFILE` with neither given and no pipe
taken. A read waits for something to read and gives 0 once no write end
is left; a write waits until all of it is in (a pipe holds 729 trytes)
and is `E_PIPE` once no read end is left, with `SIGPIPE` (Signals). A
write that has put some of itself in when the last read end goes answers
how much went in, with `SIGPIPE` all the same, as Linux's does: a reader
may have had that part before it went. The next write is `E_PIPE`.

A read or write whose copy fails takes or adds nothing. A read whose
copy into the caller's buffer fails is `E_FAULT` and leaves the trytes
in the pipe for the next read. So does a read whose caller is killed
before the server's answer reaches it, even after its copy: the read
happens when the answer arrives, and a caller killed after that was
killed after its read. A write goes in up to 243 trytes
at a time, each copied from the caller before the pipe changes: one
whose copy fails before any of it is in is `E_FAULT`, and one that
fails part way answers how much went in, since a reader may have that
already.

A caught signal to a caller whose read or write the server holds
(`NOTE_INTR`, Signals) ends the call as it stands. A held read has
taken nothing, since a read waits only while its pipe has nothing for
it: it answers `E_INTR`, and what is written later goes to the next
read. A held write answers how much of it went in, or `E_INTR` if none
did, so that trystd writes the rest, or all of it, again, and no tryte
goes in twice. A stop ends a held call the same way: a stopped reader's
read answers `E_INTR`, and what is written while it is stopped waits in
the pipe for its next read, made once it goes on; a stopped writer
learns how much went in and writes the rest then.

## The shell

Program 0 of the `shell.s` build is init (`tryst/init`, started by
`servers/init/init.s`). It starts the console, disk and file servers in
that order, waiting for each to register its name before the next, then
reads **`/etc/init`**, which says what else to start, then starts that,
then the shell, `/bin/sh`
(`bin/sh/main.tst`), through the file server as it starts the programs of
`/etc/init`, and then waits in `receive` for its children to end.

`/etc/init` is text, a line at a time; an empty line, or one that
starts with `#`, says nothing. A line names either

- one of init's other servers, `pipe`, `net` or `ip`, by the name it
  registers: init starts it, and what it needs (`ip` needs `net`), in
  init's order (pipe, net, ip) whatever the file's, waiting for each to
  register; or
- a program file, by a path that starts with `/`, and its arguments,
  words split at spaces (no quoting): init has the file server start
  it, after the servers and in the file's order, as root, in a process
  group of its own, with the console as its standard output and error
  and no standard input, and says `init: started /sbin/svcd, process 7`.
  Daemons are not program lines but services of `/etc/svc.d`, which the
  program line `/sbin/svcd` starts, each as its own user (Services,
  below); a program line is for what must be init's own child, as
  `ntpd` is, since only init's children may set the clock; or
- a device of `/dev`, as **`device NAME PATH ARGS`**: the program at
  `PATH` is started as a program line is, holding at `DEV_FD` the grant
  for `NAME` that init asks the file server for (docs/filesystem.md,
  Devices). init takes the devices descriptor each time the file server
  registers and keeps it at `DEVICES_FD`, where no child inherits it, so
  only a program `/etc/init` names as a device's can register one;
  `init: /etc/init: device needs a name and a program's path` for a line
  without both. The repository's `sbin/nulld`, `sbin/zerod` and
  `sbin/randomd` serve `/dev/null`, `/dev/zero` and `/dev/random`, and
  `sbin/logd` serves `/dev/log`.

Init reads all of it, a piece at a time, and keeps the words of the
lines that say something, at most 729 characters of them (`MOST` in `tryst/init/table.tst`;
`init: /etc/init: too long, leaving out the rest from /bin/x` past
that), and at most 9 programs (`PROGRAMS`), and says on the
kernel's log a line it cannot follow (`init: /etc/init: no server named www`, `init: cannot
start /bin/nothing`). Without `/etc/init`, or without a file server to
read it, init starts every server and no program, so a disk with no
`/etc` starts the same servers as the `etc/init` that `make` puts on
`disk.img`, which also starts the devices, `sbin/ntpd` and `sbin/svcd`,
and has the line `login` commented out:

```text
# login
pipe
net
ip
device log /sbin/logd
device null /sbin/nulld
device zero /sbin/zerod
device random /sbin/randomd
/sbin/ntpd
/sbin/svcd
```

A line **`login`** has the console run `/bin/login` instead of the
shell (Users): it asks who you are, and runs their shell; when that
exits it asks again, and at the end of input (Ctrl-D at its prompt) it
exits, which powers the machine off as the shell's exit does.

**Single-user.** `boot -s` at detrytus' `boot> ` prompt (its
docs/platform.md, Booting from a disk) has init start the shell before
it reads `/etc/init`: root's, whatever `/etc/init` says of `login`, with
the console, disk, file and pipe servers up and nothing else (no
network, no `/dev/null`, no services). It is the way in when `/etc/init`
is what is broken. Init says `init: single-user: exit the shell to go on
with the boot`, and when the shell exits, it does: it reads `/etc/init`
as it then is and boots as usual. The pipe server stays up, named there
or not, and so does a job left running in the background. Leave with
`exit`: Ctrl-D closes detrytus' console for good, so the machine boots,
finds no more input and powers off. The boot ROM leaves 1 in `a2`, the firmware leaves that alone,
and the kernel gives it to init in `a0`; any other boot has 0 there.
Nobody is asked for a password, so whoever can type at the boot prompt is
root.

Then, once any single-user shell is done:

- When the shell exits, init exits with its code, and the machine
  powers off once only servers asleep in `receive` are left. A shell
  that faults or is killed is started again.
  Init ends the programs from `/etc/init` first, each with its process
  group (`killpg`), so that only servers are left: `svcd`'s services go
  with it. The last named goes first, so `logd` goes after what logs to
  it. Each is sent `SIGTERM`, and `SIGKILL` if any of its group is still
  there about 3 seconds later (`end_program`, `tryst/init/sys.tst`): time
  to save what it holds.
- When a server ends, init ends what needs it (the file server needs the
  disk server, and the programs and the shell need them all, since they
  hold their process numbers and handles), then starts them again, the
  server first: `init: disk ended, starting it again`.
- A program from `/etc/init` that exits is done, and is not started
  again: a one-off job. One that faults or is killed is, as a server
  is: `init: /sbin/svcd ended, starting it again`. Either way, what is
  left of its process group is ended first, while its zombie still
  holds the group's number: its children are orphans by then, so init
  sends with `KILL_ANY`. Without that a restarted `svcd` would start a
  second copy of every service beside the first.
- Each server, program and the shell is started again at most 3 times
  (`RETRIES`). Then init gives up on it (`init: disk ended too
  often, giving up on it`): a server stays down with what needs it, and
  the shell runs without them; giving up on the shell, init exits with
  code 1. Init exits with code 1 too when it cannot start the shell at
  all, with no file server or no `/bin/sh` (`init: cannot start
  /bin/sh`): without a filesystem there is nothing to run.

**When init dies**, by a fault or a panic (it says `init: panic`, then
faults with cause 5, a breakpoint), nobody starts it again, nor anything
else that ends, so the kernel stops the machine in order
(`tryst/kernel/down.tst`). It says `init has died, shutting
down`, refuses to start any program (`E_PERM`), and then:

1. sends `SIGTERM` to the programs that init did not start itself, such as
   the shell's jobs and the services of `svcd`;
2. once those have ended, sends it to every program: `svcd`, the shell,
   and `logd`, which so outlives most of what logs to it;
3. once those have ended too, waits until every server sleeps in
   `receive`, the file server having finished the last call it took, and
   powers off with code 97 (`HALT_INIT`). It does not wait for a server's
   alarm, so what a TCP peer has not acknowledged yet may be lost.

Each step takes 5 seconds at most (`DOWN_WAIT`): programs that are left
after the second are ended with `SIGKILL`, and a server still busy after
the third does not keep the machine on. A stopped program is set going, to
take its `SIGTERM`. A server is a process started from the kernel's image;
every other one runs a program file. When init exits, with the shell's code
or its own, none of this happens: it has ended the programs itself.

A server that cannot start, or registers another protocol version than
init expects, is said on the kernel's log (`init: no server named
disk`) and so is every server that needs it. As each server
registers, init says so with its process number (`init: started disk,
process 2`), and it says `init: starting sh` before each start of the
shell, which prints its prompt at once. Init waits for each name with
`LOOKUP_WHILE`, so a server that ends before it registers ends the
wait: it counts as a start, as if it had ended later, and init starts
it again until it gives up on it.

The shell is a Tryst program of `bin/` like most of the tools, over
trystd (`bin/sh/main.tst`, with its parts beside it in `bin/sh/`: the line
editor, the lexer, expansion, variables, running a line, the built-ins). Its words,
arguments and variables are on the heap. Started with no standard
input, as init starts it, it opens the console as descriptor 0 and
copies it to 1 and 2; started from another shell (`sh`), it keeps the
descriptors it was given. It finds the pipe and file servers by name,
does without the pipe server when it is missing, then reads a line at a
time.

**Line editing.** The shell echoes what is typed and edits the line
(up to 240 characters) as a Unix shell's line editor does, telling the
terminal with backspaces, which move left, and characters printed over
what is there, so any terminal follows:

| Key | Does |
|-----|------|
| left, right (Ctrl-B, Ctrl-F) | move the cursor; typing inserts at it |
| Home, End (Ctrl-A, Ctrl-E) | to the start or end of the line |
| Backspace; Delete | erase before the cursor; under it (Ctrl-D is not Delete: a live console's Ctrl-D ends its input) |
| Ctrl-U, Ctrl-K | erase to the start of the line; to its end |
| Ctrl-W | erase the word before the cursor |
| up, down (Ctrl-P, Ctrl-N) | the last 16 lines typed, a repeat kept once; down past the newest gives back the line being typed |
| Tab | complete the word before the cursor |
| Ctrl-L | clear the screen and print the line again |
| Ctrl-C | drop the line |

The keys arrive as ANSI sequences (`ESC [ A`, `ESC O H`, `ESC [ 3 ~`,
...); any other sequence, and other control characters, do nothing.
Tab completes the first word of a command (at the start of the line or
after `|`) from the built-ins, `pingpong` and the files of `$PATH`'s
directories (`/bin` and `/sbin`), and
any other word, or one holding a slash, as a path, from its
directory. One name is typed out, with a space after it, or a slash
after a directory. Several are typed as far as they agree; when that
adds nothing the shell rings the bell, and a second Tab lists them in
columns, then prints the line again. Names starting with a dot are
left out unless the word starts with one.

**Built-ins:** `exit [CODE]`, `ls [DIR]`, `cat [PATH]` (standard input
without one), `write PATH TEXT`, `rm PATH`, `mkdir PATH`, `rmdir PATH`,
`cd [DIR]` (`$HOME` without one), `pwd` and `umask [MODE]` (the mask as
four octal digits without one; `sh: umask: not a mode: X`, status 2, for
anything but octal 0 to 777); and for variables `export
[NAME[=VALUE]]...`, `unset NAME...`, `env` (the environment) and `set`
(every variable); and for scripts `true`, `false`, `:`, `test EXPR`
and `[ EXPR ]` (`-e -f -d -s FILE`, `-z -n S`, `S = T`, `S != T`, `N
-eq M` and `-ne -lt -le -gt -ge` on double words, `!`, `-a`, `-o`), `read [-r]
NAME...` (a line of standard input, split at blanks, read a character
at a time so the rest stays for the next reader), `shift [N]`, `break
[N]`, `continue [N]`, `return [N]`, `wait [%JOB|PID]...`, `jobs`, `fg
[%JOB]`, `bg [%JOB]...`, `kill [-SIG] %JOB|PID...`, `. FILE
[ARG...]` (and `source`) and `eval WORD...`. The system tools are
programs (System tools, above).

**Scripting.** The language is POSIX sh's, kept reasonable:

- Lists: `a; b` one after the other, `a && b` b if a succeeded, `a ||
  b` b if not, `! a` a's status negated, and `a &` a in the background
  (below). A newline ends a command as `;` does.
- `if LIST; then LIST; [elif LIST; then LIST;]... [else LIST;] fi`,
  `while LIST; do LIST; done`, `until LIST; do LIST; done`, `for NAME
  [in WORD...]; do LIST; done` (the positional parameters without
  `in`), `case WORD in PATTERN[|PATTERN]) LIST;; ... esac`, and groups
  `{ LIST; }` and `( LIST )`, which both run in the shell itself (with
  no fork there is no subshell). A compound command takes
  redirections after it: `while read l; do ...; done < file`, `for x in
  a b; do echo $x; done | wc`.
- Functions: `NAME() { LIST; }`. Its arguments are `$1`... while it
  runs, and `return [N]` ends it. Functions, like `.` and `$(...)`, nest
  at most 40 deep.
- More expansions: `$0`, `$1` to `$9` and `${10}` on, `$#`, `$@` (`"$@"`
  gives each parameter as one argument), `$*`, `$!` (the last
  background program), `${NAME:=WORD}` (and set it), `${NAME:+WORD}`;
  `$(LIST)`, what LIST prints less its last newlines (its output goes
  to a file the shell reads back, `/tmp/.shPID.N` or `/.shPID.N`, so
  any command works there, built-ins too); and `$((SUM))`, whole
  numbers of a double word with C's operators (no `?:`) and variables
  by name, its trit operators on trits (Arithmetic on trits, below).
- Patterns: a word holding an unquoted `*`, `?` or `[...]` (`[a-z]`,
  `[!x]`) is replaced by the paths it matches, in order, or kept as it
  is if none does; names starting with a dot only match a pattern
  starting with one. A `[` with no closing `]` is an ordinary character,
  so `[ -e f ]` and `a[b` are not patterns and read no directory.
  `case` matches its patterns the same way.
- Redirections take a descriptor, 0 to 2: `2> errors`, `2>> log`, and
  `>&2` or `2>&1` to copy one onto another.
- `#` starting a word starts a comment, to the line's end, and a `\`
  ending a line joins it to the next.
- A line typed that does not finish its command (an `if` without `fi`,
  a quote not closed, a `|` or `&&` at the end) goes on at a `> `
  prompt; at the end of the input the shell says `sh: the input ends
  inside a command`. A syntax error is said (`sh: unexpected fi`) and the line
  not run; its status is 2.

**Arithmetic on trits.** `$((SUM))` counts in balanced ternary, so its
trit operators work on trits where a binary shell's work on bits. A
number's trits are written high first, `+` `0` `-` for 1, 0 and −1: 7
is `+-+` (9 − 3 + 1), and 2 is `+-`, or `0+-` beside 7. `& | ^ ~` take
the trits a pair at a time as Kleene's three-valued logic does, `+`
true, `-` false and `0` unknown; `<< >>` move them.

| Operator | What it does | Example |
| --- | --- | --- |
| `a & b` | AND: the lesser trit of each pair | `7 & 2` is −4: `+-+` and `0+-` give `0--` |
| `a \| b` | OR: the greater trit of each pair | `7 \| 2` is 13: `+++` |
| `a ^ b` | exclusive or, `(a \| b) & ~(a & b)`: `+` where one trit is `+` and the other `-`, `-` where they are equal and not `0`, `0` where either is `0` | `7 ^ 2` is 4: `0++` |
| `~a` | NOT: each trit negated, which is `-a` | `~7` is −7: `-+-` |
| `a << n` | left by n trits: a × 3^n, wrapped | `7 << 2` is 63: `+-+00` |
| `a >> n` | right by n trits: the low n dropped, a ÷ 3^n to the nearest | `7 >> 1` is 2 (`+-`), `8 >> 1` is 3 |

From a binary shell: `7 << 2` is 63, not 28, and `7 & 2` is −4, not 2.
Unlike binary exclusive or, `^` applied twice does not undo itself:
`7 ^ 2 ^ 2` is −2, not 7. A negative count shifts the other way
(`7 << -1` is 2), and 54 or more leaves 0. Numbers run to
±(3^54 − 1)/2, about ±2.9 × 10^25, so every 64-bit number fits; past
that they wrap.

**Scripts.** `sh FILE [ARG...]` runs a file's commands, with `$0` the
file and the arguments as `$1`...; `sh -c COMMANDS [NAME [ARG...]]` a
string's. A program file that starts with `#!` (`#!/bin/sh`) runs the
program its first line names, with at most one argument from that line,
then the file's path and the command's arguments, as on Unix. A script
runs a command line at a time, so one with a syntax error runs up to
it: `sh: FILE: line 3: unexpected then`, status 2. In a script, and in
a status that is tested (an `if`'s or loop's condition, a side of `&&`
or `||`), the shell does not say how programs exited, only faults and
signals.

**Background jobs.** `a | b &` starts the pipeline's programs and goes
on without waiting; at the prompt the shell says `[1] PID` (the job's
number and its last program's), and before a later prompt `[1] done
a | b`, or `[1] exit N ...`, once each of its programs has ended (the
process table says so without waiting). `wait` waits for every job
that is running, or `wait %1` or `wait PID` for one: the
last one's status. Only programs run in the background; a built-in,
function or compound command in the line is refused.

**Job control.** At the prompt (not in a script) the shell leads a
process group, and each job gets one of its own (Job control, above),
so that Ctrl-C ends and **Ctrl-Z stops** the whole job; the shell says
`[1]+ stopped  a | b` and gives the prompt back, the status 128 and the
signal (148). A background job that reads the console is stopped too
(`SIGTTIN`), and the shell says so before the next prompt. `jobs`
lists the jobs, `[1]+ stopped  a | b` or `[2]- running  c`, `+`
marking the current job (the last to stop or start) and `-` the one
before; `fg` sets a job going in the foreground, giving it the console,
and waits for it; `bg` sets stopped jobs going in the background; and
`kill` signals a job's whole group, or a process (`kill %1`, `kill
-CONT %2`, `kill -9 23`, `kill -l`). A job is named `%N` (its number;
`fg` and `bg` take `N` too), `%%` or `%+` the current one, `%-` the
one before, or `%TEXT` the last whose command starts with TEXT; `fg`
and `bg` with none take the current one. `exit` with jobs stopped says
`sh: there are stopped jobs` the first time; exit again at once, and
the shell ends, its stopped jobs sent `SIGHUP` and `SIGCONT`.

A script nests deeper than the half page below a program's image
holds, and the kernel maps the stack's next pages as the shell reaches
them (`PCB_STACK`, above).

**Variables.** `NAME=VALUE` alone sets a shell variable; before a
command (`X=1 Y=2 prog`) it sets them in that command's environment
alone. `export` makes a variable part of the environment of every
program the shell starts from then on, and an exported variable's
every change goes there at once (`trystd::env::Environ`). The shell
starts with its own environment's variables, exported, and gives `PATH`
(`/bin:/sbin`) and `HOME` (`/`) those values if it came without them. In a
word, `$NAME` and `${NAME}` are a variable's value, nothing if it is not
set; `${NAME:-WORD}` is WORD when it is unset or empty, `${NAME-WORD}`
when it is unset, `${#NAME}` its length; `$?` is the last command's
status and `$$` the shell's process number; and a `~` starting a word,
alone or before a `/`, is `$HOME`. Outside double quotes a value is
split at blanks into several arguments, and an empty one gives none.

**Status.** Every command leaves a status in `$?`: a program's exit
code, 128 and the signal for one a signal ended, 255 for a fault, 127
for a program not found and 126 for a file that is not a program or
may not be run, a
built-in's own (0 done, 1 not, having said why), and 1 for a line the
shell could not run (a file it could not open to redirect). A
pipeline's status is its last command's. `exit` with no
code exits with `$?`.

**Programs.** `pingpong` is in the kernel image. Any other word names a
program file: a path if it holds a slash, else the first file of that
name in the directories `$PATH` lists, separated by `:` (`/bin:/sbin`
when `PATH` is not set), which the file server starts as the shell's child,
with the line's words as its arguments, the command first (`wc notes
more`, `echo hi`), and the shell's environment. A program
finds them as `argc` and `argv` in `a0` and `a1` (docs/filesystem.md,
Program arguments). Those in `bin/` behave as their Unix namesakes, in
a small way, and say what fails on standard error as `NAME: why`:

- `echo [WORD]...` says its arguments; `upper` copies standard input
  with a to z made capitals; `printenv [NAME]...` says the environment
  it was started with, or the values of the names given.
- `wc [FILE]...` counts lines, words and code points; `head [-n N]
  [FILE]...` says the first N lines (10); `grep [-v] TEXT [FILE]...`
  says the lines holding TEXT, or with `-v` those that do not, as a
  fixed string (Unix's `grep -F`), and exits with 1 when none did. Each
  reads standard input when no file is named, so it works in a pipe:
  `ls bin | grep e | head -n 2`.
- `sort [-bfnru] [-t C] [-k N[,M]] [-o FILE] [FILE]...` sorts lines,
  stably, by code point, number (`-n`) or either case (`-f`), by a key
  of fields (`-t : -k 2,2n`); `-o` writes once every input is read, so
  `sort -o f f` is safe. `diff [-u] FILE1 FILE2` says the changes from
  one file to the other, as diff's own lines (`2c2`, `< `, `---`, `> `)
  or as a unified diff, a shortest edit script (Myers), exiting with 1
  when they differ; `-` for either is standard input.
- `less [FILE]` pages through a file, or standard input, on the
  console: Space and `b` a screen, `j` and `k` a row, `g` and `G` the
  ends, `/TEXT` and `?TEXT` search, `q` quits. Long lines wrap at the
  console's width. Its keys come from the console even when standard
  input is a pipe (`ps | less`), through a descriptor of its own
  (`CN_OPEN`); with standard output not the console it just copies.
- `find [PATH]... [-name PATTERN] [-type f|d] [-maxdepth N]` says the
  paths under each PATH that pass the tests, PATTERN in the shell's
  `*`, `?` and `[...]`. `tar -c|-t|-x [-v] [-f ARCHIVE] [PATH]...`
  makes, lists or takes apart an archive in POSIX ustar format, a
  tryte for each byte, so an archive of text files is a tar file any
  tar reads once its trytes are written out as bytes; each member
  keeps its mode, owner, group and modification time, and `-x` restores
  the mode and the time. A uid, gid, size or time too big for its octal
  field is written in base 256, as GNU tar's own format does, and read
  back. Both walk a tree with the paths still to visit on the heap, so
  a deep tree takes neither an open directory nor a stack frame per
  level.
- `cp FROM TO` copies a file, and `mv FROM TO` renames one, or a
  directory (`FS_RENAME`), replacing a file of that name; both take
  several names and a directory last (`cp a b dir`) to copy or move
  them into it. `touch FILE...` makes the files that are not there,
  empty.
- `asm FILE -o OUT` assembles FILE, in detrytus' assembly (its
  docs/assembler.md), into OUT, a program to run, made whole or not at
  all. It is detrytus' own assembler, its errors the ones `detrytus asm`
  gives
  ([bin/asm](decisions/2027-01-01-bin-asm.md)).
- The system tools, `ps`, `top`, `kill` and the rest (System tools,
  above).
- `hello`, `fail` (exits with 3) and `spin` (never ends) are for
  tests.

**Redirection.** Among a command's words, `> PATH` sends standard
output to a file, made empty or new, `>> PATH` to its end, and `< PATH`
takes standard input from one, for that command alone, built-in or
program: `hello > out`, `ls >>list`, `cat < notes`. `|`, `<` and `>`
end a word wherever they stand unquoted, so `hello>out` redirects too.
A command of redirections alone (`> empty`) makes its files. The
shell's own complaints go to standard error, the console, whatever is
redirected.

**Quoting** works as in a Unix shell: `echo "hello   world"` and
`echo 'a | b'` give one argument each, keeping the spaces and the `|`,
`\` makes the next character itself, and `""` is an empty argument.
Inside `'...'` a `$` is itself; inside `"..."` it expands, and `\`
makes a `$`, `"` or `\` after it itself.

**Pipelines.** A `|` between commands makes one: `hello | upper | wc`.
The shell starts every program of the line, each
with its pipe ends as standard input and output, before it waits for
any, and marks its own ends `FD_NOINHERIT` so that a reader sees the end
when its writer goes. A built-in takes one place in a pipeline
(`ls | wc`, `hello | cat`) and runs in the shell once the programs have
started; two would wait for each other. The same goes for a function
or compound command. A process has `NDESC` (81) descriptors, so a pipeline
with a command that runs in the shell, inside redirections, can run
out: `sh: no descriptor left to redirect with`.

**Ctrl-C** sends `SIGINT` to the job the shell is waiting for, every
program of it, which ends each unless it catches the signal, and at
the prompt drops the line typed so far. **Ctrl-Z** stops the job (Job
control, above).

```bash
tools/fs.py new disk.img 243 notes.txt $(tools/fs.py programs bin)
tools/fs.py mkdir disk.img docs
tools/fs.py put disk.img README.md docs
printf 'ls\nls bin\ncat docs/README.md\nwrite docs/motd hello\nhello > docs/hi\n' > session.txt
detrytus run shell.s --input session.txt --disk disk.img
```

## Services

**`sbin/svcd`** starts the daemons that need no right of root's, each as
a user of its own, so that a fault in one cannot touch another's files
or processes, and keeps them running. `/etc/init` starts it, as root;
it never exits on its own, and init starts it again if it faults.

Each file of **`/etc/svc.d`** is a service of that name (the ones that ship
are in `/usr/share/svc`, off, below), `key=value` a
line at a time, empty lines and lines starting with `#` saying nothing.
The `svc.` and `log.` keys are svcd's:

| Key | Says | If not given |
|-----|------|--------------|
| `svc.cmd` | the program and its words, split at spaces, no shell; a bare name is looked for in `/sbin`, then `/bin` (not the service's `PATH`); one with no words, on any line, makes the file bad | the file's name |
| `svc.user` | the user it runs as, from `/etc/passwd`; its group from there, its supplementary groups from `/etc/group`. `root` for a daemon that becomes the user who signs in (`sshd`) | `_NAME` |
| `svc.after` | services to start first, names split at spaces; a cycle is said, and its services not started | name order |
| `svc.disabled` | `1`: keep the entry, start nothing; `0`: start it. Any other value makes the entry bad | started |
| `log.size`, `log.keep`, `log.age` | the rules of its log: the KiB a file may take, the full files kept, the days they are (Logs, with the ranges). One that is no number, or out of range, is said and is the default | logd's defaults |
| `log.console` | `1`: its lines go to the console too, as it wrote them; `0`: they do not. Any other value makes the entry bad | `0` |
| `log.disabled` | `1`: no log, the console alone; `0`: a log. Any other value makes the entry bad | a log |

Another `svc.` or `log.` key is said and left out, so a newer key breaks no file.
Every other key is the service's own, and goes in its environment as
written, with `PATH` (`/bin:/sbin`, unless the file gives one) and `HOME`
(the user's): nothing of svcd's own environment, another service's, or
an `svc.` or `log.` key reaches it. A file must be root's, in the service user's
group, and neither writable by that group nor open to others (mode 640
or less), since it says what root starts: its owner and mode are
checked before it is read, its group once its user is known, and
nothing it says is repeated on the console (an unknown `svc.` or `log.` key, say)
before both have passed. One that is not so, that names no user there
is, has a line with no `=` or an empty `svc.cmd`, is said
(`svcd: /etc/svc.d/web: no such user`) and left out, and the others
start all the same.

To start a service, svcd sets its own environment and supplementary
groups to the service's, has the file server start the program with the
service's user and group ids, effective, saved and real (`FS_SPAWNAS`,
docs/filesystem.md), then puts its own back, which it may, since it
stays root throughout. Its own user and group ids never change, so there
is no moment in which the service's user may signal it (Users); the
groups it lends open none, since the signal rule looks at user ids
alone. The service so has all its ids its user's, and cannot become
root again. It stays in the foreground, and what it writes to standard output
and error goes to its log, `/var/log/<service>/current` (Logs), with
nothing in its file asking for it. svcd opens the log at each start,
sends its rules, and holds none of it once the service runs. If it
cannot, it says so (`svcd: web: no log, its output is on the console:
no such file or directory`) and the service writes to the console, as
one does whose name no log can have (`Web.2`, say) or that is called
`logd`, whose log is logd's own. Before the first
start svcd waits for `/dev/log` to be there, 2 seconds at most and never
again: init starts logd first, but does not wait for it. svcd's own
lines go to the console. It says each start
(`svcd: started dhcp, process 10`). A service that exits is done; one
that faults or is killed starts again, at most 3 times
(`svcd: dhcp ended, starting it again`), then svcd gives up on it
(`svcd: dhcp ended too often, giving up on it`). It keeps each service's
process, state, starts again done and last exit, for `svctl`.

Once the first services are started, svcd registers the name `svc`
(`SVC_PROTOCOL`, 1), which `sbin/svctl` asks. `SVC_STATUS(buffer, size)`,
which anyone may call, copies a line per service as text, as `NTP_STATUS`
does, and replies the whole text's length, so a reply above `size` means
the copy was cut and the caller asks again with a bigger buffer:

```text
dhcp running on 10 0 -
sshd failed on - 3 signal=9
```

`NAME STATE LISTED PID RESTARTS LAST`: the state is how its process is,
`waiting`, `running`, `stopping`, `stopped`, `done` or `failed`, or
`disabled` for a service whose file says `svc.disabled=1` that has not
been started since the files were read; LISTED is what `/etc/svc.d` says
of it, `on`, `off` (disabled) or `gone` (no file names it, but its
process is still there), and the two are kept apart so that neither
hides the other: `svctl` calls a service **rogue** when its process is
running or stopping and LISTED is not `on`. PID is `-` when
there is no process, RESTARTS the starts again done (3 at most, the
last of them the one before svcd gave up), and LAST is `-` or how the
process last ended, `exit=N`, `signal=N` or `fault=N`.
Every other
operation (`SVC_START` to `SVC_REREAD`) is for a caller whose effective
user is root, asked of the kernel at each call, and is `E_PERM` for the
rest.

`SVC_START`, `SVC_STOP`, `SVC_RESTART` and `SVC_RELOAD` take `(name,
length)`, the name in the caller's memory, which svcd reads with
`copyin` (at most 60 trytes, `NAME_MAX`) and checks as it
checks a file's name (`E_INVAL` if it is none, `E_FAULT` if it is not
in the caller's memory), then looks up among its services (`E_NOENT`).
svcd answers at once, 0, once the signal is sent or the start done: it
holds no call open. A start (`SVC_START`, or `SVC_RESTART` of one not
running) that leaves the service `failed` answers `SVC_NOSTART` plus
the error that stopped it (`E_NOENT` for a program it cannot find,
`E_2BIG` for an environment too big for `ENV_MAX`), a number below
every `E_`, since the bare error would read as one of svcd's own
refusals (`E_NOENT` is also "no such service"). `SVC_START` of a service
that is stopping answers `E_BUSY`: the stop will end it, so 0 would say
it is running or about to be. A service starting again after a stop or a
fault has no caller to tell, and is said on the console alone. `SVC_STOP` sends SIGTERM and the state is
`stopping`; svcd sends SIGKILL if the process is still there `GRACE`
ticks later (3,000,000, about 3 seconds), from its one alarm, which is
always at the earliest such deadline (`NOTE_ALARM`), and when it ends,
however it did, the state is `stopped` and it is not started again,
until the next boot or `SVC_START`. A stop of one already stopping
changes nothing about that stop, and a stop of one that is not running
nothing. `SVC_START` starts a service that is
not running, `disabled` or `failed` ones too, with its starts again at
none; a running or stopping one is left alone. `SVC_RESTART` is a stop
that starts it again once it has ended (a start, if it is not running),
and always does: a **rogue** (running with its file off or gone) too,
with the settings of the last reread. `SVC_RELOAD` sends
SIGHUP to a running service and is `E_INVAL` for any other. A service
started by hand that its file says is off is run like any other: it
starts again if it faults, at most 3 times, and is failed after that,
`off` all the while, since what its file says and how its process fares
are two words of its status. One whose file is gone is dropped when its
process ends without being asked to, as svcd has no file to say it exists,
and is not started again.

`SVC_REREAD` (no arguments) has svcd read `/etc/svc.d` again, and starts
and stops nothing. A service new in the files is added, not started (it
starts at the next boot or by `SVC_START`); one already there takes its
file's new settings for its next start and its new `LISTED` at once, and
keeps its process, state and starts again done, so that a stop in
progress is not changed by it; one whose file is gone or now says off and that is
running stays running as a rogue until it ends or is stopped, and a
service with no file that is not running is dropped. `svctl disable`
leaves a running service running, as rcctl's does, and `svctl enable`
does not start one.

**`svctl`** (`sbin/svctl`, root's for everything but the reading verbs)
lists and changes the services:

- `svctl ls all|on|off|started|stopped|failed|rogue` lists the services,
  one to a line, in name order, from the files and svcd's status: `all`
  those of `/etc/svc.d` and `/usr/share/svc`, those svcd knows, and the
  programs of `/etc/init` (marked `(init)`); `on` and `off` by what
  svcd says its file said when it read it (LISTED; a name svcd answered
  without, a file it left out as unusable, is off), else, with no svcd,
  by the file (a file svctl cannot read is unknown, said with exit 1,
  never taken for off); `started` the running, `stopped` the stopped
  and done, `failed` as svcd says, and `rogue` the running or stopping
  that LISTED does not call `on`. `all`, `on` and `off` need no svcd; the
  rest exit 1 without it.
- `svctl check NAME` exits 0 for a running service, else 1, saying
  `NAME(ok)` or `NAME(failed)`.
- `svctl start|stop|restart|reload NAME` make those calls (root only,
  `svctl: not allowed` for anyone else, as svcd says `E_PERM`); a start
  that fails is `svctl: NAME did not start: WHY` and a start of a stopping
  service `svctl: NAME is stopping`, each exit 1 (svcd's answers above);
  `stop` and `restart` ask the status every 500,000 ticks until the
  service is no longer `stopping`, `svctl: NAME did not stop` and exit 1
  if it still is after `GRACE` and 2,000,000 ticks more. A name that
  cannot be a service's (`svctl: bad service name`) or is a program of
  `/etc/init` (`svctl: NAME is init's`) is refused before svcd is asked.
- `svctl enable NAME` puts the service's file in `/etc/svc.d`, taken from
  there if it is there, else from its shipped copy in `/usr/share/svc`,
  without its `svc.disabled` lines (byte for byte what the build's
  `enable_text` makes), and `svctl disable NAME` sets `svc.disabled=1`
  (a service that has only its shipped copy is off already: `NAME is
  already off`, exit 0, and nothing is written).
  `svctl set NAME KEY VALUE` puts `KEY=VALUE` in the first line of that
  key, or at the end, and drops later lines of it; `svctl get NAME [KEY]`
  prints the file, or a value. Each of the three that write then asks
  svcd to read the files again. **The files are root's to edit**, and
  svcd never writes one: a service file is mode 640 and may hold a secret,
  so `get` is root's too, by the file's mode and nothing svctl adds. A file
  is written as svcd takes one (root's, in the group of the user it
  names, mode 640) to a temporary name of the run's own, `.svctl.` and
  its process number, made new and mode 600, and renamed over, so svcd
  never reads half a file and two edits at once never share a name. A
  run killed halfway leaves its file, which svcd leaves out as it does any
  name with a leading dot; running svctl again gets another number
  (process numbers are handed out round robin, `free_slot` in
  `tryst/kernel/spawn.tst`), so it blocks nothing until the table
  has wrapped round to that one, and the admin removes it. A
  file svcd would leave out is not written: one whose `svc.user` names
  no user, a line with no `=`, or an `svc.cmd` of no words **on any line**
  (`svctl set a svc.cmd ''` is refused). One reader decides what a file
  says, `tryst/trystd/service.tst`, which svcd and svctl share; the disk tool's
  (`tools/fs.py`) is Python, and a test pins it to agree. If svcd is not
  running the files change all the same, and svctl says the reread was
  skipped.

The repository's `usr/share/svc` holds the services that ship: `dhcp`
(`dhcp -d` as `_dhcp`), `sshd` (the secure shell, as root) and `httpd` (`_httpd`), each with `svc.disabled=1`. `make` puts
them on `disk.img` in `/usr/share/svc` (root's, mode 644,
`tools/fs.py services`) and enables the Makefile's `ENABLED`, `dhcp` and
`sshd`, by putting each in `/etc/svc.d` without its `svc.disabled` line,
root's, in its user's group, mode 640, which is what svcd takes; so the
disk starts `dhcp -d` and `sshd`, and `httpd` waits off
(`svctl enable` does the same on a running machine, from the shipped
copy). `_dhcp` and `_httpd` have their own groups, a locked password and
`/sbin/nologin` as their shell, and a home, `/var/empty`, that is not
there: a home of `/` would be root's, whose `/.ssh/authorized_keys` would
then sign in as them.

**`httpd`** (`sbin/httpd/main.tst`) is a static web
server. Its shipped file is `svc.cmd=httpd`, so port 80 (`_httpd` may
bind it), off like the others. It reads its sites from the service's
environment, which is the file's keys:

```
# usr/share/svc/httpd
# A web server on port 80 (sbin/httpd), as user _httpd. Off until wanted.
# wwwroot is the default site's root, /var/www if not given. A vhost
# serves its names (split at spaces) from its own root:
#   wwwroot=/var/www
#   vhost.site1.name=www.example.nl example.nl
#   vhost.site1.wwwroot=/srv/example
# workers is how many connections are served at once (1 to 24), and sets
# how many the port may hold, 2 * workers + 1 but at most 20 (ipd keeps
# that many entries for it; if it has no room, httpd does not start);
# timeout the seconds a request head may take, and a write may wait (1 to 600);
# keepalive the seconds an idle connection is kept for another request
# (0 to 600, 0 closes after every reply); it gives way within a second
# to a client that waits, or when the port holds all it may. cache is
# the KiB of files httpd keeps in memory between requests (0 to 65536,
# 0 keeps none), cache_file the KiB of the largest file it keeps (0 to
# 65536); a larger file is read from the disk each time. recheck is the
# seconds a kept file is sent without looking it up to see that it has
# not changed (0 to 86400, 0 looks every time): for a site that changes
# only when it is rebuilt, as an edit or chmod waits that long to show.
# Their defaults:
#   workers=8
#   timeout=10
#   keepalive=5
#   cache=2048
#   cache_file=256
#   recheck=0
svc.cmd=httpd
svc.disabled=1
```

A request's `Host` (case folded, a trailing dot and a port dropped, or
the host of an absolute-form target, which wins) picks the vhost with
that name, else the default root; with no `Host`, the default. `make`
puts `var/www` on the disk with `tools/fs.py www IMAGE DIR`, the whole
tree: `/var/www` and its directories root's, mode 755, its files root's,
mode 644, each file as its bytes (a tryte a byte, as httpd sends them)
and each name as its UTF-8 (a placeholder `index.html` ships).
Changing the keys takes `svctl restart httpd`.

**The file cache** (#293). httpd keeps the bodies of the files it
serves, at most `cache` KiB in all and none over `cache_file`, and
drops those used least recently to make room. Every request still
looks the file up, and a kept body goes out only if the file's inode,
length, mtime and ctime are what they were when it was read: any write,
chmod or chown moves the ctime, and the times are to the nanosecond, so
a changed file is read again on the next request. A file is kept only
when a second look-up after reading it finds it unchanged, and only
when the heap has room for it whole (`try_reserve`); otherwise it
streams as below. A kept body is shared by the workers sending it, so
one the cache drops lives until the last of them is done. The heap
never shrinks, so a full cache holds its pages for good. What it saves
is fsd's open and reads, not its look-up: fsd's time per repeated
request of a 56 KB page fell from 33,364 to 12,345, the look-up
(tests/test_httpd.py, httpd's log on a pipe, measured 2026-12-14).
With `recheck` set, a kept file looked up less than that many seconds
ago goes out with no look-up either, and fsd's time per repeat falls to
22; a path ending in `/` finds its directory's kept `index.html`. An
edit, a chmod or the file's removal is then seen only once its time is
up, so it is for a site that changes when it is rebuilt.

What it serves: GET and HEAD (others `405` with `Allow`); a file with a
`Content-Type` by its extension, `Content-Length` and `Last-Modified`
(and `Date` once the clock is set), and `304` for a current
`If-Modified-Since`; a directory without a trailing `/` is a `301`, with
one it is `index.html`, and a directory without that is `403`, never a
listing. A path that goes through a file (`NotADirectory`) is `404`, as
is one with a name past `NAME_MAX` or longer than `PATH_MAX`, which no
file can have; an unreadable file `403`, a path that climbs out of its
root (`..`, `%2e%2e`, `%2f`) `400`, as is a request line that is not
`METHOD TARGET HTTP/x.y` (or a target of neither origin nor absolute
form), and a head not ended within 4,096 bytes `431`. A file streams in
a 19,629-byte buffer (`PIECE`), so its size is not bounded by the heap: a
408,000-byte file was served byte-identical on the test's smallest machine
(154 RAM pages past `P_PROG0`) with `workers=1`, where the earlier httpd, which read it whole, exited 101
(tests/test_httpd.py, first measured 2026-12-03 at d2acd8f). The buffer is
filled before each send: a read of fsd's stops at the end of a block, and
the 54 bytes left of each would go out in a frame of their own. The floors
move with the worker pool: 155 pages for `workers=1`, 166 for the default 8
and 191 for 24, all past `P_PROG0` (measured 2026-12-31, with `nc` and `wc` taking the
reply on the same machine).
The file's first
piece is read before the head is sent, so a read that fails there is
the status: `503 Service Unavailable` when the machine is out of memory
(fsd with no page for a window, 158 pages past `P_PROG0` with
`workers=1`, measured 2026-12-14 on the Rust httpd), `500` for anything else, each logged
with the path; a lookup or open out of memory is a `503` too. A read that fails later can no longer change the status:
the connection ends short of `Content-Length`, which tells the client,
and the error is logged. Every
reply's status line says `HTTP/1.1`, and the connection stays open for
the next request unless the reply says `Connection: close` (below), as
it does to an `HTTP/1.0` request. Each request is logged on standard error in the Combined Log
Format, `httpd: FROM - - [TIME] "REQUEST LINE" STATUS BYTES "REFERER"
"USER-AGENT" host=HOST fwd=FWD`. FROM is the address and port of the
connection, which behind a reverse proxy or the emulator's NAT is
always the proxy's or the gateway's; FWD is the request's
`X-Forwarded-For` as sent, several such lines joined with `, `, which
the proxy usually adds and which tells visitors apart. It is recorded,
not trusted: any client can send one, so FROM stays the connection's and
the reader judges which hops to believe. TIME is UTC, as `15/Jan/2027:08:00:00 +0000`,
taken when the request's head has arrived, so a keep-alive connection's
later requests each carry their own (a bare `-` for a clock that is
unset). BYTES is `-` when none were sent. Each
of REQUEST LINE, REFERER, USER-AGENT, HOST and FWD is `-` when the request
lacks it or it is empty, and every byte outside printable ASCII, and `"`
and `\`, is `\xHH`, so a client cannot forge a line; HOST and FWD, the
fields outside quotes, have their spaces escaped as `\x20` too, so that
`host=(\S+)` and `fwd=(\S+)` read them whole. A request that did not
parse (a `400` for its request line, a `431`) has `-` for its referer,
user agent, host and forwarded-for;
a `400` for a path that climbs out of the root parsed, and logs its own.

**A refused config.** httpd says why on standard error and exits 1,
before it listens, when a vhost has a name and no wwwroot or the other
way round, a name is given by two vhosts, a root is not an absolute
path, does not exist or is not a directory, or a `vhost.` key is neither
`name` nor `wwwroot`. svcd counts any exit as done (`failed` is for faults, above),
so the service shows in `svctl ls stopped`, not `svctl ls failed`, and
`svctl check httpd` says `httpd(failed)` and exits 1. The reason is in
its log, `/var/log/httpd/current` (on the console if it has none): svctl
does not show the last exit.

**Several clients at once.** `main` accepts and queues each connection
for a pool of `workers` threads (1 to 24, 8 if not given); one logger
thread writes the log lines, so that no worker waits on standard error.
A worker serves a connection's requests one after another, pipelined or
not, until the client closes it or a reply says `Connection: close`: an
`HTTP/1.0` request, one that asks for it, a refusal (a `400` or `501`), a
`408` or a `431`, a body longer than 65,536 bytes (a shorter one is read and
passed over), httpd ending, or a connection waiting for a
worker. A request with `Transfer-Encoding` is answered `501` (no chunked
bodies) and closed; a bad or doubled `Content-Length`, `Content-Length`
with `Transfer-Encoding`, a doubled `Host`, a missing `Host` on
`HTTP/1.1`, or whitespace before a header's colon is `400`; any refusal
closes the connection. `timeout` (seconds, 1 to 600, 10 if not given) is the time a
write may go without any of it going in, and the time a request head has
in all (from its first byte, on a connection kept open): a head part-sent
when it runs out is logged as a `408` and closed unanswered, silence
closes unlogged. `keepalive` (seconds, 0 to 600, 5 if not given) is how
long a connection may idle after a reply, 0 closing at once. A worker
waits on an idle connection in slices of one second, each a read with a
one-second limit (`IO_TIMEOUT`, above), and looks for a connection
waiting between them, which it gives way to by closing the idle one. It
also gives way after a slice when httpd holds as many connections as its
listen limit (below), accepted and not yet closed: served, queued and
the one `main` holds. ipd drops a SYN past the limit, so then nobody can
wait in the queue to be seen, and from 20 workers on, where the limit is
no more than the workers, a new client would otherwise wait out a whole
keepalive. A slice that times out is "look again", never a failure. Ticks are machine
steps, so on a busy machine a one-second slice may be short. A line for
the log that finds its queue (256 lines) full is dropped, not waited for,
and counted: the logger says `httpd: N log lines dropped` on standard
error before the next lines it writes. With `-n COUNT`, the worker that
answers the COUNTth request closes the queue, the last worker to end closes
the log, and the logger ends the process once every line is written.
Each thread's stack is a 6,561-tryte block of the heap and each worker
holds a 19,629-byte buffer and a 4,096-byte head buffer: a worker is
about 30,300 trytes, so the default 8 take about 13 pages
and 24 about 37; a machine of RAM too small for them cannot start httpd
(`workers=1` is the key for a small one).

**The listen limit.** httpd's port may hold `min(2 * workers + 1, 20)`
connections at once (Listener limits, above): the ones served, the
ones queued, and the one `main` holds. ipd keeps that many entries for
it, 17 at the default 8 workers and 20 from 10 on, and drops a SYN past
them, so a burst of clients cannot fill ipd and lock `sshd` out.
20, the 4 of `sshd` (it binds with the default, `LISTEN_DEFAULT`) and 4
left spare make the 28 ipd will reserve; from 10
workers on, the queue holds fewer connections than the workers would
like and a client waits in its own retries. With `sshd` and
httpd running, 24 entries are reserved and the spare 4 are another
listener's, such as one `nc -l` (the default 4); a listen past them is
refused with `E_NOSPC`, "no space left", until a listener stops. A listen ipd cannot fit makes httpd say `httpd: no space left`
and exit 1, so it shows in `svctl ls stopped`, as a refused config does.

httpd's program is 43,800 trytes (3 image pages), down from 61,605 (4) in
Rust ([Programs in Tryst: `httpd`](decisions/2026-12-31-programs-in-tryst-httpd.md),
measured 2026-12-31). Its earlier figures and what they cost are in
[httpd serves static sites](decisions/2026-12-03-httpd-serves-static-sites.md)
(the demo) and
[httpd, second batch: workers, timeouts, HTTP/1.1, sizes](decisions/2026-12-05-httpd-second-batch-workers-timeouts-http-1-1-sizes.md).

**A process that leaves the group.** svcd's services are in svcd's
process group (init's `killpg` ends them with it), and so are their
children, unless one makes a group of its own, as an interactive shell
does for job control: a shell under `sshd`. Such a process
is not ended with svcd, at its restart or when the console's shell
exits: it runs on as an orphan. A session's shell whose connection
process (`sshd -i`) went with svcd reads the end of its input and
exits, as on Unix; one still waiting for anything else when init exits
keeps the machine on, or has the kernel power it off reporting a
deadlock, rather than cleanly. (Reasoned from the code, not tested
here.) Ending a session's group belongs with the remote logins, not
with init.

## Logs

**`sbin/logd`** keeps the logs, in `/var/log`, and is the only program
that writes there (#333). `/etc/init` starts it as root, for `/dev/log`
(`device log /sbin/logd`). A program that wants a log opens `/dev/log`,
which only root may (its mode is 0600), and names the log; each open is
a handle of its own, and several may name the same log.

| Call | Does |
|------|------|
| `iocall(fd, IO_LOGNAME, name, n)` | names the handle's log, in `n` characters of `a` to `z`, `0` to `9`, `_` and `-`, at most `LOG_NAME_MAX` (32): 0; `E_INVAL` for another name, or a second one; `E_NOMEM`; `E_FAULT` |
| `iocall(fd, IO_LOGSET, rules, 0)` | sets the log's rules, `LOG_RULES` trytes of words at `rules`, below: 0; `E_INVAL` before the name, or a second time; `E_FAULT` |
| `write(fd, buffer, n)` | logs `n` trytes of text: `n`, whether or not they can be kept, or less if the buffer runs out of the caller's memory; `E_INVAL` before the name; `E_FAULT` |

In Tryst, `trystd::log` makes these calls: `log::open("ntpd")` gives a
`File` to write to, and `log::set` its rules. `ntpd` keeps its log so,
opening it for each of the few lines it has, and svcd opens the services'
with them; a service itself needs none of it, as its standard output and
error are its log.

A read is `E_BADF`. The rules are the log's, not the handle's, and the
last `IO_LOGSET` holds. A handle sets them once: svcd does, and then gives
it to a service, which so cannot lift its own limits (one that runs as
root can still open `/dev/log` itself). `LOG_DEFAULT` (−1) in any word is its default;
a value out of range is said on the console, and is the default too:

| Word | Is | Range | Default |
|------|----|-------|---------|
| `LR_SIZE` | the KiB a file may take | 1 to 65,536 | 64 |
| `LR_KEEP` | how many full files are kept | 1 to 243 | 4 |
| `LR_AGE` | the days a full file is kept, 0 for no limit | 0 to 3,650 | 0 |
| `LR_CONSOLE` | 1 to copy the lines to the console too, as written | 0 or 1 | 0 |

`/etc/logd`, which need not be there, changes the first three defaults,
in lines `size=`, `keep=` and `age=`; `#` starts a comment. logd reads
it once, as it starts.

**The files.** The log `httpd` is the directory `/var/log/httpd` (mode
0755), with files of mode 0640: `current`, which is written, and the full
ones, `1` the newest. A line is the time logd took it (UTC), the process that
wrote it, and the text:

```text
2026-12-18T10:15:42.123Z 412 the text as written
```

A `\r` before the newline is dropped. A line over 4,096 characters is cut
there, and the rest is a line of its own with a `+` after the process
(`412+`). What a handle leaves unfinished is a line once its last
descriptor is closed.

A line that would take `current` past its size has it rotated first: the
full files are renamed one number up, `current` becomes `1`, and those
past `keep` or `age` are deleted. One that somebody reads cannot be
deleted (`E_BUSY`), and goes at the next rotation. Age is checked each
hour too, for the logs that have been opened since logd started: the rules
of any other are not known. A program sets its rules before it writes, for
the same reason: until then the defaults hold, and may delete more. With nothing set a log takes at most 320 KiB, or a line more.
Size is what bounds a log; age is off unless asked for, and never
applies to `current`, so a log too quiet to fill it keeps its old lines.

**A writer never waits for the disk.** logd's first thread answers each
call at once and only queues the lines, up to 8 KiB for each log; a
second thread writes them. Lines that find the queue full are dropped,
and `logd: 12 lines dropped` stands in the log where they would have
been. So does it after the disk was full, or would not be written for
another reason, which logd says once on the console when it begins. What
logd itself has to say goes to the console and to its own log, `logd`.

At `SIGTERM`, which init sends it when the shell exits, logd refuses more
writes, writes every line it holds, unfinished ones too, and only then
ends, by that signal, so that init starts it again if it was sent by hand.
When the shell exits it has init's 3 seconds for that: enough for full
queues of six logs, but not of twelve, and of fewer when logs are rotated
meanwhile (2026-12-26). Lines still queued then, or when the machine's power
is cut or logd faults, are lost. If logd ends init starts it again, but descriptors opened before that name the
old one, and writes to them fail: a service is then not logged until it
is started again (`svctl restart`).

What decides all this without I/O, the lines, the stamp, the rules and
the rotation, is in modules of its own in `sbin/logd`, whose tests
`make tryst-test` runs.

## Tryst in the kernel

The kernel is written in Tryst, detrytus' own language, but for the machine's
edge, which is assembly (entry, the trap entry and exit, `schedule` and `idle`,
the lock, the console, page tables and data), and the entropy pool, which is
Rust (below). It was assembly first, then Rust, and was ported from that a module
at a time
([The scheduler in Tryst](decisions/2026-12-24-the-scheduler-in-tryst.md),
[Harts, info, boot and devices](decisions/2026-12-25-harts-info-boot-and-devices-in-tryst.md),
[Names, process info, jobs and wait](decisions/2026-12-25-names-procinfo-jobs-and-wait-in-tryst.md),
[Messages and descriptors](decisions/2026-12-25-messages-and-descriptors-in-tryst.md),
[Signals and threads](decisions/2026-12-25-signals-and-threads-in-tryst.md),
[Memory, spawning and users](decisions/2026-12-25-memory-spawning-and-users-in-tryst.md),
[The dispatch and the shutdown](decisions/2026-12-25-the-dispatch-and-the-shutdown-in-tryst.md)).
Its modules are in [`tryst/kernel`](../tryst/kernel): `syscall` (which routine
each system call goes to, and the small calls `putc`, `getpid`, `hart`, `yield`,
`exit`, `random` and the clocks'), `sched` (which process
runs next, the sleepers and alarms the clock wakes, the load averages, and
what to do when nobody is ready), `harts` (starting harts, hot-plug, waking an
idle one), `devices` (`drive`, `arm` and device interrupts), `info` (the
`log`, `info` and `hartinfo` calls), `boot` (the boot report), `down` (the
shutdown once init has died), `names`
(`register` and `lookup`), `procinfo` (`proc`, `name`, `sleep`, `alarm`),
`wait` (`wait`, `waitpid`, `kill`, and releasing and burying a process) and `jobs` (process
groups: `setpgrp`, `getpgrp`, `killpg`, `orphaned`, and telling a parent of a
stop), `ipc` (`send`, `recv`, `call`, `receive`, `reply`, `pass`, `copyin`,
`copyout`, `notify`, and what servers hear when a process ends), `desc`
(descriptors: `read`, `write`, `iocall`, `close`, `dup2`, `fdflags`, `give`,
`reserve` and `fill`), `signal` (sending, taking and masking signals,
stopping and continuing), `thread` (starting, joining and ending
threads, and `futex`), `pages` (the page allocator, and the images the build
loaded), `space` (address spaces: `window`, `brk`, `phys`, the stack's growth
and page faults), `spawn` (`spawn`, `spawnw`, `spawnas`, `loadw`, `environ`)
and `cred` (users: `getcred`, `setuid`, `setgid`, `setgroups`, and who may
signal whom), over `console` (the kernel's messages, `puts` and `conout`), `mem`
(where a process's address is in the kernel), `proc` (a process's
record), `kdata` (the kernel's globals) and `word` (words in memory, and
the clock).
`tools/kernel.py --tryst` builds it into `kernel/kernel-tryst.s`, a
section of the kernel's code whose names start with `k$`.

`lib.tst` holds its entries, the only names the assembly calls (`k$pick` in
`kernel/sched.s`). A record crosses as its address, and a yes or no as 1 or 0,
since a Tryst `false` is -1. The system-call trap passes the caller's record to
`k$on_syscall` (`kernel/syscall.s`): the call's routine leaves its result in the
record for `resume` to return, and what comes back says what this hart does
next: resume the caller, pick another (it sleeps), release it, or queue it
again and pick (it yields). The outcome alone decides: nothing reads the
caller's record after a call that put it to sleep (but for one debug
check, under the lock, that it did sleep, which moves inside the sleep with
B4), since once the kernel lock is split (#234) another hart may already be
waking and running it. A panic
says `trylobite: panic in the kernel: ` and what failed, and halts.

The build checks the stack. Each hart has one of 2,187 trytes in the
kernel stacks' page (`P_KSTACK`), and each grows down towards the hart
below's, so a chain of calls too deep would write over that hart's stack
(hart −4's, over the page before `P_KSTACK`) rather than fault. `tools/kernel.py` walks the calls
of the Tryst and the Rust together and fails if the deepest could take more than
there is.

## Rust in the kernel

One part stays Rust, the entropy pool (Random numbers, above): it stands on
vetted cryptography, the RustCrypto crates' ChaCha20 and SHA-256, and there is
none of our own. It is the crate
[`kernel/rust/trykern`](../kernel/rust/trykern): `random`, over `word`, which
reads the machine's words. `make kernel` (`tools/kernel.py`) builds
it with cargo for detrytus' Rust target and translates it with `detrytus
ll` (detrytus docs/rust.md) into `kernel/trykern.s`, which
`include/kernel.s` includes: its code in the kernel's code pages, its
data after the kernel's own data. It is a build product, not kept in
the repository; the tests build it before they start.

Its two functions named `rk_*` are the roots `ll` keeps with what they reach. The
Tryst calls them, under the devices' lock (`DEV`): `rk_random_event(source)` notes an
interrupt, and `rk_random_u32()` gives 32 random bits. A Rust `i64` is two
registers and a Tryst word one, and the Rust holds an `i32` or `u32` as its unsigned
value, so only a number from 0 to 2^31 - 1 goes in, and one from 0 to 2^32 - 1
comes out. The kernel's addresses are below 0, all within ±2³¹, which
`ll --signed-pointers` makes Rust's pointers reach. A panic ends in `abort`
(`kernel/rt.s`), a kernel panic.
