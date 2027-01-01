#!/usr/bin/env python3
"""Build and read trylobite filesystem images (docs/filesystem.md).

    tools/fs.py new IMAGE BLOCKS [FILE ...] [--boot KERNEL]
                                              a new filesystem, with files,
                                              and a kernel to boot
    tools/fs.py boot IMAGE KERNEL             put in a kernel to boot, or
                                              replace it
    tools/fs.py ls IMAGE [PATH]               a directory's files and sizes
    tools/fs.py cat IMAGE PATH                a file's text, to stdout
    tools/fs.py put IMAGE FILE [PATH]         add a file, or replace it
    tools/fs.py mkdir IMAGE PATH              make a directory
    tools/fs.py chmod IMAGE MODE PATH         set a file's mode (octal)
    tools/fs.py services IMAGE DIR [NAME ...] put DIR's service files in
                                              /usr/share/svc, and each NAME
                                              of them enabled in /etc/svc.d
                                              (sbin/svcd)
    tools/fs.py www IMAGE DIR                 put DIR's files in /var/www,
                                              for sbin/httpd to serve
    tools/fs.py rm IMAGE PATH                 remove a file or empty directory
    tools/fs.py hash PASSWORD                 a password's hash, for
                                              /etc/shadow
    tools/fs.py check IMAGE                   check it all (fsck)
    tools/fs.py programs DIR ...              the main file of each program
                                              in DIR (bin, sbin), a line each

A file is text, each code point one tryte between 1 and 9,841, or a
program: `put` given an image assembled by `detrytus asm` (a .dti file)
stores it as a program file in /bin (in /sbin if its program's
directory is in one named sbin), where the shell finds it, and
given a .s file assembles it first, or a Trice .tc file builds it
first, linked with the .tc files it imports, or a Rust .rs file builds
it with cargo and `detrytus ll` (docs/rust.md), or a Tryst .tst file
with `detrytus tryst` (docs/tryst.md) (with $DETRYTUS, or
detrytus on the PATH). Paths start at the
root, with or without a leading slash.

A kernel to boot is a build such as shell.s, assembled here, or its
.dti image: its RAM pages, from page 1 to its last, go in consecutive
blocks, and block 0's boot record names them, so that detrytus' boot
ROM loads them and starts the firmware at FW_BOOT (`detrytus run --disk
IMAGE` with no program). The image is a detrytus disk
file, two bytes per tryte, so `detrytus run --disk IMAGE` attaches it.
The filesystem is crates/tryfs's, which tools/rust/tryfs, a host
tool built here with cargo (or $TRYFS), reads and writes.
The format's numbers are read from
include/layout.s, which the kernel and programs share.
"""

from __future__ import annotations

import argparse
import ast
import base64
import contextlib
import functools
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

try:
    from tools import toolchain
    from tools.build import BuildError, ensure_layout
except ImportError:  # run as a script: tools/ is on the path, not the repository
    import toolchain  # type: ignore[no-redef]
    from build import BuildError, ensure_layout  # type: ignore[no-redef]

LAYOUT = Path(__file__).resolve().parent.parent / "include" / "layout.s"


_OPS = {ast.Add: int.__add__, ast.Sub: int.__sub__, ast.Mult: int.__mul__}


def _value(node: ast.AST, names: dict[str, int]) -> int:
    """An expression of numbers, known names, + - * and parentheses."""
    match node:
        case ast.Constant(value=int(n)):
            return n
        case ast.Name(id=name) if name in names:
            return names[name]
        case ast.UnaryOp(op=ast.USub(), operand=x):
            return -_value(x, names)
        case ast.BinOp(left=a, op=op, right=b) if type(op) in _OPS:
            return _OPS[type(op)](_value(a, names), _value(b, names))
    raise ValueError


def _equates(path: Path) -> dict[str, int]:
    """Every `.equ NAME, EXPR` in a file that _value can work out."""
    values: dict[str, int] = {}
    for line in path.read_text().splitlines():
        m = re.match(r"\s*\.equ\s+(\w+)\s*,\s*([^#]+)", line)
        if not m:
            continue
        # One that needs a name from the build, such as NPROG, is not ours.
        with contextlib.suppress(SyntaxError, ValueError):
            expr = ast.parse(m.group(2).strip(), mode="eval").body
            values[m.group(1)] = _value(expr, values)
    return values


L = _equates(LAYOUT)
PAGE = L["PAGE"]
HALF = PAGE // 2  # 9841: the largest tryte, and a block's last offset
TRYTE_BYTES = 2
BLOCK_BYTES = PAGE * TRYTE_BYTES
DTI_MAGIC = b"DTI\x01"
# The programs that run as the file's owner, root (mode 4755): they
# read and write /etc/shadow for whoever runs them.
SETUID = ("/bin/passwd", "/bin/su")
# Password hashes, as bin/login checks them (trycrypto::password):
# PBKDF2-HMAC-SHA-256 written as passlib's pbkdf2_sha256.
PASSWORD_ROUNDS = 2000


class FsError(Exception):
    """The image is not a filesystem, or cannot do what was asked."""

    disk: Path | None = None  # the disk file Filesystem.load found damaged


# --- trytes and words ------------------------------------------------------------


def split_word(value: int) -> list[int]:
    """A word's three trytes, low first (detrytus isa.md 5.2)."""
    trytes = []
    for _ in range(3):
        low = (value + HALF) % PAGE - HALF
        trytes.append(low)
        value = (value - low) // PAGE
    if value:
        raise FsError(f"{value} does not fit in a word")
    return trytes


def join_word(trytes: list[int]) -> int:
    return trytes[0] + PAGE * (trytes[1] + PAGE * trytes[2])


WORD_MAX = (PAGE**3 - 1) // 2  # the largest word: three trytes


@dataclass
class Block:
    """One block's trytes, reached by offset from its centre."""

    trytes: list[int]

    @classmethod
    def blank(cls) -> Block:
        return cls([0] * PAGE)

    def tryte(self, offset: int) -> int:
        return self.trytes[offset + HALF]

    def set_tryte(self, offset: int, value: int) -> None:
        if not -HALF <= value <= HALF:
            raise FsError(f"{value} does not fit in a tryte")
        self.trytes[offset + HALF] = value

    def word(self, offset: int) -> int:
        assert offset % 3 == 0, "words are aligned"
        i = offset + HALF
        return join_word(self.trytes[i - 1 : i + 2])

    def set_word(self, offset: int, value: int) -> None:
        assert offset % 3 == 0, "words are aligned"
        i = offset + HALF
        self.trytes[i - 1 : i + 2] = split_word(value)


