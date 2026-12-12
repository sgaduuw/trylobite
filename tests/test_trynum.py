"""trynum, the ternary integer types (crates/trynum), on detrytus: the
guest program tests/rtrynum.rs computes a fixed list of operations, each
edge of the plan's Review Focus 1 among them, and its answers are held to
values worked out here, in Python, by the rules themselves (balanced wrap,
division truncating towards zero, a remainder with the dividend's sign,
trit-wise min and max on balanced-ternary digits), never to the guest's
own. Then the builtins really are used: a Word addition translates to the
machine's add, not the host's i64 path (Review Focus 5)."""

import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, faults, run_image
from tools import fs

RTRYNUM = ROOT / "tests" / "rtrynum.rs"

WORD_MAX = (3**27 - 1) // 2
TRYTE_MAX = (3**9 - 1) // 2
DWORD_MAX = (3**54 - 1) // 2


def wrap(v: int, trits: int = 27) -> int:
    """v reduced into the balanced range of so many trits, as `wrap` does."""
    m = 3**trits
    r = v % m
    return r - m if r > (m - 1) // 2 else r


def tdiv(a: int, b: int) -> int:
    """a / b truncated towards zero."""
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


def trem(a: int, b: int) -> int:
    """The remainder of tdiv, which takes the dividend's sign."""
    return a - b * tdiv(a, b)


def trits(v: int, n: int = 27) -> list[int]:
    """v's balanced-ternary digits, lowest first."""
    out = []
    for _ in range(n):
        t = (v + 1) % 3 - 1
        out.append(t)
        v = (v - t) // 3
    assert v == 0
    return out


def from_trits(ts: list[int]) -> int:
    return sum(t * 3**i for i, t in enumerate(ts))


def tmin(a: int, b: int) -> int:
    return from_trits([min(x, y) for x, y in zip(trits(a), trits(b), strict=True)])


def tmax(a: int, b: int) -> int:
    return from_trits([max(x, y) for x, y in zip(trits(a), trits(b), strict=True)])


def shl(w: int, n: int) -> int:
    return wrap(w * 3**n) if n < 27 else 0


def shr(w: int, n: int) -> int:
    """The low n trits dropped."""
    return from_trits(trits(w)[n:]) if n < 27 else 0


def mul_wide(a: int, b: int) -> str:
    """The low and high words: hi * 3^27 + lo is the product, lo balanced."""
    p = a * b
    lo = wrap(p)
    hi = (p - lo) // 3**27
    assert abs(hi) <= WORD_MAX and hi * 3**27 + lo == p
    return f"{lo} {hi}"


def word(v: int) -> int:
    assert abs(v) <= WORD_MAX
    return v


def checked(v: int, limit: int = WORD_MAX) -> str:
    return str(v) if abs(v) <= limit else "none"


def within(v: int, low: int, high: int) -> str:
    """A checked narrowing: the value if it fits, else none."""
    return str(v) if low <= v <= high else "none"


def fits_i32(v: int) -> str:
    """to_i32, which the guest shows only as some or none."""
    return "some" if -(2**31) <= v < 2**31 else "none"


def cmp(a: int, b: int) -> int:
    return (a > b) - (a < b)


def rem_euclid(a: int, b: int) -> int:
    """Never negative: Python's `%` takes the divisor's sign, so the
    divisor's magnitude is the modulus."""
    return a % abs(b)


def hex_bytes(v: int, n: int) -> str:
    return (v % 2 ** (8 * n)).to_bytes(n, "big").hex()


def rotl(v: int, n: int, bits: int) -> int:
    m = 2**bits
    return ((v << n) | (v >> (bits - n))) % m


W, T, D = WORD_MAX, TRYTE_MAX, DWORD_MAX
BIG, OTHER = 123_456_789, -987_654_321
U32_MAX = 2**32 - 1

