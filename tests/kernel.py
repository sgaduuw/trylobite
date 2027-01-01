"""Build the kernel with chosen programs and run it on the detrytus
command, the `detrytus` binary (tools/install-detrytus installs it).

Programs are assembled with `detrytus asm`, run with `detrytus run`, and
memory after a run is read with `detrytus debug` and its `xp` command.
DETRYTUS names the binary; without it, `detrytus` on the PATH is used.
"""

import atexit
import itertools
import json
import multiprocessing
import os
import re
import shutil
import struct
import subprocess
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor
from dataclasses import dataclass
from pathlib import Path

from tools import fs
from tools.fs import built

ROOT = Path(__file__).parent.parent


def _table_pages() -> int:
    """The pages the kernel takes at boot for the process table and what
    goes with it, after the program images (tryst/kernel/pages.tst)."""
    from tools import fs

    k = fs.L
    trytes = k["NPROC"] * (k["PCB_SIZE"] + 9) + 3 * k["NHART"] * k["NPROC"]
    return -(-trytes // k["PAGE"])


TABLE_PAGES = _table_pages()
RAM_PAGES = 60 + TABLE_PAGES  # RAM of a machine build() makes, unless a test says
SHELL_RAM_PAGES = 243  # ... and of one an assembled file (shell.s) runs on
TEST_PASSWORD_ROUNDS = 10  # the guest checks a hash at its own rounds, in the emulator
# Harts the machine has when a test does not say: the suite runs once
# with each of these (tests/conftest.py sets it).
HARTS = 1
STEP_LIMIT = 124  # detrytus run's exit status when the program never powered off

# From docs/isa.md in the detrytus repository: trap causes (8.5) and the
# numbers of the argument registers (3.1).
LOAD_PAGE_FAULT = 7
BREAKPOINT = 5
REGISTERS = {"a0": 1, "a1": 2, "a2": 3}


def _work_dir() -> Path:
    """This process's directory for the files a test makes (disks,
    images, typed input). The first process of a run to import this
    module (pytest itself, or the xdist controller) makes a directory
    for the whole run, names it in the environment, and removes it as it
    exits; a process it starts (an xdist worker, a build pool's) inherits
    the name and works in a directory inside it. So a worker or child
    that dies without cleaning up leaves nothing once the run ends, and
    a disk a failed test keeps is copied out before then (conftest.py)."""
    run = os.environ.get(_RUN_DIR)
    if run and Path(run).is_dir():
        return Path(tempfile.mkdtemp(dir=run))
    made = Path(tempfile.mkdtemp(prefix="trylobite-"))
    os.environ[_RUN_DIR] = str(made)
    owner = os.getpid()

    def remove() -> None:
        if os.getpid() == owner:  # not in a forked child, which inherits this
            shutil.rmtree(made, ignore_errors=True)

    atexit.register(remove)
    return made


_RUN_DIR = "_TRYLOBITE_WORK_RUN"
_WORK = _work_dir()
_names = itertools.count()


@dataclass
class Replay:
    """What a run that used a disk needs to be told about or replayed if
    the disk is found damaged afterwards (tests/conftest.py saves it): the
    command, the host's time when it started (the machine's clock, unless
    the run fixed one with --clock), and what the emulator said on
    standard error."""

    args: list[str]
    started: float
    stderr: str
    before: bytes | None = None  # the disk as the run found it, for the last run only


# Each disk's last run, by the disk file's path.
RUNS: dict[str, Replay] = {}


def detrytus(*args: str, stdin: str | None = None) -> subprocess.CompletedProcess[str]:
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise RuntimeError(
            "no detrytus command: run tools/install-detrytus, or set DETRYTUS"
        )
    disks = [args[i + 1] for i, a in enumerate(args[:-1]) if a == "--disk"]
    before = {d: Path(d).read_bytes() for d in disks if Path(d).exists()}
    started = time.time()
    done = subprocess.run(
        [binary, *args], input=stdin, capture_output=True, text=True, cwd=ROOT
    )
    for replay in RUNS.values():
        replay.before = None  # a few megabytes each: only the last run's kept
    for disk in disks:
        RUNS[disk] = Replay(list(args), started, done.stderr, before.get(disk))
        # The emulator says a host write to the disk file failed, once,
        # and goes on: the disk then misses blocks the machine wrote.
        assert f"detrytus: {disk}: " not in done.stderr, done.stderr
    return done


@dataclass
class Image:
    """An assembled image: where it is, and what its metadata names."""

    path: Path
    symbols: dict[str, int]
    labels: dict[str, int]
    trytes: set[int]  # the addresses it fills
    # The RAM to run it with when a run does not say: the kernel asks the
    # machine how much it has, so this is the test's choice, not the build's.
    ram_pages: int = SHELL_RAM_PAGES


def read_image(path: Path) -> Image:
    """Read a .dti file's metadata and the addresses its segments fill."""
    data = path.read_bytes()
    assert data[:4] == b"DTI\x01", path
    (meta_len,) = struct.unpack_from("<I", data, 4)
    meta = json.loads(data[8 : 8 + meta_len])
    pos = 8 + meta_len
    (count,) = struct.unpack_from("<I", data, pos)
    pos += 4
    trytes: set[int] = set()
    for _ in range(count):
        start, n = struct.unpack_from("<qI", data, pos)
        pos += 12 + -(-9 * n // 5)  # five trits to a byte
        trytes.update(range(start, start + n))
    return Image(path, meta["symbols"], meta["labels"], trytes)


def _assemble(args: list[str], stdin: str | None = None) -> Image:
    out = _WORK / f"build{next(_names)}.dti"
    done = detrytus("asm", *args, "-o", str(out), stdin=stdin)
    assert done.returncode == 0, done.stderr
    return read_image(out)


def assemble_file(path: Path) -> Image:
    return _assemble([str(path)])


# The IP server's heap (servers/ipd): at startup its tables and the
# first connection's buffers, which hold IPD_HEAP_PAGES more than
# RAM_PAGES allows a server's windows and data (measured with PI_PAGES:
# 19 pages serving, less its image's second page and its stack page,
# against the 11 of the assembly server RAM_PAGES was set for); and the
# buffers of each connection open at once past the first, two of four
# pages (tryst/ipd/tcp.tst, TBUF). A machine is provisioned for IPD_DEFAULT_CONNECTIONS
# of ipd's NTCP (32), to keep test machines small; a test that needs more
# passes connections= to ipd_pages, or its own ram_pages to run_image.
IPD_HEAP_PAGES = 6
IPD_CONNECTION_PAGES = 8
IPD_DEFAULT_CONNECTIONS = 8


def ipd_pages(image: Image, connections: int = IPD_DEFAULT_CONNECTIONS) -> int:
    """The pages of RAM run() gives the IP server in image past
    RAM_PAGES: its image's pages past one, each twice (in the image and
    in its process), the stack pages it maps at boot and its heap with
    the buffers of as many connections open at once as `connections`, by
    default IPD_DEFAULT_CONNECTIONS, fewer than ipd's NTCP. 0 for an image without
    it."""
    if "ip$ipd_main" not in image.labels:
        return 0
    pages = 2 * (image.symbols["IP_PAGES"] - 1) + image.symbols["IP_STACK_PAGES"]
    return pages + IPD_HEAP_PAGES + (connections - 1) * IPD_CONNECTION_PAGES


def build_ram_pages(image: Image, files: bool) -> int:
    """The RAM run() gives a machine build() made: RAM_PAGES, and the
    pages the file server's image takes past one, each twice (in the
    image and in its process), and the stack pages it maps at boot when
    it runs; and what the IP server needs (ipd_pages)."""
    pages = RAM_PAGES + 2 * (image.symbols.get("FS_PAGES", 1) - 1)
    if files:
        pages += image.symbols["FS_STACK_PAGES"]
    return pages + ipd_pages(image)


EXIT = "li a0, SYS_EXIT\n        sys"
DONE = f"li a1, 0\n        {EXIT}"

# An init that starts programs 1 and 2 and leaves: they get process
# numbers 1 and 2, and init's slot, 0, is free again.
SPAWN_BOTH = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        {DONE}
"""


# A process that asks for its number forever: it never yields, but it is
# in the kernel all the time, and each call returns to it.
GETPID_LOOP = """
1:      li    a0, SYS_GETPID
        sys
        j     1b
"""


# A process that prints "y\n" with putc 3,000 times: a line of its own on
# another hart, flushed under C as often as it can, to land inside a
# longer line that is not printed whole (test_conout, test_kernel).
PUTC_LOOP = f"""
        li    s1, 3000
1:      li    a0, SYS_PUTC
        li    a1, 'y'
        sys
        li    a0, SYS_PUTC
        li    a1, 10
        sys
        addi  s1, s1, -1
        bnez  s1, 1b
        {DONE}
"""


def printed_through(console: str, line: str) -> bool:
    """`line` is whole in `console`, and PUTC_LOOP's lines come before it
    and after it: the other hart printed all the while."""
    at = console.find(line)
    return at >= 0 and "y\n" in console[:at] and "y\n" in console[at + len(line) :]


def send_to_2(value: int) -> str:
    """Send value to process 2, waiting for it to exist: init may be
    preempted between its two spawns, so process 1 can run first."""
    return f"""
1:      li    a0, SYS_SEND
        li    a1, 2
        li    a2, {value}
        sys
        li    t0, E_NOPROC
        bne   a0, t0, 2f
        li    a0, SYS_YIELD
        sys
        j     1b
2:"""


FAULT_LINE = re.compile(
    r"process (\d+) faulted, cause (-?\d+) (at address|instruction) (-?\d+)\n"
)


def faults(console: str) -> list[tuple[int, int, str, int]]:
    """The kernel's fault lines, parsed: the process, the cause, what the
    trap's tval is ("at address" or "instruction") and its value."""
    return [
        (int(p), int(c), what, int(v)) for p, c, what, v in FAULT_LINE.findall(console)
    ]


# A thread's stack, below the first thread's (which grows down from V_USER)
# in the lower half of the process's page.
STACK = "V_USER - 3000"


def thread(entry: str, arg: str = "li a3, 0", stack: str = STACK) -> str:
    """Start a thread at entry: its number in a0."""
    return f"""
        li    a0, SYS_THREAD
        la    a1, {entry}
        li    a2, {stack}
        {arg}
        li    a4, 0
        sys"""


def join(register: str, how: str = "JOIN_WAIT") -> str:
    """Wait for the thread whose number is in `register`, which is not a0: what
    it ended with in a1."""
    return f"""li    a0, SYS_JOIN
        mv    a1, {register}
        li    a2, {how}
        sys"""


def wait_for(register: str) -> str:
    """Wait for the child whose number is in register; a0 and a1 then say
    how it ended."""
    return f"li a0, SYS_WAIT\n        mv a1, {register}\n        sys"


# getc from the console server, in a build with console: a0 = the next
# code point, or GETC_NONE.
GETC = "CALL_CONSOLE\n        li    a2, CN_GETC\n        sys"


def exit_with(register: str) -> str:
    return f"mv a1, {register}\n        {EXIT}"


# The servers a build can add, from program 3 on: the disk server, the
# file server, which needs it, the console server, the pipe server and
# the network server.
# init's first lines start them in that order, so with files the disk
# server is process 1 and the file server process 2.
SERVERS = {
    "disk": "servers/diskd/diskd.s",
    "fs": "servers/fsd/fsd.s",
    "console": "servers/consd/consd.s",
    "pipe": "servers/piped/piped.s",
    "net": "servers/netd/netd.s",
    "ip": "servers/ipd/ipd.s",
}
# The servers whose image may take more than a page, and the symbol that
# says how many: the build starts the next program's section that many
# pages, less one, further on.
PAGES_SYMBOLS = {"fs": "FS_PAGES", "ip": "IP_PAGES"}


def start(program: int) -> str:
    return f"""
        li    a0, SYS_SPAWN
        li    a1, {program}
        sys
"""


def open_device(server: str, op: str, fd: str) -> str:
    """Open a device server's descriptor, which it gives only to its
    parent (program 0, or init in shell.s), as descriptor fd, as init
    keeps it; a child spawned after that inherits it. a0 is fd, or how
    the open failed."""
    return f"""
        .gp   USER_GP
        CALL_{server.upper()}
        li    a2, {op}
        sys
        bltz  a0, 1f
        mv    t0, a0
        mv    a1, a0
        li    a0, SYS_DUP2
        li    a2, {fd}
        sys
        li    t1, {fd}
        beq   t0, t1, 1f
        mv    a1, t0
        li    a0, SYS_CLOSE
        sys
        li    a0, {fd}
1:"""


def close_fd(fd: str) -> str:
    return f"""
        li    a0, SYS_CLOSE
        li    a1, {fd}
        sys
"""


# The disk server's descriptor, as DISK_FD; the network server's, as NET_FD.
OPEN_DISK = open_device("disk", "DK_OPEN", "DISK_FD")
OPEN_NET = open_device("net", "NT_OPEN", "NET_FD")


def disk_io(
    op: str, block: int | str, buffer: str = "V_BLOCK", fd: str = "DISK_FD"
) -> str:
    """A disk call on the disk's descriptor: IO_READ or IO_WRITE of block
    to or from the page-sized buffer centred at buffer; a0 is how it went.
    block may be a register (s0, t1, ...) or a number."""
    load = "mv" if re.fullmatch(r"[sta]\d+", str(block)) else "li"
    return f"""
        li    a0, SYS_IOCALL
        li    a1, {fd}
        li    a2, {op}
        {load}    a3, {block}
        li    a4, {buffer}
        sys"""


# A line of its own, CALL_FS, CALL_DISK or CALL_CONSOLE (a label may lead, a
# # comment may trail), starts a call to that server in a test program:
# build expands it to a lookup of the server's name, waiting for it to
# register (_call_lookup), then a0 = SYS_CALL and a1 = the server, so
# that a2 onwards follow as for any call. A lookup a caught signal cut
# short (E_INTR) is made again; any other failure exits with LOOKUP_FAILED
# instead of calling an error code. Each program gets its own copy of the
# name, since all programs share one symbol table, and each expansion its
# own labels, so a program may have several CALL_ lines.
CALLS = {
    name: re.compile(rf"^( *(?:\w+: *)?)CALL_{name.upper()} *(?:#.*)?$", re.M)
    for name in SERVERS
}


LOOKUP_FAILED = 7777  # the exit code of a CALL_ whose lookup failed


def _call_lookup(lead: str, name: str, retry: str) -> str:
    """The lookup a CALL_ line expands to: E_INTR looks again (a caught
    signal or a stop cut the wait short, and nothing happened), any other
    negative result exits with LOOKUP_FAILED rather than call a pid that
    is an error code. lead is the line's indent and label, if any."""
    pad = " " * 8
    return (
        f"{lead.rstrip()}\n{retry}:\n"
        f"{pad}li    a0, SYS_LOOKUP\n{pad}la    a1, {name}\n"
        f"{pad}li    a2, LOOKUP_WAIT\n{pad}sys\n"
        f"{pad}li    a2, E_INTR\n{pad}beq   a0, a2, {retry}\n"
        f"{pad}bgez  a0, {retry}_ok\n"
        f"{pad}li    a1, {LOOKUP_FAILED}\n{pad}{EXIT}\n"
        f"{retry}_ok:\n{pad}mv    a1, a0\n{pad}li    a0, SYS_CALL"
    )


def find_servers(program: str, n: int) -> str:
    """program with each CALL_ line expanded (_call_lookup: the lookup, its
    retry on E_INTR, the LOOKUP_FAILED exit, labels find_fs_n_i and the
    like), and the name strings, labelled find_fs_n, find_disk_n and
    find_console_n, added at its end."""
    for name, pattern in CALLS.items():
        if not pattern.search(program):
            continue
        label = f"find_{name}_{n}"
        count = itertools.count()
        program = pattern.sub(
            lambda m, label=label, count=count: _call_lookup(
                m.group(1), label, f"{label}_{next(count)}"
            ),
            program,
        )
        program = f'{program}\n{label}: .string "{name}"\n'
    return program


def one_page(program: str, n: int) -> str:
    """program n, closed with a check that it ends within its page. build gives
    each of prog0 to prog2 one page and no IMAGE_PAGES word, so a program
    that ran on would be assembled over the next image's first word, which
    the kernel reads as that image's size. (Not in find_servers: a program
    file from disk_program takes several pages.)"""
    return f"""{program}
prog{n}_end:
        .assert prog{n}_end <= V_USER + 9842, "test program {n} outgrows its one page"
"""


def build(
    init: str,
    prog1: str = DONE,
    prog2: str = DONE,
    ram_pages: int = RAM_PAGES,
    files: bool = False,
    disk_server: bool = False,
    console: bool = False,
    pipes: bool = False,
    net: bool = False,
    ip: bool = False,
    kernel: str = "include/kernel.s",
) -> Image:
    """The kernel with init as program 0 and prog1, prog2 to spawn; with
    disk_server, also the disk server (servers/diskd/diskd.s), with files
    the file server (servers/fsd/fsd.s) after it, and with console the
    console server (servers/consd/consd.s), with pipes the pipe server
    (servers/piped/piped.s), and with net the network server
    (servers/netd/netd.s), and with ip the IP server (servers/ipd/ipd.s)
    after it, all of which init starts first. kernel is
    the file to include for the kernel: a test may give a changed copy
    (kernel_with)."""
    servers = [
        *(["disk"] if files or disk_server else []),
        *(["fs"] if files else []),
        *(["console"] if console else []),
        *(["pipe"] if pipes else []),
        *(["net"] if net or ip else []),
        *(["ip"] if ip else []),
    ]
    server = ""
    shift = ""  # the pages past one of the images before (PAGES_SYMBOLS)
    for k, name in enumerate(servers, 3):
        server += f"""
        .section prog{k}, (P_PROG0 + {k}{shift}) * PAGE, V_USER
        .include "{SERVERS[name]}"
"""
        if name in PAGES_SYMBOLS:
            shift += f" + {PAGES_SYMBOLS[name]} - 1"
    # The file server gets the disk's descriptor, and the IP server the
    # network's, as init gives them: program 0 opens it, the client
    # inherits it, and program 0 closes it again, so a test starts with no
    # descriptors, as before.
    clients = {"fs": (OPEN_DISK, "DISK_FD"), "ip": (OPEN_NET, "NET_FD")}
    prefix = ""
    for k, name in enumerate(servers, 3):
        if name in clients:
            prefix += clients[name][0]
        prefix += start(k)
        if name in clients:
            prefix += close_fd(clients[name][1])
    init, prog1, prog2 = (
        one_page(find_servers(p, n), n)
        for n, p in enumerate((prefix + init, prog1, prog2))
    )
    source = f"""
        .equ  NPROG, {3 + len(servers)}
        .include "{kernel}"
        .section prog0, P_PROG0 * PAGE, V_USER
{init}
        .section prog1, (P_PROG0 + 1) * PAGE, V_USER
{prog1}
        .section prog2, (P_PROG0 + 2) * PAGE, V_USER
{prog2}
{server}"""
    # On stdin, .include paths start from the working directory: the root.
    image = _assemble(["-"], stdin=source)
    image.ram_pages = ram_pages
    return image


def kernel_with(name: str, old: str, new: str) -> Path:
    """include/kernel.s, but with `new` for `old` in kernel/`name`: a copy
    in the run's work directory, the kernel for build. Its includes name the
    repository's files, the changed one excepted."""
    work = Path(tempfile.mkdtemp(dir=_WORK))
    text = (ROOT / "kernel" / name).read_text()
    assert text.count(old) == 1, f"kernel/{name} has changed"
    (work / name).write_text(text.replace(old, new))
    include = (ROOT / "include" / "kernel.s").read_text()
    assert f'.include "../kernel/{name}"' in include, "include/kernel.s has changed"

    def resolved(m: re.Match) -> str:
        changed = m[1] == f"../kernel/{name}"
        path = work / name if changed else ROOT / "include" / m[1]
        return f'.include "{path.resolve()}"'

    (work / "kernel.s").write_text(re.sub(r'\.include "([^"]+)"', resolved, include))
    return work / "kernel.s"


# The kernel's boot report ends with this line, and init in shell.s ends
# its own (each server it started) with the second, just before the shell
# prints its first prompt (or the third, for login: an /etc/init line).
BOOT_END = "trylobite: starting init\n"
SHELL_START = "init: starting sh\n"
LOGIN_START = "init: starting login\n"


def after_boot(console: str) -> str:
    """What a console printed after the boot report: after the kernel's
    lines up to starting init, and after init's up to starting the shell
    when it starts one."""
    _, found, rest = console.partition(BOOT_END)
    assert found, console
    for start in (SHELL_START, LOGIN_START):
        _, found, shell = rest.partition(start)
        if found:
            return shell
    return rest


# What a continue in `detrytus debug` runs at most: its DEFAULT_LIMIT.
DEBUG_LIMIT = 10_000_000


@dataclass
class Run:
    console: str
    exit_code: int | None  # None if it was still running at the step limit
    image: Image
    ram_pages: int
    harts: int
    steps: int | None  # None if it was still running at the step limit
    hotplug: list[str]  # the --plug and --unplug options it ran with
    input_options: list[str]  # --input FILE, if it was given console input
    disk_options: list[str]  # --disk FILE --disk-blocks N, if it had a disk

    def procs(self) -> int:
        """The process table's physical address, once the program has
        stopped: pages.tst took pages for it and left their address,
        through the direct map, in procs_at."""
        k = self.image.symbols
        (at,) = self.words([self.image.labels["procs_at"] + k["KOFF"]])
        assert at is not None
        return at - k["DMAP"]

    def words(
        self, addresses: list[int], disk: tuple[Path, int] | None = None
    ) -> list[int | None]:
        """Words of physical memory once the program has stopped, each
        centred on an address; None where nothing is mapped. The debugger
        runs the image to the same end and reads them with xp. It closes
        the console first, as run does, so getc ends at the end of the
        input rather than waiting for more. A run with a disk needs `disk`,
        a copy of it made before the run: the rerun writes it again."""
        # Running again on the disk the run wrote would not be the same run.
        assert disk or not self.disk_options, (
            "words() reruns a run with a disk on a copy"
        )
        assert self.steps is not None, "words() reruns only a run that ended"
        # The debugger's continue stops after DEBUG_LIMIT steps (detrytus's
        # cli/src/debug/engine.rs, DEFAULT_LIMIT): enough of them to reach
        # the end, as a round of harts is no more steps than the run's own
        # count. One past the end only says it has powered off.
        script = _WORK / f"read{next(_names)}.txt"
        continues = "continue\n" * (self.steps // DEBUG_LIMIT + 2)
        script.write_text(
            "eof\n" + continues + "".join(f"xp {a} 1\n" for a in addresses)
        )
        done = detrytus(
            "debug",
            str(self.image.path),
            "--ram-pages",
            str(self.ram_pages),
            "--harts",
            str(self.harts),
            *self.hotplug,
            *self.input_options,
            *disk_options(disk),
            "-x",
            str(script),
            "--batch",
        )
        assert done.returncode == 0, done.stderr
        # The same run, or the words are another moment's: the same end, and
        # the same console once the stops at each limit are taken out (each
        # prints its line and where it stopped, mid-line as may be).
        assert f"powered off with exit code {self.exit_code}\n" in done.stdout, (
            done.stdout[-500:]
        )
        printed = re.sub(
            r"stopped: still running after \d+ steps\n=> [^\n]*\n", "", done.stdout
        )
        assert self.console in printed, "words(): the rerun printed otherwise"
        found = re.findall(
            r"^ *(-?\d+)  +(?:(-?\d+)  0t[-0+]{27}|<unmapped>)$", done.stdout, re.M
        )
        assert [int(a) for a, _ in found] == addresses, done.stdout[-500:]
        return [int(v) if v else None for _, v in found]

    @property
    def after_boot(self) -> str:
        return after_boot(self.console)

    def exits(self) -> list[tuple[int, int]]:
        """(process, exit code) from the kernel's messages, in order."""
        found = re.findall(r"process (\d+) exited with code (-?\d+)", self.console)
        return [(int(p), int(c)) for p, c in found]

    def code_of(self, pid: int) -> int:
        codes = [c for p, c in self.exits() if p == pid]
        assert len(codes) == 1, (pid, self.console)
        return codes[0]

    def ticks(self) -> int:
        m = re.search(r"after (\d+) timer interrupts", self.console)
        assert m, self.console
        return int(m.group(1))


def hotplug_options(plug: list[tuple[int, int]], unplug: list[tuple[int, int]]):
    """detrytus options adding harts, or asking them to go, at given
    times: each entry is (time, hart)."""
    options = []
    for flag, changes in (("--plug", plug), ("--unplug", unplug)):
        for at, hart in changes:
            options += [flag, f"{at}:{hart}"]
    return options


def input_options(text: str | None) -> list[str]:
    """--input with a file holding text, so that a debugger run reading
    memory afterwards gets the same input; none for None."""
    if text is None:
        return []
    path = _WORK / f"input{next(_names)}.txt"
    path.write_text(text)
    return ["--input", str(path)]


def debug_session(
    image: Image,
    script: str,
    harts: int | None = None,
    ram_pages: int | None = None,
    disk: tuple[Path, int] | None = None,
) -> str:
    """Run an image in the debugger under script's commands, and return
    what it printed: its replies and the program's output, in order.
    Unlike run, the console stays open until the script says eof, so
    `input` can type more while the program waits. The machine has the
    RAM image.ram_pages names unless ram_pages says otherwise."""
    harts = HARTS if harts is None else harts
    ram_pages = image.ram_pages if ram_pages is None else ram_pages
    path = _WORK / f"session{next(_names)}.txt"
    path.write_text(script)
    done = detrytus(
        "debug",
        str(image.path),
        "--ram-pages",
        str(ram_pages),
        "--harts",
        str(harts),
        *disk_options(disk),
        "-x",
        str(path),
        "--batch",
    )
    assert done.returncode == 0, done.stderr
    return done.stdout


def disk_options(disk: tuple[Path, int] | None) -> list[str]:
    """--disk FILE --disk-blocks N for a disk (file, blocks); none for None.
    The file is created if missing, and keeps what a run wrote."""
    if disk is None:
        return []
    path, blocks = disk
    return ["--disk", str(path), "--disk-blocks", str(blocks)]


def new_disk() -> Path:
    """A path for a disk file that does not exist yet."""
    return _WORK / f"disk{next(_names)}.img"


_BIN: dict[str, list[int]] = {}


_SH: list[list[int]] = []


def bin_sources() -> list[Path]:
    """The programs of bin/ and of sbin/ (the system's), each a directory
    with its main file, in the order make lists them (fs.program_sources)."""
    return [
        source for home in ("bin", "sbin") for source in fs.program_sources(ROOT / home)
    ]


def own_sources() -> list[Path]:
    """The programs the tests build themselves, beside them: sources of
    any kind directly in tests/ (bin_disk's `programs`)."""
    return sorted(
        p for p in (ROOT / "tests").iterdir() if p.suffix in fs.PROGRAM_SUFFIXES
    )


def heaviest_first(sources: list[Path]) -> list[Path]:
    """Sources in the order to build them on a pool: those with SSH's
    cryptography (tryst/tryssh), which take the longest, first."""
    return sorted(sources, key=lambda s: b"tryssh::" not in s.read_bytes())


# At most this many build processes, however many workers: each keeps a
# Rust directory of its own for good (some 280 MB when core and alloc were
# built for the target, core alone now) and runs a rustc that uses several
# threads itself, so more of them on a large machine cost disk and memory
# for little time.
PREBUILD_MAX_JOBS = 4


def _claim_slot(slots, cache: str) -> None:
    """Start of a pool process: take a number, and build in a directory of
    its own (rust_ir: builds that share one clean each other's IR away),
    kept between runs like a worker's, into the cache the run uses."""
    fs.CACHE = Path(cache)
    os.environ["TRYLOBITE_RUST_DIR"] = str(fs.rust_work_dir(f"build{slots.get()}"))


def prebuild(sources: list[Path], jobs: int) -> None:
    """Build each source into the program cache (built), on `jobs`
    processes, so that nothing builds one while a test is being timed, or
    two workers race to. A program that does not build raises its error."""
    sources = heaviest_first(sources)
    jobs = min(jobs, PREBUILD_MAX_JOBS)
    if jobs <= 1:
        for source in sources:
            built(source)
        return
    slots = multiprocessing.Queue()
    for slot in range(jobs):
        slots.put(slot)
    with ProcessPoolExecutor(
        jobs, initializer=_claim_slot, initargs=(slots, str(fs.CACHE))
    ) as pool:
        list(pool.map(built, sources))


def disk_path(source: Path) -> str:
    """Where a program's source goes on the disk, as tools/fs.py put has
    it: bin/NAME, or sbin/NAME for one of sbin/'s."""
    home = "sbin" if fs.program_dir(source).name == "sbin" else "bin"
    return f"{home}/{fs.program_name(source)}"


def shell_filesystem(blocks: int):
    """A new filesystem of `blocks` blocks holding only /bin/sh, the shell
    init starts (bin/sh/main.tst), for a shell test that wants its disk bare;
    and how many blocks /bin and the shell take past an empty one's."""
    from tools.fs import Filesystem

    if not _SH:
        _SH.append(_BIN.get("bin/sh") or built(ROOT / "bin" / "sh" / "main.tst"))
    made = Filesystem.new(blocks)
    free = len(made.free_blocks())
    made.mkdir("bin")
    made.write_trytes("bin/sh", _SH[0])
    return made, free - len(made.free_blocks())


_SYSTEM: dict[int, bytes] = {}


def _system_image(blocks: int) -> bytes:
    """A filesystem of `blocks` blocks holding /bin and /sbin with every
    program: each one is a transaction of the host tool (a process), some
    seventy for the whole set, so it is made once for each size a process
    asks for, and bin_disk starts from a copy of its bytes."""
    if blocks not in _SYSTEM:
        from tools.fs import Filesystem

        if not _BIN:
            for source in bin_sources():
                _BIN[disk_path(source)] = built(source)
        made = Filesystem.new(blocks)
        made.mkdir("bin")
        made.mkdir("sbin")
        for path, trytes in _BIN.items():
            made.write_trytes(path, trytes)
        _SYSTEM[blocks] = made.image.read_bytes()
    return _SYSTEM[blocks]


def enabled_services() -> list[str]:
    """The services the build enables, the Makefile's ENABLED: one place
    names them, for make and for the tests."""
    match = re.search(r"^ENABLED := (.*)$", (ROOT / "Makefile").read_text(), re.M)
    assert match, "no ENABLED in the Makefile"
    return match.group(1).split()


def repository_services() -> dict[str, str]:
    """The repository's /etc/svc.d as make makes it, name to text, for
    bin_disk(services=): the enabled ones of usr/share/svc, without their
    svc.disabled line (tools/fs.py enable_text)."""
    from tools.fs import enable_text

    share = ROOT / "usr" / "share" / "svc"
    return {n: enable_text((share / n).read_text()) for n in enabled_services()}


def bin_disk(
    blocks: int = 150,
    programs: tuple[Path, ...] = (),
    etc_init: str | None = None,
    users: bool = False,
    passwd: str = "",
    group: str = "",
    passwords: dict[str, str] | None = None,
    password_rounds: int = TEST_PASSWORD_ROUNDS,
    services: dict[str, str] | None = None,
    **texts: str,
) -> tuple[Path, int]:
    """A new disk holding a filesystem with every program of bin/ in /bin
    and of sbin/ in /sbin, as the shell expects, and these text files in
    /: (path, blocks). Each
    source in programs is built and goes in /bin too. etc_init, if given,
    is /etc/init, what init starts (tryst/init); without it init starts
    every server. users puts the repository's etc/passwd, etc/group and
    etc/shadow (mode 600) in /etc too, with the lines of passwd and group
    added to the first two and a hash of each user's password of
    passwords set in the third, at password_rounds. services, name to text,
    are /etc/svc.d's files, as make puts the repository's (tools/fs.py
    put_services), and bring the users too."""
    from tools.fs import Filesystem, put_services

    made = Filesystem(_system_image(blocks))
    for source in programs:
        made.write_trytes(f"bin/{source.stem}", built(source))
    for name, text in texts.items():
        made.write(name, text)
    users = users or bool(passwd or group or passwords or services)
    if etc_init is not None or users:
        made.mkdir("etc")
    if etc_init is not None:
        made.write("etc/init", etc_init)
    if users:
        from tools.fs import password_hash

        made.write("etc/passwd", (ROOT / "etc" / "passwd").read_text() + passwd)
        made.write("etc/group", (ROOT / "etc" / "group").read_text() + group)
        hashes = {
            n: password_hash(p, rounds=password_rounds)
            for n, p in (passwords or {}).items()
        }
        lines = []
        for line in (ROOT / "etc" / "shadow").read_text().splitlines():
            name = line.split(":")[0]
            lines.append(f"{name}:{hashes.pop(name)}:" if name in hashes else line)
        lines += [f"{n}:{h}:" for n, h in hashes.items()]
        made.write("etc/shadow", "".join(f"{x}\n" for x in lines))
        made.chmod("etc/shadow", 0o600)
    if services:
        put_services(made, services)
    path = new_disk()
    made.save(path)
    return path, blocks


# A build with checks: the Tryst's debug asserts and kernel/lock.s's order
# check (FSD_CHECKS, as conftest builds the kernel).
CHECKED = bool(os.environ.get("FSD_CHECKS"))
# How many times the steps a run may take there: each write to a process
# record asserts its lock (#234, B4c-3, proc.tst's may_write), and a call
# costs some three times a plain one's (measured 2026-12-28: 5,928 steps
# against 1,953, PERCALL). A limit is a hang's bound, not a cost's, so one
# factor serves every run; a test whose limit is its bound
# (test_wide_time.py's) asserts that bound itself.
CHECKED_STEPS = 3 if CHECKED else 1


def run_image(
    image: Image,
    ram_pages: int | None = None,
    max_steps: int = 10_000_000,  # the shell build boots in about 1,430,000
    harts: int | None = None,
    plug: list[tuple[int, int]] = (),
    unplug: list[tuple[int, int]] = (),
    input: str | None = None,
    disk: tuple[Path, int] | None = None,
    link: str | None = None,
    clock: int | None = None,
    console_size: tuple[int, int] | None = None,
    seed: int | None = None,
    options: tuple[str, ...] = (),
) -> Run:
    """Run an image; input, if given, is what the console has to read,
    disk, if given, is (file, blocks) for its block device, and link, if
    given, is the network device's link, as detrytus --net takes it;
    clock, if given, fixes the real-time clock to start that many seconds
    after 1970 (detrytus --clock), else it is the host's; console_size,
    if given, is the console's (rows, columns), else it is not known;
    seed, if given, makes the entropy source a repeatable stream (detrytus
    --seed), else it is the host's /dev/urandom; options are any other
    `detrytus run` options, such as --strict-fence-i. The machine has the
    RAM image.ram_pages names unless ram_pages says otherwise."""
    harts = HARTS if harts is None else harts
    ram_pages = image.ram_pages if ram_pages is None else ram_pages
    max_steps *= CHECKED_STEPS
    hotplug = hotplug_options(plug, unplug)
    inputs = input_options(input)
    disks = disk_options(disk)
    done = detrytus(
        "run",
        "--stats",
        "--ram-pages",
        str(ram_pages),
        "--max-steps",
        str(max_steps),
        "--harts",
        str(harts),
        *hotplug,
        *inputs,
        *disks,
        *(["--net", link] if link else []),
        *(["--clock", str(clock)] if clock is not None else []),
        *(["--console-size", "{}x{}".format(*console_size)] if console_size else []),
        *(["--seed", str(seed)] if seed is not None else []),
        *options,
        str(image.path),
    )
    code: int | None = None
    steps: int | None = None
    if done.returncode != STEP_LIMIT:
        # The full exit code is in the stats line; the status is only its
        # low byte.
        m = re.search(r"detrytus: (\d+) steps, exit (-?\d+)", done.stderr)
        assert m, done.stderr
        steps, code = int(m.group(1)), int(m.group(2))
    return Run(
        done.stdout, code, image, ram_pages, harts, steps, hotplug, inputs, disks
    )


def run(
    init: str,
    prog1: str = DONE,
    prog2: str = DONE,
    ram_pages: int | None = None,
    max_steps: int = 20_000_000,
    harts: int | None = None,
    plug: list[tuple[int, int]] = (),
    unplug: list[tuple[int, int]] = (),
    input: str | None = None,
    disk: tuple[Path, int] | None = None,
    files: bool = False,
    disk_server: bool = False,
    console: bool = False,
    pipes: bool = False,
    net: bool = False,
    ip: bool = False,
    link: str | None = None,
    clock: int | None = None,
) -> Run:
    image = build(
        init, prog1, prog2, RAM_PAGES, files, disk_server, console, pipes, net, ip
    )
    if ram_pages is None:
        ram_pages = build_ram_pages(image, files)
    return run_image(
        image, ram_pages, max_steps, harts, plug, unplug, input, disk, link, clock
    )