def superblock_sum(block: Block) -> int:
    """The sum a superblock's SB_SUM word holds, as crates/tryfs's
    sum.rs works it out: over words 0 to SB_WORDS - 1, SB_SUM taken as 0,
    s = s * FS_SUM_RADIX + w, wrapped into a word's range as a 27-trit
    register would. For a test that changes a superblock and keeps it
    sound."""
    total = 0
    for i in range(L["SB_WORDS"]):
        w = 0 if i == L["SB_SUM"] else block.word(L["BLOCK_W0"] + 3 * i)
        total = total * L["FS_SUM_RADIX"] + w
        if total > WORD_MAX:
            total -= 2 * WORD_MAX + 1
        elif total < -WORD_MAX:
            total += 2 * WORD_MAX + 1
    return total


# --- programs ---------------------------------------------------------------------


def dti_metadata(data: bytes) -> dict:
    """A detrytus image's (.dti) metadata: its symbols and labels, when
    the assembler wrote them."""
    if data[:4] != DTI_MAGIC:
        raise FsError("not a detrytus image")
    try:
        (meta_len,) = struct.unpack_from("<I", data, 4)
        meta = json.loads(data[8 : 8 + meta_len])
    except (struct.error, ValueError) as e:  # JSON and Unicode errors are ValueErrors
        raise FsError(f"not a detrytus image: its metadata: {e}") from e
    if not isinstance(meta, dict):
        raise FsError("not a detrytus image: its metadata is not an object")
    return meta


def read_dti(data: bytes) -> list[tuple[int, list[int]]]:
    """The segments of a detrytus image (.dti): each one's first address
    and its trytes. Five trits to a byte, least significant first, each
    byte sum((trit + 1) * 3^i); nine trits to a tryte."""
    if data[:4] != DTI_MAGIC:
        raise FsError("not a detrytus image")
    try:
        return _read_segments(data)
    except struct.error as e:
        raise FsError(f"not a detrytus image: it is cut short: {e}") from e