# One line each, in rtrynum's order: its label and the value these rules
# give. A missing or extra line fails as surely as a wrong one.
EXPECTED: list[tuple[str, object]] = [
    # Review Focus 1: Word's edges; a release build's + wraps.
    ("add max one", wrap(W + 1)),
    ("add min neg", wrap(-W - 1)),
    ("wadd max one", wrap(W + 1)),
    ("wsub min one", wrap(-W - 1)),
    ("sub min one", wrap(-W - 1)),
    ("wadd max max", wrap(2 * W)),
    ("wmul max max", wrap(W * W)),
    ("mul big other", wrap(BIG * OTHER)),
    ("neg min", W),
    ("wrapping_new max+1", wrap(W + 1)),
    ("from_i64 max+1", "none"),
    ("from_i64 min", -W),
    ("chain big other 3", wrap((BIG + OTHER) * 3 - BIG)),
    ("chain max one max", wrap((W + 1) * W - W)),
    # Division truncates; a remainder takes the dividend's sign.
    ("div -7 2", tdiv(-7, 2)),
    ("rem -7 2", trem(-7, 2)),
    ("div 7 -2", tdiv(7, -2)),
    ("rem 7 -2", trem(7, -2)),
    ("div -7 -2", tdiv(-7, -2)),
    ("rem -7 -2", trem(-7, -2)),
    ("div min -1", tdiv(-W, -1)),
    ("rem min -1", trem(-W, -1)),
    ("div max 1000", tdiv(W, 1000)),
    ("rem min 1000", trem(-W, 1000)),
    ("div other big", tdiv(OTHER, BIG)),
    ("rem other big", trem(OTHER, BIG)),
    # checked_*: None at the edge, the value inside.
    ("cadd max one", checked(W + 1)),
    ("cadd min neg", checked(-W - 1)),
    ("cadd max neg", checked(W - 1)),
    ("csub min one", checked(-W - 1)),
    ("csub max neg", checked(W + 1)),
    ("csub min neg", checked(-W + 1)),
    ("cmul max 2", checked(2 * W)),
    ("cmul 1e6 3e6", checked(10**6 * 3 * 10**6)),
    ("cmul min -1", checked(W)),
    ("cdiv 7 0", "none"),
    ("cdiv -7 2", tdiv(-7, 2)),
    # mul_wide: hi * 3^27 + lo, lo balanced.
    ("wide max max", mul_wide(W, W)),
    ("wide max min", mul_wide(W, -W)),
    ("wide min min", mul_wide(-W, -W)),
    ("wide -5 7", mul_wide(-5, 7)),
    ("wide big other", mul_wide(BIG, OTHER)),
    # Trit-wise min and max.
    ("tmin max min", tmin(W, -W)),
    ("tmax max min", tmax(W, -W)),
    ("tmin 5 -7", tmin(5, -7)),
    ("tmax 5 -7", tmax(5, -7)),
    ("tmin big other", tmin(BIG, OTHER)),
    ("tmax big other", tmax(BIG, OTHER)),
    ("tmin 0 other", tmin(0, OTHER)),
    # Trit shifts: left multiplies and wraps, right drops low trits.
    ("shl 1 26", shl(1, 26)),
    ("shl 1 27", shl(1, 27)),
    ("shl max 1", shl(W, 1)),
    ("shl -5 3", shl(-5, 3)),
    ("shl big 100", shl(BIG, 100)),
    ("shr 5 1", shr(5, 1)),
    ("shr 4 1", shr(4, 1)),
    ("shr -4 1", shr(-4, 1)),
    ("shr max 26", shr(W, 26)),
    ("shr min 26", shr(-W, 26)),
    ("shr max 27", shr(W, 27)),
    ("shr other 7", shr(OTHER, 7)),
    # Ord through wcmp, negatives included (its -1 comes back as an i32).
    ("cmp -5 3", cmp(-5, 3)),
    ("cmp 3 -5", cmp(3, -5)),
    ("cmp -2 -1", cmp(-2, -1)),
    ("cmp -1 -1", cmp(-1, -1)),
    ("cmp min max", cmp(-W, W)),
    ("lt -1 0", 1),
    ("max -5 -3", -3),
    ("min -5 -3", -5),
    ("sorted", " ".join(map(str, sorted([3, -W, 0, -1, W, -2, BIG, OTHER])))),
    # Checked narrowing never truncates (#204's class).
    ("to_u32 2^40", within(2**40, 0, U32_MAX)),
    ("to_u32 4e9", within(4 * 10**9, 0, U32_MAX)),
    ("to_u32 -1", within(-1, 0, U32_MAX)),
    ("to_usize -1", within(-1, 0, U32_MAX)),
    ("to_usize 2^32", within(2**32, 0, U32_MAX)),
    ("to_usize 2^32-1", within(U32_MAX, 0, U32_MAX)),
    ("to_u8 256", within(256, 0, 255)),
    ("to_u8 -1", within(-1, 0, 255)),
    ("to_u8 255", within(255, 0, 255)),
    ("to_i32 2^40", fits_i32(2**40)),
    ("to_i32 -2^31", fits_i32(-(2**31))),
    ("to_i32 -2^31-1", fits_i32(-(2**31) - 1)),
    ("to_i32 2^31-1", fits_i32(2**31 - 1)),
    ("to_i32 2^31", fits_i32(2**31)),
    ("to_i32 -2^31 value", "same"),
    ("from_usize max", U32_MAX),
    ("from u8 200", 200),
    ("decimal", " ".join(map(str, [0, 1, -1, 9, -9, 10, -10]))),
    # Tryte at its edges, ±9,841.
    ("tryte add max one", wrap(T + 1, 9)),
    ("tryte sub min one", wrap(-T - 1, 9)),
    ("tryte wadd max max", wrap(2 * T, 9)),
    ("tryte wmul max max", wrap(T * T, 9)),
    ("tryte div -7 2", tdiv(-7, 2)),
    ("tryte rem -7 2", trem(-7, 2)),
    ("tryte cadd max one", checked(T + 1, T)),
    ("tryte cadd min one", checked(-T + 1, T)),
    ("tryte from word 9842", "none"),
    ("tryte from word -9841", -T),
    ("tryte cmp -5 3", cmp(-5, 3)),
    ("tryte to_u8 -1", "none"),
    ("tryte to_u8 200", 200),
    # Trit.
    ("trit tmin", -1),
    ("trit tmax", 1),
    ("trit neg", 1),
    ("trit cmp neg pos", cmp(-1, 1)),
    ("trit from word 2", "none"),
    ("trit from word -1", -1),
    # DWord, an i128 inside (ruling 2).
    ("dword add max one", wrap(D + 1, 54)),
    ("dword wmul max max", wrap(D * D, 54)),
    ("dword cadd max one", checked(D + 1, D)),
    ("dword max word squared", W * W),
    ("dword to_word w^2", "none"),
    ("dword to_word min", -W),
    ("dword div -7 2", tdiv(-7, 2)),
    ("dword rem -7 2", trem(-7, 2)),
    # B32 and B64: binary and wrapping.
    ("b32 wadd", hex_bytes(0xFFFFFFFF + 1, 4)),
    ("b32 wmul", hex_bytes(0xDEADBEEF * 0x12345678, 4)),
    ("b32 wsub", hex_bytes(0 - 1, 4)),
    ("b32 rotl", hex_bytes(rotl(0x80000001, 1, 32), 4)),
    ("b32 shr 32", hex_bytes(0, 4)),
    ("b32 shl 31", hex_bytes(1 << 31, 4)),
    ("b32 bits", hex_bytes((0xF0F0F0F0 & 0xFF00FF00) ^ (~0x0F0F0F0F), 4)),
    ("b32 le", (0x01020304).to_bytes(4, "little").hex()),
    ("b32 bit 31", hex_bytes(1 << 31, 4)),
    ("b32 bit 32", hex_bytes(0, 4)),
    ("b32 count", bin(0xF0F00001).count("1")),
    ("b64 wmul", hex_bytes(0xDEADBEEFCAFEBABE * 0x0123456789ABCDEF, 8)),
    ("b64 rotl", hex_bytes(rotl(0x8000000000000001, 4, 64), 8)),
    ("b64 wadd", hex_bytes(0xFFFFFFFFFFFFFFFF + 2, 8)),
    # #222's prerequisites: abs, rem_euclid (never negative), B32 and
    # Word in both directions, shifts by a usize, an unchecked tryte.
    ("abs -5", 5),
    ("abs 5", 5),
    ("abs min", W),
    ("neg big", -BIG),
    ("neg max", -W),
    ("rem_euclid -7 2", rem_euclid(-7, 2)),
    ("rem_euclid 7 -2", rem_euclid(7, -2)),
    ("rem_euclid -7 -2", rem_euclid(-7, -2)),
    ("rem_euclid 7 2", rem_euclid(7, 2)),
    ("rem_euclid min -1", rem_euclid(-W, -1)),
    ("rem_euclid min 1000", rem_euclid(-W, 1000)),
    ("rem_euclid other big", rem_euclid(OTHER, BIG)),
    ("rem_euclid big other", rem_euclid(BIG, OTHER)),
    ("b32 from_word 0", within(0, 0, U32_MAX)),
    ("b32 from_word 2^32-1", within(U32_MAX, 0, U32_MAX)),
    ("b32 from_word 2^32", within(2**32, 0, U32_MAX)),
    ("b32 from_word -1", within(-1, 0, U32_MAX)),
    ("b32 from_word max", within(W, 0, U32_MAX)),
    ("b32 wrapping_from_word 2^32", 0),
    ("b32 wrapping_from_word 2^32+5", 5),
    ("b32 wrapping_from_word -1", U32_MAX),
    ("b32 wrapping_from_word -2^32-1", U32_MAX),
    ("b32 wrapping_from_word max", W % 2**32),
    ("b32 wrapping_from_word min", -W % 2**32),
    ("b32 to word max", U32_MAX),
    ("b32 to word 2^31", 2**31),
    ("b32 shl by 31", hex_bytes(1 << 31, 4)),
    ("b32 shl by 32", hex_bytes(0, 4)),
    ("b32 shr by 31", hex_bytes(1, 4)),
    ("b32 shr by max", hex_bytes(0, 4)),
    ("b32 shr by 33", hex_bytes(0, 4)),
    ("b64 shl by 63", hex_bytes(1 << 63, 8)),
    ("b64 shl by 64", hex_bytes(0, 8)),
    ("b64 shl by 65", hex_bytes(0, 8)),
    ("b64 shl by max", hex_bytes(0, 8)),
    ("b64 shr by 63", hex_bytes(1, 8)),
    ("b64 shr by max", hex_bytes(0, 8)),
    ("tryte unchecked max", T),
    ("tryte checked max", T),
]


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def test_trynum_matches_python_on_detrytus(shell):
    disk = bin_disk(programs=(RTRYNUM,))
    result = run_image(shell, input="rtrynum\n", disk=disk, max_steps=100_000_000)
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out.startswith("$ rtrynum\n") and out.endswith("$ \n"), out
    got = out[len("$ rtrynum\n") : -len("$ \n")].splitlines()
    assert got == [f"{label} {value}" for label, value in EXPECTED]


