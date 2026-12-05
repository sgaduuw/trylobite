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
    goes with it, after the program images (mm.rs, table_pages)."""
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
    """The file assembled, with the Rust IP server in the assembly one's
    place when rust_ipd() says so (a top such as shell.s includes it)."""
    if rust_ipd():
        source = path.read_text()
        if _IPD_INCLUDE in source:
            # On stdin, .include paths start from the working directory:
            # the root, where the tops are.
            return _assemble(["-"], stdin=with_ipd(source))
    return _assemble([str(path)])


# The Rust IP server's heap (user/rust/ipd): at startup its tables and
# the first connection's buffers, which hold IPD_HEAP_PAGES more than the
# assembly server's windows and data (measured with PI_PAGES: 19 pages
# against 11, less its image's second page and its stack page); and the
# buffers of each connection open at once past the first, two of four
# pages (tcp.rs, TBUF), of NTCP in all.
IPD_HEAP_PAGES = 6
IPD_CONNECTION_PAGES = 8
IPD_NTCP = 8


def ipd_pages(image: Image, connections: int = IPD_NTCP) -> int:
    """The pages of RAM run() gives the IP server in image past those of
    the assembly one: its image's pages past one, each twice (in the
    image and in its process), and for the Rust server the stack pages it
    maps at boot and its heap with the buffers of as many connections
    open at once, every one it can have unless a test says fewer. 0 for
    the assembly one."""
    pages = 2 * (image.symbols.get("IP_PAGES", 1) - 1)
    if "ip$ipd_main" in image.labels:
        pages += image.symbols["IP_STACK_PAGES"] + IPD_HEAP_PAGES
        pages += (connections - 1) * IPD_CONNECTION_PAGES
    return pages


def build_ram_pages(image: Image, files: bool) -> int:
    """The RAM run() gives a machine build() made: RAM_PAGES, and the
    pages the file server's image takes past one, each twice (in the
    image and in its process), and the stack pages it maps at boot when
    it runs; and what the IP server needs past the assembly one's
    (ipd_pages)."""
    pages = RAM_PAGES + 2 * (image.symbols.get("FS_PAGES", 1) - 1)
    if files:
        pages += image.symbols["FS_STACK_PAGES"]
    return pages + ipd_pages(image)


def assemble_with_ipd(path: Path, ipd: str) -> Image:
    """The file assembled with the assembly IP server ("asm") or, while
    it is ported, the Rust one ("rust"), whatever the environment says:
    for a module's image, built once for each server."""
    was = os.environ.pop("TRYLOBITE_IPD", None)
    try:
        if ipd == "rust":
            os.environ["TRYLOBITE_IPD"] = "rust"
        return assemble_file(path)
    finally:
        os.environ.pop("TRYLOBITE_IPD", None)
        if was is not None:
            os.environ["TRYLOBITE_IPD"] = was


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
    "disk": "user/diskd.s",
    "fs": "user/fsd.s",
    "console": "user/consd.s",
    "pipe": "user/piped.s",
    "net": "user/netd.s",
    "ip": "user/ipd.s",
}
# The servers whose image may take more than a page, and the symbol that
# says how many: the build starts the next program's section that many
# pages, less one, further on.
PAGES_SYMBOLS = {"fs": "FS_PAGES", "ip": "IP_PAGES"}

# While the IP server is ported to Rust, its wrapper user/ipd-rs.s stands
# next to the assembly server, and TRYLOBITE_IPD=rust builds it in that
# one's place: in build(), and in a top assemble_file reads (shell.s).
_IPD_INCLUDE = f'.include "{SERVERS["ip"]}"'
IPD_RUST = "user/ipd-rs.s"


def rust_ipd() -> bool:
    """Whether builds take the Rust IP server, asked at each build so that
    a test can set it."""
    return os.environ.get("TRYLOBITE_IPD") == "rust"


def server_source(name: str) -> str:
    """The file a build includes for server `name`."""
    return IPD_RUST if name == "ip" and rust_ipd() else SERVERS[name]


def with_ipd(source: str) -> str:
    """source with the IP server's include the one rust_ipd() chooses."""
    return source.replace(_IPD_INCLUDE, f'.include "{server_source("ip")}"')