def _read_segments(data: bytes) -> list[tuple[int, list[int]]]:
    (meta_len,) = struct.unpack_from("<I", data, 4)
    pos = 8 + meta_len
    (count,) = struct.unpack_from("<I", data, pos)
    pos += 4
    segments = []
    for _ in range(count):
        start, n = struct.unpack_from("<qI", data, pos)
        pos += 12
        size = -(-9 * n // 5)
        trits = []
        for byte in data[pos : pos + size]:
            for _ in range(5):
                trits.append(byte % 3 - 1)
                byte //= 3
        pos += size
        trytes = [
            sum(t * 3**i for i, t in enumerate(trits[9 * k : 9 * k + 9]))
            for k in range(n)
        ]
        segments.append((start, trytes))
    return segments


def program_file(data: bytes) -> list[int]:
    """A program file's trytes, from an assembled image: EXEC_MAGIC, the
    image's size, then the image, from V_USER - 1 to its last tryte, with
    any gap between its segments zero. It must be assembled to load where
    it runs, from V_USER - 1 up to at most the top of the process's
    address space (USER_TOP), however many blocks that takes."""
    low, high = L["V_USER"] - 1, L["USER_TOP"]
    image: list[int] = []
    for start, trytes in read_dti(data):
        if not low <= start <= start + len(trytes) <= high:
            raise FsError(
                f"a program loads and runs from V_USER ({L['V_USER']}) up to "
                f"USER_TOP ({L['USER_TOP']}), but fills {start} to "
                f"{start + len(trytes) - 1}"
            )
        at = start - low
        image += [0] * (at + len(trytes) - len(image))
        image[at : at + len(trytes)] = trytes
    return split_word(L["EXEC_MAGIC"]) + split_word(len(image)) + image


def boot_image(data: bytes) -> list[Block]:
    """An assembled kernel's RAM pages, from page 1 to its last, as the
    blocks that hold them: what the boot ROM loads into pages 1 and up.
    Page 0 is the boot ROM's, so the image's own boot page stays out."""
    pages: dict[int, Block] = {}
    for start, trytes in read_dti(data):
        for address, tryte in enumerate(trytes, start):
            page = (address + HALF) // PAGE
            if page < 0:
                raise FsError(f"a kernel to boot fills device page {page}")
            if page > 0:
                block = pages.setdefault(page, Block.blank())
                block.trytes[address - page * PAGE + HALF] = tryte
    if not pages:
        raise FsError("a kernel to boot has nothing in RAM pages")
    return [pages.get(p, Block.blank()) for p in range(1, max(pages) + 1)]


def boot_entry(data: bytes) -> int:
    """Where an assembled kernel starts: its own FW_BOOT, which moves with
    its layout (NKCODE), so an image built with another layout boots
    where it was built to, not where these tools' layout says."""
    symbols = dti_metadata(data).get("symbols")
    entry = symbols.get("FW_BOOT") if isinstance(symbols, dict) else None
    if entry is None:
        raise FsError(
            "a kernel to boot names no FW_BOOT, its entry: assemble it "
            "from a build that includes include/layout.s, such as shell.s"
        )
    if not isinstance(entry, int) or isinstance(entry, bool):
        raise FsError(f"a kernel to boot names FW_BOOT {entry!r}, not an address")
    return entry


def is_program(trytes: list[int]) -> bool:
    return len(trytes) >= L["EXEC_HEAD"] and join_word(trytes[:3]) == L["EXEC_MAGIC"]


# --- the disk file -------------------------------------------------------------


def read_blocks(path: Path) -> list[Block]:
    """Every block of a disk file; a short last block is padded with zeros,
    as the emulator reads it."""
    data = path.read_bytes()
    data += bytes(-len(data) % BLOCK_BYTES)
    values = struct.unpack(f"<{len(data) // 2}h", data)
    return [Block(list(values[i : i + PAGE])) for i in range(0, len(values), PAGE)]


def write_blocks(path: Path, blocks: list[Block]) -> None:
    out = bytearray()
    for block in blocks:
        out += struct.pack(f"<{PAGE}h", *block.trytes)
    path.write_bytes(bytes(out))


# --- the filesystem --------------------------------------------------------------
#
# The format is crates/tryfs's, which its host tool, tools/rust/tryfs,
# does the work here with. The file server runs tryst/tryfs, its port to
# Tryst, which the carried tests and every test that reads back a disk
# the server wrote (Filesystem.load checks each) hold to the same format.

TRYFS_CRATE = Path(__file__).resolve().parent / "rust" / "tryfs"
_tryfs: list[str] = []

# The time every image is stamped with (#304), as TRYFS_TIME: 2026-01-01
# 00:00 UTC, where the benchmark's clock starts (benchmark.py's CLOCK).
# Stamped with the host's, the same tree built on another day made
# another image, and a boot did other work: a file stamped after the
# guest's clock never has its access time written (relatime), one
# stamped before has it written on its first read. The environment's
# TRYFS_TIME wins; set empty, the host's clock is used again.
BUILD_TIME = 1767225600


def tryfs_env() -> dict[str, str]:
    """The host tool's environment: TRYFS_TIME is BUILD_TIME unless set."""
    env = dict(os.environ)
    env.setdefault("TRYFS_TIME", str(BUILD_TIME))
    return env


def tryfs_binary() -> str:
    """The host tool: $TRYFS, or built with cargo (once a run; cargo
    rebuilds it only when its crate or tryfs changed)."""
    if not _tryfs:
        given = os.environ.get("TRYFS")
        if given:
            _tryfs.append(given)
        else:
            cargo = shutil.which("cargo")
            if cargo is None:
                raise FsError("no cargo to build tools/rust/tryfs with (or set TRYFS)")
            done = subprocess.run(
                [cargo, "build", "--release", "--quiet"],
                cwd=TRYFS_CRATE,
                capture_output=True,
                text=True,
            )
            if done.returncode:
                raise FsError(f"building tools/rust/tryfs: {done.stderr.strip()}")
            _tryfs.append(str(TRYFS_CRATE / "target" / "release" / "tryfs"))
    return _tryfs[0]


@dataclass
class Time:
    secs: int
    nanos: int


@dataclass
class Inode:
    """What stat says of a file or directory."""

    number: int
    type: int
    mode: int
    uid: int
    gid: int
    links: int
    size: int
    blocks: int  # data blocks it holds
    parent: int  # a directory's parent
    atime: Time
    mtime: Time
    ctime: Time
    btime: Time
    data: list[int]  # each file block's disk block, NO_BLOCK for a hole

    @classmethod
    def of(cls, j: dict) -> Inode:
        return cls(
            j["ino"],
            j["type"],
            j["mode"],
            j["uid"],
            j["gid"],
            j["links"],
            j["size"],
            j["blocks"],
            j["parent"],
            *(Time(*j[t]) for t in ("atime", "mtime", "ctime", "btime")),
            j.get("data", []),
        )

    @property
    def is_dir(self) -> bool:
        return self.type == L["T_DIR"]


def check_text(text: str, what: str) -> None:
    for c in text:
        if not 1 <= ord(c) <= HALF:
            raise FsError(f"{what}: code point {ord(c)} does not fit in a tryte")


def split_path(path: str) -> list[str]:
    """A path's names. It starts at the root whether or not it starts with
    a slash, since nothing has a current directory yet."""
    return [name for name in path.split("/") if name]


def _path(path: str) -> str:
    return "/" + "/".join(split_path(path))


def _trytes_bytes(trytes: list[int]) -> bytes:
    return struct.pack(f"<{len(trytes)}h", *trytes)


class Filesystem:
    """A filesystem image, held in a file of its own: change it, then save
    it. Each change is one transaction of the host tool."""

    def __init__(self, data: bytes):
        self._dir = tempfile.TemporaryDirectory(prefix="tryfs-")
        self.image = Path(self._dir.name) / "disk.img"
        self.image.write_bytes(data)

    def _run(self, *args: str, stdin: bytes | None = None) -> str:
        done = subprocess.run(
            [tryfs_binary(), args[0], str(self.image), *args[1:]],
            input=stdin,
            capture_output=True,
            env=tryfs_env(),
        )
        if done.returncode:
            message = done.stderr.decode(errors="replace").strip()
            raise FsError(message.removeprefix("tryfs: "))
        return done.stdout.decode()

    def _file(self, name: str, trytes: list[int]) -> str:
        file = Path(self._dir.name) / name
        file.write_bytes(_trytes_bytes(trytes))
        return str(file)

    @classmethod
    def new(cls, count: int, disk_blocks: int | None = None) -> Filesystem:
        """A new filesystem of count blocks, on a disk of disk_blocks."""
        made = cls(b"")
        done = subprocess.run(
            [
                tryfs_binary(),
                "new",
                str(made.image),
                str(count),
                str(disk_blocks or count),
            ],
            capture_output=True,
            env=tryfs_env(),
            text=True,
        )
        if done.returncode:
            raise FsError(done.stderr.strip().removeprefix("tryfs: "))
        return made

    @classmethod
    def load(cls, path: Path) -> Filesystem:
        """A disk's filesystem, checked first."""
        made = cls(Path(path).read_bytes())
        try:
            made.check()
        except FsError as e:
            e.disk = Path(path)  # which disk, for tests/conftest.py to keep
            raise
        return made

    def save(self, path: Path) -> None:
        Path(path).write_bytes(self.image.read_bytes())

    def raw(self) -> list[Block]:
        """The disk's blocks, as they are."""
        return read_blocks(self.image)

    def set_raw(self, blocks: list[Block]) -> None:
        """Replace the disk's blocks (to damage it, in a test)."""
        write_blocks(self.image, blocks)

    def check(self) -> None:
        """Check it all (fsck): FsError says what is wrong."""
        self._run("check")

    def info(self) -> dict:
        """The superblocks and the blocks, as the host tool's mount found
        them: "supers", each superblock's {"state": "good", "damaged",
        "missing" or "tree damaged", "seq": its commit, or None}; "super",
        the block mounted; "free", the blocks from FS_SUPERS that the
        mounted tree and boot record do not use (held ones included);
        "held", those the older superblock's tree or boot record alone
        still needs, free after the next commit; "reserve", how many free
        blocks only a change that frees space may take; "boot",
        the boot record's [first, count] or None; and "blocks", "disk_blocks",
        "inodes", "next_ino", "root" and "seq" of the mounted one."""
        return json.loads(self._run("info"))

    @property
    def count(self) -> int:
        return self.info()["blocks"]

    def free_blocks(self) -> list[int]:
        return self.info()["free"]

    # --- the kernel to boot

    def boot_blocks(self) -> range:
        """The blocks block 0's boot record names, if it has one."""
        boot = self.info()["boot"]
        return range(boot[0], boot[0] + boot[1]) if boot else range(0)

    def set_boot(self, image: list[Block], entry: int) -> None:
        """Put a kernel's pages (boot_image) in the first run of free
        blocks that holds them, freeing the one there was, and point the
        boot record at them and at its entry (boot_entry), which must be
        in them: the boot ROM loads block i into page 1 + i (BOOT_PAGE),
        and page p spans p * PAGE - HALF to p * PAGE + HALF."""
        low, high = PAGE - HALF, len(image) * PAGE + HALF
        if not low <= entry <= high:
            raise FsError(
                f"a kernel to boot starts at {entry}, outside the pages it "
                f"loads ({low} to {high})"
            )
        trytes = [t for block in image for t in block.trytes]
        self._run("boot", self._file("boot", trytes), "1", str(entry))

    # --- what is there

    def stat(self, path: str) -> Inode:
        return Inode.of(json.loads(self._run("stat", _path(path))))

    def inode(self, number: int) -> Inode:
        return Inode.of(json.loads(self._run("istat", str(number))))

    def lookup(self, path: str) -> int | None:
        """The inode a path names, or None."""
        try:
            return self.stat(path).number
        except FsError as e:
            if f"({L['E_NOENT']})" in str(e) or f"({L['E_NOTDIR']})" in str(e):
                return None
            raise

    def is_dir(self, path: str) -> bool:
        try:
            return self.stat(path).is_dir
        except FsError:
            return False

    def listdir(self, path: str = "/") -> list[tuple[str, Inode]]:
        """Each entry of a directory but . and .., in order, with its inode."""
        out = self._run("ls", _path(path))
        found = []
        for line in out.splitlines():
            j = json.loads(line)
            found.append((j["name"], Inode.of(j)))
        return found

    def read_trytes(self, path: str) -> list[int]:
        done = subprocess.run(
            [tryfs_binary(), "get", str(self.image), _path(path), "-"],
            capture_output=True,
            env=tryfs_env(),
        )
        if done.returncode:
            raise FsError(done.stderr.decode().strip().removeprefix("tryfs: "))
        data = done.stdout
        return list(struct.unpack(f"<{len(data) // 2}h", data))

    def read(self, path: str) -> str:
        trytes = self.read_trytes(path)
        if is_program(trytes):
            raise FsError(f"{path} is a program, not text")
        return "".join(chr(c) for c in trytes)

    # --- changes

    def batch(self, commands: list[tuple[str, ...]]) -> None:
        """Run host tool commands, each its fields without the image, in
        one process: each still a transaction of its own, but the image is
        read and written once, for a test that makes thousands."""
        lines = "".join("\t".join(fields) + "\n" for fields in commands)
        self._run("batch", stdin=lines.encode())

    def mkdir(self, path: str) -> int:
        self._run("mkdir", _path(path))
        return self.stat(path).number

    def write(self, path: str, text: str) -> None:
        """Make a text file, or replace one at the same path."""
        check_text(text, path)
        self.write_trytes(path, [ord(c) for c in text])

    def write_bytes(self, path: str, data: bytes) -> None:
        """Make a file of bytes, a tryte each (0 to 255), or replace one at
        the same path. write_trytes would build a list of an int a byte,
        and struct.pack takes them as arguments: not for 150 MiB."""
        wide = bytearray(2 * len(data))
        wide[0::2] = data  # each tryte a little-endian 16-bit word
        file = Path(self._dir.name) / "put"
        file.write_bytes(wide)
        self._run("put", _path(path), str(file))
        self._setuid(path)

    def _setuid(self, path: str) -> None:
        """A program of SETUID is made setuid."""
        if _path(path) in SETUID:
            self.chmod(path, L["MODE_PROGRAM"] | L["MODE_SETUID"])

    def write_trytes(self, path: str, trytes: list[int]) -> None:
        """Make a file of any trytes, or replace one at the same path.
        A program of SETUID is made setuid."""
        self._run("put", _path(path), self._file("put", trytes))
        self._setuid(path)

    def remove(self, path: str) -> None:
        """Remove a file, or a directory with nothing in it."""
        self._run("rmdir" if self.is_dir(path) else "rm", _path(path))

    def rename(self, old: str, new: str) -> None:
        self._run("mv", _path(old), _path(new))

    def chmod(self, path: str, mode: int) -> None:
        self._run("chmod", _path(path), str(mode))

    def chown(self, path: str, uid: int, gid: int) -> None:
        self._run("chown", _path(path), str(uid), str(gid))

    def utimes(self, path: str, atime: int, mtime: int) -> None:
        self._run("utimes", _path(path), str(atime), str(mtime))

    def set_extent_len(self, path: str, length: int) -> None:
        """Give a file's first extent a length its blocks do not have, any
        word, with every sum sound: damage a test needs, which no sum
        catches."""
        self._run("extent-len", _path(path), str(length))

    def set_size(self, path: str, size: int) -> None:
        """Give a file a size its data does not have, any word, with every
        sum sound: damage a test needs, which no sum catches."""
        self._run("size", _path(path), str(size))

    def add_short_key(self, ino: int) -> None:
        """Put in a record of an inode whose key is too short for its
        kind, with every sum sound: damage a test needs, which no sum
        catches."""
        self._run("short-key", str(ino))


# --- the command line --------------------------------------------------------------


_IMPORT = re.compile(r'^\s*import\s+"([^"]+\.tc)"\s*;', re.MULTILINE)


def libraries(source: Path) -> list[Path]:
    """The Trice files a .tc file imports, and theirs, in the order they
    are first imported: what its program is linked with."""
    found: list[Path] = []
    pending = [source]
    while pending:
        file = pending.pop(0)
        for name in _IMPORT.findall(file.read_text()):
            library = (file.parent / name).resolve()
            if library != source.resolve() and library not in found:
                found.append(library)
                pending.append(library)
    return found


ROOT = Path(__file__).resolve().parent.parent
RUST_TARGET = "riscv32imac-unknown-none-elf"
# The crates are named through `root`, a link to ROOT in each cargo project
# (toolchain.link_root): cargo hashes a path dependency outside the project
# by its absolute path, which would make a build differ with the checkout.
TRYSTD = "root/crates/trystd"  # the system library, a crate
# Libraries a program may use besides trystd, each added to its project
# only when its source names it (`trynum::`), so a tool that does not
# pays nothing to build them: the dependency line for each.
# The crates.io dependencies, all trycrypto's, are locked in CRATES_LOCK,
# which every program project that uses it starts from.
LIBRARIES = {
    "trycrypto": 'path = "root/crates/trycrypto"',
    "trynum": 'path = "root/crates/trynum"',
}
CRATES_LOCK = ROOT / "crates" / "trycrypto" / "Cargo.lock"
_CARGO_TOML = """\
[package]
name = "{name}"
version = "0.1.0"
edition = "2024"

[lib]
path = "{source}"
crate-type = ["staticlib"]

[dependencies]
trystd = {{ path = "{trystd}" }}
{libraries}
[profile.release]
opt-level = "s"
panic = "abort"
codegen-units = 1
{profiles}"""


# The curve arithmetic built for size: at "s", LLVM unrolls the 32-bit
# limb products of curve25519-dalek's scalar multiplication into 24,000
# trytes.
_CRYPTO_PROFILES = """
[profile.release.package."*"]
opt-level = "z"
"""


def rust_work_dir(slot: str = "") -> Path:
    """Where this checkout builds Rust programs (toolchain.work_dir)."""
    return toolchain.work_dir("rust", slot, ROOT)


def rust_dir() -> Path:
    """The Rust work directory: $TRYLOBITE_RUST_DIR, which the tests set
    to a slot's, or the checkout's own."""
    given = os.environ.get("TRYLOBITE_RUST_DIR")
    return Path(given) if given else rust_work_dir()


def rust_lock():
    """toolchain.locked for the Rust work directory."""
    return toolchain.locked(rust_dir())


def rust_ir(source: Path) -> list[Path]:
    """The LLVM IR rustc writes for a Rust program and for core, built
    from source with it (detrytus docs/rust.md): the program's module
    first. Builds share a target directory, so core is built once."""
    cargo = shutil.which("cargo")
    if cargo is None:
        raise FsError("no cargo to build Rust with")
    work = rust_dir()
    name = re.sub(r"\W", "_", program_name(source)).lower()
    project = work / name
    project.mkdir(parents=True, exist_ok=True)
    toolchain.link_root(project)
    used = libraries_used(source)
    crypto = "trycrypto" in used
    (project / "Cargo.toml").write_text(
        _CARGO_TOML.format(
            name=name,
            source=source.resolve(),
            trystd=TRYSTD,
            libraries="".join(f"{n} = {{ {LIBRARIES[n]} }}\n" for n in used),
            profiles=_CRYPTO_PROFILES if crypto else "",
        )
    )
    # The locked versions: cargo keeps every entry of the lock that the
    # project needs and only adds the project itself, so a program is
    # built from exactly the crates the repository names, checksums and
    # all.
    lock = project / "Cargo.lock"
    if crypto:
        lock.write_bytes(CRATES_LOCK.read_bytes())
    else:
        lock.unlink(missing_ok=True)
    # The pinned toolchain: rustup reads the copy here (tools/toolchain.py).
    (project / "rust-toolchain.toml").write_text(toolchain.TOOLCHAIN_FILE.read_text())
    env, target = toolchain.cargo_env(project, work / "target")
    # Where cargo leaves the IR moved in 1.100 (deps/ before, build/<crate>/
    # <hash>/out/ since), so look under the whole release directory.
    release = target / RUST_TARGET / "release"
    target_args = ["--release", "--target", RUST_TARGET]
    # Cleaned first, so its IR is written afresh: a build cargo thinks is
    # up to date writes none.
    clean = ["clean", "--quiet", "-p", name]
    build = ["build", "--quiet", "-Zbuild-std=core,alloc", "--message-format=json"]
    started = time.time() - 1  # file times may be coarse
    for command in (clean, build):
        done = subprocess.run(
            [cargo, *command, *target_args],
            cwd=project,
            env=env,
            capture_output=True,
            text=True,
        )
        if done.returncode != 0:
            raise FsError(done.stderr.strip())
    hashes = toolchain.crate_hashes(done.stdout)

    def ir(crate: str) -> Path | None:
        return toolchain.find_ir(release, crate, hashes, started)

    program, core = ir(name), ir("core")
    if program is None or core is None:
        found = ", ".join(sorted(p.name for p in release.rglob("*.ll"))) or "none"
        raise FsError(f"cargo left no LLVM IR for {source} (in {release}: {found})")
    # The program first, then core, alloc, trystd and, for a program
    # using a library, every crate it brought in that left IR for the
    # target (proc macros and build scripts run on the host and leave
    # none). Not compiler_builtins, which build-std makes: the runtime in
    # lib/rust-start.s and detrytus' own helpers stand in for it.
    skip = {name, "core", "alloc", "trystd", "compiler_builtins"}
    rest = ["alloc", "trystd", *sorted(set(hashes) - skip)]
    return [program, core, *filter(None, (ir(c) for c in rest))]


# What a program is written in, by its file's suffix. Where a directory
# has more than one main file, the first of these is the program: Tryst
# before the Rust it is being ported from.
PROGRAM_SUFFIXES = (".tst", ".rs", ".tc", ".s")


def program_sources(home: Path) -> list[Path]:
    """The main file of each program directory of `home` (bin/, sbin/), in
    the order of their paths as text. The one place that says so: make
    asks through `programs`, the tests through kernel.bin_sources."""
    found = []
    for directory in home.iterdir():
        mains = (directory / f"main{suffix}" for suffix in PROGRAM_SUFFIXES)
        found += [main for main in mains if main.is_file()][:1]
    return sorted(found, key=str)


def program_name(source: Path) -> str:
    """A program's name on the disk: its directory's for a main file
    (bin/ls/main.tst is ls), else its file's without the suffix (a test's
    own program, tests/NAME.rs)."""
    return source.parent.name if source.stem == "main" else source.stem


def program_dir(source: Path) -> Path:
    """The directory a program is one of: bin/ for bin/ls/main.tst, whose
    own directory holds it and its modules, tests/ for tests/NAME.rs."""
    return source.parent.parent if source.stem == "main" else source.parent


def program_parts(source: Path) -> Path:
    """Where a program's modules are: its own directory for a main file
    (bin/sh/), the directory named like the file beside it for any other
    (tests/NAME/ for tests/NAME.rs)."""
    return source.parent if source.stem == "main" else source.with_suffix("")


def libraries_used(source: Path) -> list[str]:
    """The LIBRARIES a program names, in the file itself or in its
    modules (program_parts)."""
    files = [source, *sorted(program_parts(source).glob("**/*.rs"))]
    text = "".join(f.read_text() for f in files if f.is_file())
    return [n for n in LIBRARIES if re.search(rf"\b{n}::", text)]


def layout_module(values: dict[str, int]) -> str:
    """include/layout.s's numbers as a Tryst module, one constant a name,
    in the file's order. A number past a word (a count of ticks) is a
    DWord, which holds it."""
    lines = ["// Written by tools/fs.py (layout_module) from include/layout.s.\n"]
    for name, value in values.items():
        ty = "Word" if abs(value) <= WORD_MAX else "DWord"
        lines.append(f"pub const {name}: {ty} = {value};\n")
    return "".join(lines)


# The start of every symbol a Tryst program defines: lib/tryst-start.s
# calls its `run` as prog$run.
TRYST_PREFIX = "prog"
TRYST_LIBRARY = ROOT / "tryst" / "trystd" / "lib.tst"
TRYST_OCTETS = ROOT / "tryst" / "octets" / "lib.tst"  # what trystd's net reads
TRYST_TRYFS = ROOT / "tryst" / "tryfs" / "lib.tst"  # the filesystem, sbin/fsck's
TRYST_TRYSSH = ROOT / "tryst" / "tryssh" / "lib.tst"  # the SSH protocol
DETRYTUS_SOURCE = ROOT / "tools" / "detrytus-source"  # has tryst/asm, bin/asm's
# What a Tryst program's compiled code calls of its host only if it has a
# heap, prints with the print forms, makes a system call that gives more
# than a0, takes calls, catches a signal or starts a thread, and the file of
# lib/ that has it.
TRYST_CALLS = {
    "tryst_brk": "tryst-brk.s",
    "tryst_write": "tryst-write.s",
    "tst_sys2": "tryst-sys2.s",
    "tst_receive": "tryst-receive.s",
    "tst_catch": "tryst-catch.s",
    "tst_end_input": "tryst-end-input.s",
    "tst_notice": "tryst-notice.s",
    "tst_thread": "tryst-thread.s",
}
# The Rust it may call, translated for a program that calls one of its
# `extern "C"` functions. Cryptography only, of which there is to be none of
# our own.
TRYST_RUST = ROOT / "lib" / "tryst-crypto.rs"


def tryst_rust(binary: str, names: list[str], out: Path) -> None:
    """Translate what the functions `names` of TRYST_RUST reach."""
    roots = [word for name in names for word in ("--root", name)]
    with rust_lock():
        command = [binary, "ll", "--no-binary-float", *roots]
        command += [*map(str, rust_ir(TRYST_RUST)), "-o", str(out)]
        done = subprocess.run(command, capture_output=True, text=True)
    if done.returncode != 0:
        raise FsError(done.stderr.strip())


def tryst_host(binary: str, source: Path, work: Path) -> Path:
    """Compile a Tryst program in `work` and write the assembly file that
    makes a whole program of it: the layout, the start code, then the
    program, as `detrytus tryst --section` wrote it (detrytus
    docs/tryst.md, section 28), and the TRYST_CALLS and TRYST_RUST it
    calls."""
    layout = work / "layout.tst"
    layout.write_text(layout_module(L))
    body = work / "body.s"
    command = [binary, "tryst", str(source)]
    command += ["--crate", f"layout={layout}", "--crate", f"trystd={TRYST_LIBRARY}"]
    command += ["--crate", f"octets={TRYST_OCTETS}"]
    modules = [source, *program_parts(source).glob("**/*.tst")]
    text = "".join(f.read_text() for f in modules)
    if re.search(r"\btryssh::", text):
        command += ["--crate", f"tryssh={TRYST_TRYSSH}"]
    if re.search(r"\btryfs::", text):
        try:
            ensure_layout(ROOT)
        except BuildError as e:
            raise FsError(str(e)) from e
        command += ["--crate", f"tryfs={TRYST_TRYFS}"]
    if re.search(r"\basm::", text):
        done = subprocess.run([DETRYTUS_SOURCE], capture_output=True, text=True)
        if done.returncode != 0:
            raise FsError(done.stderr.strip())
        command += ["--crate", f"asm={done.stdout.strip()}/tryst/asm/lib.tst"]
    command += ["--section", TRYST_PREFIX, "-S", "-o", str(body)]
    done = subprocess.run(command, capture_output=True, text=True)
    if done.returncode != 0:
        raise FsError(done.stderr.strip())
    host = work / "host.s"
    calls = set(re.findall(r"\w+", body.read_text()))
    asked = [ROOT / "lib" / f for name, f in TRYST_CALLS.items() if name in calls]
    exports = re.findall(r'extern "C" fn (\w+)', TRYST_RUST.read_text())
    if names := [name for name in exports if name in calls]:
        rust = work / "rust.s"
        tryst_rust(binary, names, rust)
        asked += [ROOT / "lib" / "tryst-rust.s", rust]
    parts = (LAYOUT, ROOT / "lib" / "tryst-start.s", *asked, body)
    host.write_text("".join(f'        .include "{part}"\n' for part in parts))
    return host


def assemble(source: Path) -> bytes:
    """The image detrytus makes of a program's source: `detrytus asm` for
    assembly, `detrytus ll` of rustc's IR for Rust (.rs), `detrytus
    tryst` and then `asm` for Tryst (.tst, tryst_host), and for Trice
    (.tc) `detrytus link` of the program with the Trice files it imports,
    each compiled on its own (detrytus docs/linker.md), so the program
    carries only the library functions it calls."""
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise FsError("no detrytus command to assemble with: set DETRYTUS")
    with tempfile.TemporaryDirectory() as work, contextlib.ExitStack() as locks:
        out = Path(work) / "program.dti"
        if source.suffix == ".tc":
            # The program first: it imports lib/start.s, which places it.
            command = ["link", str(source), *map(str, libraries(source))]
        elif source.suffix == ".rs":
            locks.enter_context(rust_lock())
            includes = [LAYOUT, ROOT / "lib" / "rust-start.s"]
            # Floats are the machine's own (trynum::Float): nothing maps
            # the binary coprocessor, so code that would use it, from
            # core as much as from the program, must not build
            # (docs/rust-subset.md, float).
            command = ["ll", "--no-binary-float", *map(str, rust_ir(source))]
            for include in includes:
                command += ["--include", str(include)]
        elif source.suffix == ".tst":
            command = ["asm", str(tryst_host(binary, source, Path(work)))]
        else:
            command = ["asm", str(source)]
        done = subprocess.run(
            [binary, *command, "-o", str(out)],
            capture_output=True,
            text=True,
        )
        if done.returncode != 0:
            raise FsError(done.stderr.strip())
        return out.read_bytes()


# Built programs, kept between runs: $TRYLOBITE_CACHE, or ~/.cache/trylobite.
CACHE = Path(os.environ.get("TRYLOBITE_CACHE") or Path.home() / ".cache" / "trylobite")

# What a program of bin/ is built from besides its own source (and its
# directory of parts, as bin/sh/): change any of these and every program
# is built again.
_BUILD_INPUTS = (
    "lib",
    "crates",
    "include",
    "tryst/octets",
    "tryst/tryfs",
    "tryst/tryssh",
    "tryst/trystd",
    "tools/fs.py",
    "tools/toolchain.py",
)
_BUILD_FILES = ("rust-toolchain.toml", "detrytus.rev")


@functools.cache
def _detrytus_digest() -> bytes:
    """A digest of the detrytus binary itself. Two installs of the same
    commit may differ in it, and then build every program again."""
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    return hashlib.sha256(Path(binary).read_bytes()).digest() if binary else b""


def generated(file: Path) -> bool:
    """Whether make, tools/layout-tst or a crate's own cargo test wrote a
    file beside the sources, which no program is built from."""
    if file.name == "Cargo.lock":
        return file != CRATES_LOCK
    return file.suffix in (".dti", ".tmp") or file.name in ("layout.tst", "escape-tst")


def build_key(source: Path) -> str:
    """A digest of everything source's program is built from, and of the
    detrytus that builds it."""
    source = source.resolve()
    digest = hashlib.sha256()
    parts = program_parts(source)
    found = sorted(parts.rglob("*")) if parts.is_dir() else []
    files = [source, *(f for f in found if f != source)]
    for name in _BUILD_INPUTS:
        path = ROOT / name
        files += sorted(path.rglob("*")) if path.is_dir() else [path]
    files = [f for f in files if not generated(f)]
    files += [ROOT / name for name in _BUILD_FILES]
    for file in files:
        if file.is_file() and "target" not in file.relative_to(ROOT).parts:
            digest.update(str(file.relative_to(ROOT)).encode() + b"\0")
            digest.update(file.read_bytes())
    digest.update(_detrytus_digest())
    return digest.hexdigest()[:24]


def built(source: Path) -> list[int]:
    """The program file of a program's source, from the cache when nothing
    it is built from has changed since, else built and kept there. Only
    for a source under the repository, whose inputs the key covers: bin/,
    sbin/, and the tests' own programs."""
    key = build_key(source)
    kept = CACHE / "programs" / f"{program_name(source)}-{key}.json"
    try:
        return json.loads(kept.read_text())
    except (OSError, ValueError):
        pass
    trytes = program_file(assemble(source))
    if build_key(source) != key:
        return trytes  # an input changed during the build: it is no key's program
    kept.parent.mkdir(parents=True, exist_ok=True)
    partial = kept.with_suffix(f".{os.getpid()}.tmp")
    partial.write_text(json.dumps(trytes))
    partial.replace(kept)  # whole or not at all, for other workers
    return trytes


def _ab64(data: bytes) -> str:
    return base64.b64encode(data).decode().rstrip("=").replace("+", ".")


def password_hash(
    password: str, salt: bytes | None = None, rounds: int = PASSWORD_ROUNDS
) -> str:
    """A password's hash for /etc/shadow, as passwd makes it:
    `$pbkdf2-sha256$ROUNDS$SALT$HASH`, with a random salt if none."""
    salt = os.urandom(16) if salt is None else salt
    key = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, rounds)
    return f"$pbkdf2-sha256${rounds}${_ab64(salt)}${_ab64(key)}"


