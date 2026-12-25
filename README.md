# trylobite

trylobite is a small Unix-like operating system for a computer that
counts in threes. It has processes, a filesystem, a shell with pipes and
job control, a network stack, `ssh`, a `vi`, and about sixty programs
in all, running on [detrytus](https://github.com/sgaduuw/detrytus), a
**balanced-ternary** machine.

detrytus doesn't exist in silicon. It is a written specification plus
an emulator that runs on your laptop, so you can boot trylobite and
poke at it in a few minutes, with no special hardware and no root
access.

The name is *trilobite* with a *tryte* in it: an ancient sea creature,
living among the detritus.

## Wait, ternary?

Almost every computer you have used is binary: each digit (bit) is 0 or
1. A ternary computer uses digits with three values instead, called
**trits**. trylobite's machine uses *balanced* ternary, where the three
values are **−1, 0 and +1**.

Each place in a number is worth three times the one to its right (1, 3,
9, 27, ...), and each digit says whether to subtract that amount, skip
it, or add it. Writing − for −1:

| Number | Balanced ternary | Worked out |
|-------:|:----------------:|:-----------|
| 1 | `1` | 1 |
| 2 | `1−` | 3 − 1 |
| 5 | `1−−` | 9 − 3 − 1 |
| 8 | `10−` | 9 − 1 |
| −5 | `−11` | −9 + 3 + 1 |

A few nice things fall out of this:

- **Negative numbers need no sign bit and no two's complement.** To
  negate a number, flip every trit: −5 is 5 with each digit flipped.
- **Rounding is just dropping digits.** Cutting trits off the end of a
  balanced-ternary number rounds it to the nearest value, with no
  special cases.
- **More fits in fewer digits.** A *tryte* here is 9 trits: 19,683
  different values, from −9,841 to +9,841. A machine *word* is 27
  trits, a range of about ±3.8 trillion.

This isn't just a thought experiment. The **Setun** (1958) and
**Setun-70** (1970), built at Moscow State University, were real
balanced-ternary computers. trylobite is not Setun software: detrytus
is a modern design of its own, with paging, interrupts and up to nine
cores. What it shares with the Setun is the number system, and the
question of what building on it is like.

## What you can do with it

- **Use a shell.** `ls`, `cat`, `cd`, pipes (`|`), redirection (`<`,
  `>`, `>>`), variables, quoting, line editing with history and Tab
  completion. Ctrl-C ends a program; Ctrl-Z, `jobs`, `fg` and `bg`
  give you job control.
- **Run real programs.** File tools (`grep`, `sort`, `find`, `diff`,
  `tar`, `less`), system tools (`ps`, `top`, `kill`, `free`, `df`), a
  `vi` editor, and toys like `rmandel`, which draws the Mandelbrot set.
- **Keep files.** Files live on a disk image, in a copy-on-write
  filesystem with owners, permissions and timestamps. A tool on your
  computer puts files on the disk and reads them back.
- **Go online.** `ping`, `nc`, `host`, a web server and client, and an
  NTP client that sets the clock. A machine can reach the internet
  through your computer, or talk to a second machine.
- **Log in remotely.** `sshd` starts at boot and works with ordinary
  OpenSSH, so you can `ssh` into the machine from your own terminal.
- **Use several cores.** Up to nine harts (cores), which can be added
  and removed while it runs.

## Try it

You need:

- [rustup](https://rustup.rs/), with Rust 1.97 or later for the
  emulator. trylobite's programs are built with one exact Rust release,
  which rustup fetches by itself the first time.
- Python 3 and `make`.

Install the emulator, at the version this repository is tested with:

```bash
tools/install-detrytus
```

Build the disk image. The first build compiles every program and takes
a few minutes:

```bash
make
```

Then boot it and type at it:

```bash
make run
```

detrytus stops at a `boot>` prompt first: press Enter, or wait five
seconds. You get the boot messages and then a `$` prompt. Try `ls`, `ls bin`,
`hello | upper`, `ps`, `rmandel` or `vi notes`. `exit` (or Ctrl-D)
powers the machine off, and Ctrl-] stops it from outside.

What you type goes to the machine as if over a serial line: the arrow
keys, Home and End, Ctrl-A/E/U/K/W/L and Tab all work as in a Unix
shell. Rebuilding the disk with `make` starts it afresh, without what
earlier sessions wrote.

### What the boot messages mean

Lines starting `trylobite:` come from the kernel, and lines starting
`init:` from the first program it starts. A boot looks like this:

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
init: started console, process 1
init: started disk, process 2
init: started fs, process 3
init: started pipe, process 4
init: started net, process 5
init: started ip, process 6
init: started /sbin/ntpd, process 7
init: started /sbin/svcd, process 8
init: starting sh
$ svcd: started dhcp, process 10
svcd: started sshd, process 11
```

First the kernel reports what it found: memory, cores, devices. Then
init starts the console, disk, filesystem, pipe and network services,
each a separate process, then the programs listed in `/etc/init`
(`ntpd`, and `svcd`, which starts the daemons of `/etc/svc.d`, each as
a user of its own, and says so as it goes), and finally the shell,
`sh`. Notice the negative page numbers: the kernel
lives at negative addresses and programs at positive ones.

### A scripted session

Instead of typing, you can hand the machine a file of input. Every run
is then the same, which is handy for experiments. Add a file to the
disk first:

```bash
printf 'Ternary computers count in trits.\n' > notes.txt
tools/fs.py put disk.img notes.txt
printf 'ls\ncat notes.txt\nfail\necho "one   arg" two\nhello | upper | wc\ncat notes.txt | upper > shout\ncat shout\nexit\n' > session.txt
detrytus run --input session.txt --disk disk.img --max-steps 100000000
```

A scripted run stops after 10 million instructions unless told
otherwise, and this one needs a little more; `--max-steps` gives it
room. After the boot messages:

```text
$ ls
bin/
etc/
34 notes.txt
sbin/
$ cat notes.txt
Ternary computers count in trits.
$ fail
trylobite: process 11 exited with code 3
sh: exit 3
$ echo "one   arg" two
one   arg two
trylobite: process 12 exited with code 0
$ hello | upper | wc
trylobite: process 13 exited with code 0
trylobite: process 14 exited with code 0
1 5 38
trylobite: process 15 exited with code 0
$ cat notes.txt | upper > shout
trylobite: process 16 exited with code 0
$ cat shout
TERNARY COMPUTERS COUNT IN TRITS.
$ exit
trylobite: process 10 exited with code 0
trylobite: process 7 killed
trylobite: process 8 killed
trylobite: process 9 killed
trylobite: process 0 exited with code 0
trylobite: all processes exited after 169 timer interrupts
```

The kernel notes each program as it exits. The disk keeps what the
session wrote: `tools/fs.py cat disk.img shout` prints it on your
computer. `tools/fs.py` can also `ls`, `mkdir` and `check` a disk image, and
`www` puts a directory in `/var/www`, which `httpd` serves.

### The smallest demo

`demo.s` boots the kernel on three cores with just two processes that
send each other messages. It needs no disk:

```bash
detrytus run demo.s --ram-pages 81 --harts 3
```

```text
trylobite: version 0.1.0, a microkernel for detrytus, the balanced-ternary machine
trylobite: memory: 81 pages (1594323 trytes), 35 free
trylobite: harts: 3
trylobite: irq0: interrupt controller, 3 sources, at page -13
trylobite: cons0: console, at page -1
trylobite: disk0: block device, no disk, at page -14
trylobite: net0: network device, no link, at page -16
trylobite: process table: 243 slots, 3 programs in the image
trylobite: starting init
init: starting pong and ping
trylobite: process 0 exited with code 0
ping: sending 1
ping: sending 2
pong: got 1
ping: sending 3
pong: got 2
trylobite: process 2 exited with code 0
pong: got 3
trylobite: process 1 exited with code 0
trylobite: all processes exited after 3 timer interrupts
```

## Networking

`make run` gives the machine a network connection through your
computer (`--net user`). detrytus plays the router at 10.0.0.1, which
is also your computer, and answers name lookups at 10.0.0.3. It needs
no root and no setup:

```text
$ ping 10.0.0.1 1
reply from 10.0.0.1: seq 1, 1.412 ms
$ host localhost
localhost has address 127.0.0.1
$ echo hello host | nc 10.0.0.1 9009
HELLO HOST
```

(Here a server on your computer answers in capitals on port 9009.)
`ping`, `nc` and `host` take names as well as addresses. `make run
NET=` boots without a network.

### ssh into the machine

`sshd` starts at boot. To log in as root, put your public key on the
disk, then boot with port 2222 on your computer forwarded to the
machine's port 22:

```bash
tools/fs.py mkdir disk.img .ssh
tools/fs.py put disk.img ~/.ssh/id_ed25519.pub .ssh/authorized_keys
detrytus run --disk disk.img --net user --forward 2222:22
```

From another terminal:

```bash
ssh -p 2222 root@localhost
```

The machine makes its host key the first time someone connects, which
takes a moment. Root logs in by key only. Other users (`/etc/passwd`)
can use their own `~/.ssh/authorized_keys`, or a password set with
`passwd`.

### Two machines

Two machines can be linked over UDP on your computer. Run each in its
own terminal, on its own copy of the disk. Both start as 10.0.0.2, so
give the second its own hardware address with `--mac`, and its own IP
address once it is up:

```bash
cp disk.img a.img && cp disk.img b.img
```

```bash
detrytus run --disk a.img --net udp:127.0.0.1:9101,127.0.0.1:9102
```

```bash
detrytus run --disk b.img --net udp:127.0.0.1:9102,127.0.0.1:9101 --mac 02:00:00:00:00:02
```

On the second machine:

```text
$ ifconfig 10.0.0.3/24
$ ping 10.0.0.2
reply from 10.0.0.2: seq 1, 2.794 ms
reply from 10.0.0.2: seq 2, 1.798 ms
reply from 10.0.0.2: seq 3, 1.387 ms
$ echo over tcp | nc 10.0.0.2 7
over tcp
$ echo hello from B | nc 10.0.0.2 9000
```

Port 7 is an echo service built into the network service. The last
line arrives on the first machine if it is listening with `nc -l 9000`.
`--net loop` instead gives a single machine a link that hands every
packet straight back.

## Useful options

| Option | What it does |
|--------|--------------|
| `--disk FILE` | the disk image to boot from |
| `--input FILE` | type the contents of FILE instead of reading the keyboard |
| `--max-steps N` | stop after N instructions (10 million by default for a scripted run) |
| `--harts N` | number of cores, 1 to 9 (default 1) |
| `--plug TIME:HART`, `--unplug TIME:HART` | add or remove a core while it runs |
| `--ram-pages N` | memory, in pages of 19,683 trytes (default 59,049) |
| `--net user`, `udp:...` or `loop` | a network link, as above |
| `--forward HOST:GUEST` | forward a TCP port on your computer to the machine |

`make run RAM_PAGES=N` and `make run NET=...` pass the same settings.
`detrytus debug` runs the same machine in a debugger.

## What's on the disk

The programs of `/bin` are written in Tryst, but for `ssh`, `ssh-keygen`
and the examples `rfact`, `rmandel`, `rsort`, `rsqrt` and
`rthreads`, which are in Rust. Those of `/sbin` are in Rust, but for
`dhcp`, `fsck`, `ifconfig`, `nologin`, `ntpctl`, `ntpd` and the servers of
`/dev/null`, `/dev/zero` and `/dev/random`.

| Kind | Programs |
|------|----------|
| Files | `ls`, `cp`, `mv`, `touch`, `chmod`, `chown`, `stat`, `head`, `grep`, `sort`, `diff`, `find`, `tar`, `less`, `tee`, `xargs`, `wc`, `vi` |
| System | `ps`, `top`, `kill`, `free`, `uptime`, `uname`, `dmesg`, `sleep`, `df`, `date`, `stty`, `printenv`, `fsck`, `ntpctl`, `svctl` |
| Network | `ping`, `ifconfig`, `host`, `nc`, `fetch` (an HTTP client), `ssh`, `ssh-keygen` |
| Users | `id`, `whoami`, `login`, `passwd`, `su` |
| Daemons, in `/sbin` | `dhcp`, `ntpd`, `sshd`, `httpd` (a static web server, with a site per host name), and `svcd`, which starts all but `ntpd` |
| Toys and examples | `hello`, `upper`, `echo`, `fail` (exits with 3), `spin` (loops for ever; try Ctrl-C), `rfact` (factorials up to 25!), `rmandel` (the Mandelbrot set), `rsqrt` (square roots), `rsort`, `rthreads` (counts primes on several cores) |

`/etc/init` lists what starts at boot, and `/etc/svc.d` the daemons
that run, a file each, copied from `/usr/share/svc`, where they ship
with `svc.disabled=1`. `svctl` lists, starts, stops, enables and
disables them (`svctl ls all`, `svctl enable httpd`). Uncomment `login` in
`/etc/init` to have the console ask who you are instead of handing you
a root shell. Root has no password on a new disk.

If `/etc/init` keeps the machine from starting, type `boot -s` at the
`boot>` prompt: you get a root shell before `/etc/init` is read, and
`exit` goes on with the boot. (Not Ctrl-D, which closes the console:
the machine then boots and powers off.)

## How it works

trylobite is a **microkernel**. The kernel itself does only a few
things: it runs processes, gives each its own memory, passes messages
between them, and keeps track of their open files. Everything else,
even the disk driver and the filesystem, is an ordinary process that
other processes send messages to:

```text
          ┌──▶ fsd (files) ──▶ diskd (disk) ──▶ block device
          ├──▶ consd (console) ──▶ console
  sh ─────┼──▶ piped (pipes)
          └──▶ ipd (ARP, ping, UDP, TCP) ──▶ netd (frames) ──▶ network device

  every arrow is a message through the kernel: call, receive, reply
  init, process 0, starts the services, those /etc/init names, then sh
```

| Service | Name | Job |
|---------|------|-----|
| `tryst/init` | | starts the services, then what `/etc/init` names, then the shell |
| `tryst/fsd` | `fs` | the filesystem: paths, directories, open files, starting programs (in Tryst) |
| `tryst/diskd` | `disk` | drives the disk, for the file server alone |
| `tryst/consd` | `console` | drives the console, and turns Ctrl-C and Ctrl-Z into signals |
| `tryst/piped` | `pipe` | pipes |
| `tryst/netd` | `net` | drives the network device, for the IP server alone |
| `tryst/ipd` | `ip` | IPv4: ARP, ping, UDP and TCP |

A program finds a service by name and sends it messages, or uses a
file descriptor the service handed it. The kernel never touches file
data and knows nothing about filesystems.

### Ternary all the way down

Nothing is binary underneath, and a few things look different because
of it:

- **−1 is an ordinary number**, so no system call uses it to mean
  "failed". Errors are negative numbers with names (`E_NOENT`,
  `E_BADF`, ...).
- **Flags are trits.** `open`'s `O_CREAT`, `O_TRUNC` and `O_APPEND`
  are 3, 9 and 27, and add up the way Unix flags are OR-ed together.
- **The kernel lives at negative addresses** and programs at positive
  ones, with page 0 unmapped between them. The nine cores are numbered
  −4 to +4.
- **Code is dense.** Two short instructions can share one word.

## Status

trylobite works and is still growing. It has never run on hardware,
because the machine exists only as a specification and its emulator.

The kernel is partly detrytus assembly, partly Rust and, where the port
has reached, partly Tryst. The programs on
the disk are Rust or, most of those in `/bin`, **Tryst**, detrytus's own
language. There is no Rust compiler for the machine
as such: Rust is compiled as usual to LLVM's intermediate code, and
detrytus's own tool, `detrytus ll`, translates that to detrytus machine
code. The programs use **trystd**, trylobite's own small version of
Rust's standard library. There is no C compiler yet, so no software has
been ported from elsewhere.

Some things that are missing: a repair mode for `fsck`, SSH
rekeying (a session ends after about a gigabyte), and passphrases on
SSH keys.

## Going deeper

- [`docs/kernel.md`](docs/kernel.md): the kernel and its services in
  full, with every system call.
- [`docs/filesystem.md`](docs/filesystem.md): the disk format, the
  filesystem's protocol and how programs get their arguments.
- [`docs/decisions/`](docs/decisions/): the design decisions and why
  they were made, a file each, by date.
- [`CONTEXT.md`](CONTEXT.md): the glossary.
- [`AGENTS.md`](AGENTS.md): how changes are made, and the conventions.
- The machine: detrytus's
  [README](https://github.com/sgaduuw/detrytus#readme) and its
  instruction set,
  [`docs/isa.md`](https://github.com/sgaduuw/detrytus/blob/main/docs/isa.md).

## Layout

| Path | Contents |
|------|----------|
| `kernel/` | the kernel: assembly for traps, scheduling, locks and the process table, and `kernel/rust/trykern`, its Rust part (its Tryst part is `tryst/kernel`) |
| `firmware/` | the first code to run, which hands over to the kernel |
| `include/` | shared constants: memory map, system calls, error numbers, service protocols |
| `servers/` | the programs built into the kernel image that run the system, one directory each: the file, disk, console, pipe, network and IP servers, and `init` |
| `examples/` | demonstration programs of the kernel image: `ping`, `pong` and the demo's `init` |
| `bin/`, `sbin/` | the programs for the disk's `/bin` and `/sbin`, one directory each (`bin/ssh/main.rs` is `/bin/ssh`, `bin/wc/main.tst` is `/bin/wc`) |
| `crates/` | `trystd` (the standard library), `tryfs` (the disk format), `tryssh` and `trycrypto` (SSH and audited cryptography), and the other shared Rust crates |
| `lib/` | Trice and assembly libraries, the Rust that Tryst programs call, and the programs' start code, `rust-start.s` and `tryst-start.s` |
| `etc/` | `/etc/init`, `passwd`, `group` and `shadow` for new disks |
| `usr/share/svc/` | the services that ship, off; `make` enables `dhcp` and `sshd` |
| `tools/` | host tools: `fs.py` for disk images, the build scripts, `install-detrytus`, `benchmark.py` |
| `tests/` | the test suite, and a harness that builds kernels with test programs |
| `demo.s`, `shell.s` | the two kernel builds: the two-process demo, and the full system |

## Development

The tests need [uv](https://docs.astral.sh/uv/). They boot kernels with
small test programs and check everything from memory isolation and
system calls to the shell, the network and SSH. Each test runs on one
core and again on three. These are the checks CI runs:

```bash
uv sync
```

```bash
uv run pytest -n auto
```

```bash
uv run ruff check tests tools
```

```bash
uv run ruff format --check tests tools
```

`make benchmark` times the emulator on a fixed job, sorting 10,000
lines through a pipeline. Its step count changes only when what the
machine does changes, so it doubles as a check that a change did what
was intended.

## License

MIT, see [`LICENSE`](LICENSE).