SHL_PAST_WIDTH = [
    ("b32 shl by 33", hex_bytes(0, 4)),
    ("b32 shl by max", hex_bytes(0, 4)),
]


@pytest.mark.xfail(
    strict=True,
    reason="detrytus#151: a B32 shl by a run-time count past 32 traps "
    "(`rem` by 0); strict, so the pin bump that fixes it fails this "
    "test until the xfail is removed",
)
def test_a_b32_shl_past_the_width_is_zero_on_detrytus(shell):
    disk = bin_disk(programs=(RTRYNUM,))
    result = run_image(
        shell, input="rtrynum shlpast\n", disk=disk, max_steps=40_000_000
    )
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    got = out[len("$ rtrynum shlpast\n") : -len("$ \n")].splitlines()
    assert got == [f"{label} {value}" for label, value in SHL_PAST_WIDTH], out


@pytest.mark.parametrize(("mode", "label"), [("div0", "wdiv"), ("rem0", "rem_euclid")])
def test_a_word_divided_by_zero_faults_on_detrytus(shell, mode, label):
    """wrapping_div is the machine's `div`, which traps on a zero divisor
    (cause +10, detrytus ISA 0.16), and rem_euclid is built on the
    machine's `rem`, which traps the same: rtrynum, with SIGFPE at its
    default, ends as a fault and prints nothing, and the shell says so
    (255)."""
    disk = bin_disk(programs=(RTRYNUM,))
    result = run_image(
        shell, input=f"rtrynum {mode}\necho $?\n", disk=disk, max_steps=40_000_000
    )
    [(_, cause, what, _)] = faults(result.console)
    assert (cause, what) == (10, "instruction"), result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert label not in out, out
    assert "sh: fault 10\n" in out and "\n255\n" in out, out