def kernel(file: Path) -> bytes:
    """A kernel to boot, as an image: a .dti file, or a build such as
    shell.s assembled."""
    return assemble(file) if file.suffix == ".s" else file.read_bytes()


def put(fs: Filesystem, file: Path, path: str | None = None) -> str:
    """Add a host file: an assembled image, or a .s, .tc, .rs or .tst file built
    here, as a program, anything else as text. A program is named after its
    file without .dti or its PROGRAM_SUFFIXES one (its directory's for a main file,
    program_name) and goes in /bin, made if missing, or in /sbin if its
    program_dir is named sbin (the system's programs: sbin/ in the
    repository); text keeps its file's name and goes
    in /. A path puts it there instead, or in that directory if one is
    there. Returns where it went."""
    source = file.suffix in PROGRAM_SUFFIXES
    trytes: list[int] | None = None
    if source and program_dir(file.resolve()) in (ROOT / "bin", ROOT / "sbin"):
        trytes = built(file)  # the repository's own: kept, as the tests keep them
        data = b""
    else:
        data = assemble(file) if source else file.read_bytes()
    program = trytes is not None or data[:4] == DTI_MAGIC
    name = program_name(file) if program else file.name
    if path is None:
        home = "sbin" if program_dir(file.resolve()).name == "sbin" else "bin"
        if program and fs.lookup(home) is None:
            fs.mkdir(home)
        path = f"/{home}/{name}" if program else f"/{name}"
    elif fs.is_dir(path):
        path = f"{path.rstrip('/')}/{name}"
    if program:
        fs.write_trytes(path, program_file(data) if trytes is None else trytes)
    else:
        fs.write(path, data.decode())
    return path