def start(program: int) -> str:
    return f"""
        li    a0, SYS_SPAWN
        li    a1, {program}
        sys
"""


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
    disk_server, also the disk server (user/diskd.s), with files the
    file server (user/fsd.s) after it, and with console the console server
    (user/consd.s), with pipes the pipe server (user/piped.s), and with
    net the network server (user/netd.s), and with ip the IP server
    (server_source) after it, all of which init starts first. kernel is
    the file to include for the kernel: a test may give a changed copy of
    include/kernel.s (tests/test_ipc.py)."""
    init, prog1, prog2 = (
        one_page(find_servers(p, n), n) for n, p in enumerate((init, prog1, prog2))
    )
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
        .include "{server_source(name)}"
"""
        if name in PAGES_SYMBOLS:
            shift += f" + {PAGES_SYMBOLS[name]} - 1"
    init = "".join(start(k) for k in range(3, 3 + len(servers))) + init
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
        stopped: rk_page_init took pages for it and left their address,
        through the direct map, in procs_at."""
        k = self.image.symbols
        (at,) = self.words([self.image.labels["procs_at"] + k["KOFF"]])
        assert at is not None
        return at - k["DMAP"]

    def words(self, addresses: list[int]) -> list[int | None]:
        """Words of physical memory once the program has stopped, each
        centred on an address; None where nothing is mapped. The debugger
        runs the image to the same end and reads them with xp. It closes
        the console first, as run does, so getc ends at the end of the
        input rather than waiting for more."""
        # Running again would write the disk again: not the same run.
        assert not self.disk_options, "words() cannot rerun a run with a disk"
        script = _WORK / f"read{next(_names)}.txt"
        script.write_text("eof\ncontinue\n" + "".join(f"xp {a} 1\n" for a in addresses))
        done = detrytus(
            "debug",
            str(self.image.path),
            "--ram-pages",
            str(self.ram_pages),
            "--harts",
            str(self.harts),
            *self.hotplug,
            *self.input_options,
            "-x",
            str(script),
            "--batch",
        )
        assert done.returncode == 0, done.stderr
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
    """The programs of bin/ and of sbin/ (the system's), assembly, Trice
    (.tc) and Rust (.rs) alike, each directory's in name order, as ls
    lists them."""
    found = []
    for name in ("bin", "sbin"):
        d = ROOT / name
        found += sorted([*d.glob("*.s"), *d.glob("*.tc"), *d.glob("*.rs")])
    return found


def own_sources() -> list[Path]:
    """The programs the tests build themselves, beside them: assembly,
    Trice and Rust sources directly in tests/ (bin_disk's `programs`)."""
    d = ROOT / "tests"
    return sorted([*d.glob("*.s"), *d.glob("*.tc"), *d.glob("*.rs")])


def heaviest_first(sources: list[Path]) -> list[Path]:
    """Sources in the order to build them on a pool: those that use the
    crypto libraries, which take the longest, first."""
    return sorted(
        sources, key=lambda s: not fs.CRYPTO.intersection(fs.libraries_used(s))
    )


# At most this many build processes, however many workers: each keeps a
# Rust directory of its own for good (270 to 295 MB, core and alloc built
# for the target) and runs a rustc that uses several threads itself, so
# more of them on a large machine cost disk and memory for little time.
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
    """Where a program's source goes on the disk: bin/NAME, or sbin/NAME
    for one of sbin/'s."""
    return f"{'sbin' if source.parent.name == 'sbin' else 'bin'}/{source.stem}"


def shell_filesystem(blocks: int):
    """A new filesystem of `blocks` blocks holding only /bin/sh, the shell
    init starts (bin/sh.rs), for a shell test that wants its disk bare;
    and how many blocks /bin and the shell take past an empty one's."""
    from tools.fs import Filesystem

    if not _SH:
        _SH.append(_BIN.get("bin/sh") or built(ROOT / "bin" / "sh.rs"))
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
    is /etc/init, what init starts (user/init.s); without it init starts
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
) -> Run:
    """Run an image; input, if given, is what the console has to read,
    disk, if given, is (file, blocks) for its block device, and link, if
    given, is the network device's link, as detrytus --net takes it;
    clock, if given, fixes the real-time clock to start that many seconds
    after 1970 (detrytus --clock), else it is the host's; console_size,
    if given, is the console's (rows, columns), else it is not known;
    seed, if given, makes the entropy source a repeatable stream (detrytus
    --seed), else it is the host's /dev/urandom. The machine has the RAM
    image.ram_pages names unless ram_pages says otherwise."""
    harts = HARTS if harts is None else harts
    ram_pages = image.ram_pages if ram_pages is None else ram_pages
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