def translated(source: Path) -> str:
    """The assembly `detrytus ll` makes of a Rust program, as tools/fs.py's
    assemble() builds it but written out as text."""
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    assert binary, "no detrytus command: set DETRYTUS"
    with fs.rust_lock(), tempfile.TemporaryDirectory() as work:
        out = Path(work) / "program.s"
        command = [binary, "ll", "--no-binary-float", *map(str, fs.rust_ir(source))]
        for include in (fs.LAYOUT, ROOT / "lib" / "rust-start.s"):
            command += ["--include", str(include)]
        subprocess.run([*command, "-o", str(out)], check=True)
        return out.read_text()


def instructions(source: Path) -> set[str]:
    """The mnemonics in a Rust program's translation (and its directives)."""
    lines = translated(source).splitlines()
    return {line.split()[0] for line in lines if line[:1] in " \t" and line.split()}


def functions(assembly: str) -> dict[str, list[str]]:
    """Each function's instructions by its label, its own local labels
    (NAME$S1) inside it; comments and directives left out."""
    found: dict[str, list[str]] = {}
    name = ""
    for line in assembly.splitlines():
        label = re.match(r"([^\s#.][^\s:]*):", line)
        if label and not (name and label.group(1).startswith(name + "$")):
            name = label.group(1)
            found[name] = []
        elif not label and name:
            text = line.split("#")[0].strip()
            if text and not text.startswith("."):
                found[name].append(text)
    return found