def text_lines(text: str) -> list[str]:
    """Lines as Rust's str::lines makes them, which trystd and sbin/svcd
    read with: split at \n only, a \r before it dropped, no empty last
    line. Python's splitlines also splits at \v, \f and other separators,
    and so would read a file otherwise than the machine does."""
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [line.removesuffix("\r") for line in lines]


def _id(field: str) -> int | None:
    """An id as Rust's u32::from_str reads one: an optional +, then digits
    only, below 2^32. Python's int also takes spaces, _ and -."""
    if not re.fullmatch(r"\+?[0-9]+", field) or int(field) >= 2**32:
        return None
    return int(field)


def service_settings(text: str) -> tuple[str | None, bool]:
    """What a service file's text says of its svc.user (None when it
    gives none) and svc.disabled, the last of each, as trystd's service
    module reads them. A line it refuses is not judged here: svcd leaves
    that service out, so no disk is made to hold one."""
    user, disabled = None, False
    for line in text_lines(text):
        if not line or line.startswith("#"):
            continue
        key, eq, value = line.partition("=")
        if eq and key == "svc.user":
            user = value
        elif eq and key == "svc.disabled":
            disabled = value == "1"
    return user, disabled


def service_group(fs: Filesystem, name: str, text: str) -> int:
    """The group of service `name`'s user, as sbin/svcd finds it: the last
    svc.user of its text, or _NAME, then the first line of the image's own
    /etc/passwd with that name and ids that read, by trystd::users' rules
    (comments and empty lines left out, fields split at :, at least four)."""
    user = service_settings(text)[0]
    if user is None:
        user = f"_{name}"
    for line in text_lines(fs.read("etc/passwd")):
        if not line or line.startswith("#"):
            continue
        fields = line.split(":")[:7]
        if len(fields) < 4 or fields[0] != user:
            continue
        uid, gid = _id(fields[2]), _id(fields[3])
        if uid is not None and gid is not None:
            return gid
    raise FsError(f"service {name}: no user {user} in /etc/passwd")


def put_services(fs: Filesystem, services: dict[str, str]) -> None:
    """Put each service file in /etc/svc.d as sbin/svcd accepts one: root's,
    in its user's group, mode 640. The image's /etc/passwd must be in."""
    for path in ("etc", "etc/svc.d"):
        if fs.lookup(path) is None:
            fs.mkdir(path)
    for name, text in services.items():
        path = f"etc/svc.d/{name}"
        fs.write(path, text)
        fs.chown(path, L["ROOT_UID"], service_group(fs, name, text))
        fs.chmod(path, 0o640)


def enable_text(text: str) -> str:
    """A shipped service's text as `svctl enable` leaves it: every line
    that starts svc.disabled= gone, the rest byte for byte (comments and
    the trailing newline too). Both do this one thing, and a test checks
    they agree."""
    lines = re.findall(r"[^\n]*\n|[^\n]+", text)
    return "".join(x for x in lines if not x.startswith("svc.disabled="))


def put_shipped(fs: Filesystem, share: dict[str, str], enabled: list[str]) -> None:
    """Put every service of `share` in /usr/share/svc (root's, mode 644),
    then each name of `enabled` in /etc/svc.d without its svc.disabled
    line, as put_services does. A shipped file is off, so that a disk
    runs nothing a person did not enable."""
    for path in ("usr", "usr/share", "usr/share/svc"):
        if fs.lookup(path) is None:
            fs.mkdir(path)
    for name, text in share.items():
        path = f"usr/share/svc/{name}"
        fs.write(path, text)
        fs.chown(path, L["ROOT_UID"], 0)
        fs.chmod(path, 0o644)
    missing = [n for n in enabled if n not in share]
    if missing:
        raise FsError(f"no shipped service {missing[0]} to enable")
    put_services(fs, {n: enable_text(share[n]) for n in enabled})