def reached(assembly: str, name: str) -> tuple[list[str], set[str]]:
    """The instructions of the one function whose label contains name and
    of every function it calls, as far as the calls go, and the names of
    all it calls (the translator's helpers among them)."""
    found = functions(assembly)
    start = [f for f in found if name in f]
    assert len(start) == 1, start
    seen, todo, called = set(), start, set()
    while todo:
        f = todo.pop()
        if f in seen:
            continue
        seen.add(f)
        for ins in found.get(f, []):
            op, *args = ins.split(maxsplit=1)
            if op == "call":
                called.add(args[0])
                todo.append(args[0])
    return [ins for f in sorted(seen) for ins in found.get(f, [])], called


# detrytus's branches and jumps (isa.md), not RISC-V's.
BRANCHES = {
    "beq",
    "bne",
    "blt",
    "bge",
    "bgt",
    "ble",
    "beqz",
    "bnez",
    "j",
    "jal",
    "jalr",
}


def test_word_add_is_one_instruction_on_detrytus():
    """Review Focus 5, by the translated assembly. rtrynum's add_words is
    `a + b` on two Words, which in a release build is
    Word::wrapping_add, inlined. Through the builtin, that is the two
    arguments joined from their limbs, the machine's one `add`, and the
    sum split again: 17 instructions, straight through, calling nothing.
    Had sys.rs's cfg missed, it would be the host's i64 sum and its
    `wrap`: calls to the translator's 64-bit helpers (ll$srem64 among
    them), the range tested with cmp and tlut, and branches. That it is
    not is what this checks."""
    code, called = reached(translated(RTRYNUM), "add_words")
    ops = [ins.split()[0] for ins in code]
    assert not called, called
    assert not BRANCHES.intersection(ops), code
    assert "cmp" not in ops and "tlut" not in ops, code
    assert "add" in ops, code


def test_word_chain_fuses_on_detrytus():
    """With trynum's methods inlined into a dependent, a chain of Word
    operations is the builtins back to back: no call, and no split at
    all. Since detrytus#123 a word a local function returns crosses in
    one register, so the chain's last `sub` writes a0 and returns; until
    then a split (`bsh`) at the end made it two limbs (detrytus
    docs/rust.md, "Words and the machine")."""
    code, called = reached(translated(RTRYNUM), "chain_words")
    ops = [ins.split()[0] for ins in code]
    assert not called, called
    assert "bsh" not in ops, code
    assert code[-2].split()[:2] == ["sub", "a0,"] and ops[-1] == "ret", code


def test_tryte_arithmetic_runs_on_detrytus():
    """rtrynum's Tryte lines are computed by the machine, not folded by
    rustc: the tryte wrap's modulus, 3^9, is in the translation."""
    assert re.search(r"\b19683\b", translated(RTRYNUM))


def test_binary_arithmetic_runs_on_detrytus():
    """The same for B32 and B64: had rustc worked the binary lines out at
    build time, their operands would be gone from the translation and only
    the answers' bytes left. 0xDEADBEEF is B32 wmul's operand."""
    assert re.search(rf"\b{0xDEADBEEF}\b", translated(RTRYNUM))


# What #222 added to trynum, each in a function of its own in rtrynum
# (out of line, so its translation can be read): the machine's
# instructions and no call, so none into trynum, none to `wrapping_new`
# (a 64-bit remainder in limbs), none to the translator's `ll$` helpers.
@pytest.mark.parametrize(
    "name",
    [
        "neg_word",
        "abs_word",
        "rem_euclid_word",
        "b32_of_word",
        "b32_wrapping_of_word",
        "word_of_b32",
        "b32_shl_by",
        "b32_shr_by",
    ],
)
def test_the_new_trynum_operations_call_nothing_on_detrytus(name):
    code, called = reached(translated(RTRYNUM), name)
    assert not called, called
    assert code, name


def test_an_unchecked_tryte_has_no_range_check_on_detrytus():
    """Tryte::new tests the range and panics past it (a branch, and a call
    to the panic); from_i32_unchecked is the value as it is. The checked
    function is the control: were it free of branches too, this test would
    not see a check at all."""
    assembly = translated(RTRYNUM)
    code, called = reached(assembly, "tryte_unchecked")
    assert not called, called
    assert not BRANCHES.intersection(ins.split()[0] for ins in code), code
    checked, _ = reached(assembly, "tryte_checked")
    assert BRANCHES.intersection(ins.split()[0] for ins in checked), checked