def put_www(fs: Filesystem, site: Path) -> None:
    """Put the tree at `site` in /var/www, which sbin/httpd serves when no
    wwwroot says otherwise: the directories root's, mode 755, the files
    root's, mode 644, so that httpd's user reads them and cannot change
    them. httpd sends a file's trytes as bytes and looks a path up as its
    UTF-8 bytes, so each file is put as its bytes, a tryte each, and each
    name as its UTF-8, a byte to a tryte."""
    for path in ("var", "var/www"):
        if fs.lookup(path) is None:
            fs.mkdir(path)
        fs.chown(path, L["ROOT_UID"], 0)
        fs.chmod(path, 0o755)
    # Sorted, a directory comes before what it holds.
    for file in sorted(site.rglob("*")):
        name = file.relative_to(site).as_posix().encode().decode("latin-1")
        path = f"var/www/{name}"
        if file.is_dir():
            fs.mkdir(path)
            mode = 0o755
        else:
            fs.write_bytes(path, file.read_bytes())
            mode = 0o644
        fs.chown(path, L["ROOT_UID"], 0)
        fs.chmod(path, mode)


def change(args: argparse.Namespace) -> None:
    """put, boot, mkdir, chmod, services, www or rm: load the image, change
    it, save it."""
    fs = Filesystem.load(args.image)
    if args.command == "put":
        put(fs, args.file, args.path)
    elif args.command == "boot":
        image = kernel(args.kernel)
        fs.set_boot(boot_image(image), boot_entry(image))
    elif args.command == "mkdir":
        fs.mkdir(args.path)
    elif args.command == "chmod":
        fs.chmod(args.path, int(args.mode, 8))
    elif args.command == "services":
        share = {f.name: f.read_text() for f in sorted(args.dir.iterdir())}
        put_shipped(fs, share, args.enabled)
    elif args.command == "www":
        put_www(fs, args.dir)
    else:
        fs.remove(args.path)
    fs.save(args.image)


def new(args: argparse.Namespace) -> None:
    """new: make a filesystem, with files and a kernel to boot, and save it."""
    fs = Filesystem.new(args.blocks)
    if args.boot:
        image = kernel(args.boot)
        fs.set_boot(boot_image(image), boot_entry(image))
    for file in args.files:
        put(fs, file)
    fs.save(args.image)


def list_dir(image: Path, path: str) -> None:
    """ls: a directory's files and sizes."""
    for name, node in Filesystem.load(image).listdir(path):
        if node.is_dir:
            print(f"{'':8} {name}/")
        else:
            print(f"{node.size:8} {name}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("new", help="make a new filesystem, with files")
    p.add_argument("image", type=Path)
    p.add_argument("blocks", type=int)
    p.add_argument("files", type=Path, nargs="*")
    p.add_argument("--boot", type=Path, metavar="KERNEL", help="a kernel to boot")
    p = sub.add_parser("boot", help="put in a kernel to boot")
    p.add_argument("image", type=Path)
    p.add_argument("kernel", type=Path)
    p = sub.add_parser("ls", help="list a directory")
    p.add_argument("image", type=Path)
    p.add_argument("path", nargs="?", default="/")
    p = sub.add_parser("cat", help="print a file")
    p.add_argument("image", type=Path)
    p.add_argument("path")
    p = sub.add_parser("put", help="add or replace a file")
    p.add_argument("image", type=Path)
    p.add_argument("file", type=Path)
    p.add_argument("path", nargs="?")
    p = sub.add_parser("mkdir", help="make a directory")
    p.add_argument("image", type=Path)
    p.add_argument("path")
    p = sub.add_parser("chmod", help="set a file's mode, in octal")
    p.add_argument("image", type=Path)
    p.add_argument("mode")
    p.add_argument("path")
    p = sub.add_parser(
        "services", help="put service files in /usr/share/svc, some enabled"
    )
    p.add_argument("image", type=Path)
    p.add_argument("dir", type=Path)
    p.add_argument("enabled", nargs="*", help="the services to enable in /etc/svc.d")
    p = sub.add_parser("www", help="put a directory's tree in /var/www")
    p.add_argument("image", type=Path)
    p.add_argument("dir", type=Path)
    p = sub.add_parser("hash", help="a password's hash, for /etc/shadow")
    p.add_argument("password")
    p = sub.add_parser("rm", help="remove a file or an empty directory")
    p.add_argument("image", type=Path)
    p.add_argument("path")
    p = sub.add_parser("check", help="check the filesystem (fsck)")
    p.add_argument("image", type=Path)
    p = sub.add_parser("programs", help="list the main files of programs")
    p.add_argument("dirs", type=Path, nargs="+")
    args = parser.parse_args(argv)
    if args.command == "hash":
        print(password_hash(args.password))
        return 0

    try:
        if args.command == "new":
            new(args)
        elif args.command == "programs":
            for home in args.dirs:
                print(*program_sources(home), sep="\n")
        elif args.command == "ls":
            list_dir(args.image, args.path)
        elif args.command == "check":
            Filesystem.load(args.image)
        elif args.command == "cat":
            sys.stdout.write(Filesystem.load(args.image).read(args.path))
        else:
            change(args)
    except (FsError, OSError) as e:
        print(f"fs: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
