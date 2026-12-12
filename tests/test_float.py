"""trynum's Float (crates/trynum/src/float.rs) against tests/ternary_float.py,
an exact model of detrytus isa.md 7.11 in Python fractions written from
the specification alone. crates/trynum/tests/floats.txt holds the model's
answers to some thousands of operations; trynum's host tests check the
host's model against it (cargo test), and here the machine's
instructions, through tests/rfloat.rs, against the same lines."""

import re
import subprocess
from fractions import Fraction

import pytest

from tests import ternary_float as tf
from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools import fs, subset

RFLOAT = ROOT / "tests" / "rfloat.rs"
# A program that must not build, out of the prebuild's tests/*.rs.
RSECS = ROOT / "tests" / "refused" / "rsecs.rs"
FIXTURE = ROOT / tf.FIXTURE


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def cases() -> list[tuple[str, str]]:
    """(operation and operands, answer) for each line of the fixture."""
    lines = FIXTURE.read_text().splitlines()
    return [tuple(line.rsplit(" ", 1)) for line in lines if not line.startswith("#")]


def test_the_fixture_is_the_models():
    # Regenerate with: uv run python -m tests.ternary_float
    assert FIXTURE.read_text() == tf.fixture()


def test_the_model_rounds_as_isa_md_says():
    """The words isa.md's own examples come to (detrytus's tfloats test
    lists them, worked out by hand), and the rounding edges."""
    assert tf.of(1, 2) == -1 * 3**21 + tf.M_MAX  # 1/2 = 0.+++...: E = -1's largest
    assert tf.of(27, 10) == 13_598_459_164
    assert tf.sqrt(tf.of(2)) == 4_931_057_789
    a = tf.ONE + 1  # 1 + 3^-20
    assert tf.mul(a, a) == tf.ONE + 2
    assert tf.fma(a, a, tf.neg(tf.ONE + 2)) == -40 * 3**21 + 3**20
    # Under E = 0's bottom, M_NORMAL * 3^-20, by 4/9, 1/3 and 2/9 of its
    # place: each sum's top trit is at E = 0 (it is at least half a place
    # under), so these are the exception's cases, not plain truncation.
    place = Fraction(3) ** -20
    bottom = tf.M_NORMAL * place
    ninth = -22 * 3**tf.M_TRITS + 3**20
    for under, addend, want in [
        (Fraction(4, 9), tf.add(ninth, ninth), tf.HALF),
        (Fraction(1, 3), tf.THIRD_PLACE, tf.HALF),  # a tie: toward zero
        (Fraction(2, 9), tf.add(tf.THIRD_PLACE, ninth), tf.M_NORMAL),
    ]:
        exact = tf.value(tf.HALF) + tf.value(addend)
        assert exact == bottom - under * place
        assert tf.top_trit(exact) == 0  # E = 0, as M_NORMAL * 3^-20 has
        assert tf.add(tf.HALF, addend) == want
    assert tf.mul(tf.MAX, tf.of(3)) == tf.INF
    assert tf.div(tf.SUB, tf.of(3)) == 0
    assert tf.fclass(tf.SUB) == 2 and tf.fclass(tf.MIN_NORMAL) == 3


def test_every_decimal_reads_back_and_the_cases_reach_each_path():
    """Each `show` answer, parsed, rounds back to its float; and the cases
    include what the digit generation treats apart: both lopsided
    intervals, subnormals, values below 1 and above 10^20, and exact ties
    between two shortest decimals."""
    shown = []
    for q, a in cases():
        op, *args = q.split()
        if op != "show":
            continue
        w = int(args[0])
        if tf.is_nan(w) or tf.is_inf(w):
            assert a == tf.shortest(w)
            continue
        x = Fraction(a)
        assert x == 0 or tf.round_float(x) == tf.round_float(tf.value(w)), q
        shown.append((w, x))
    significands = {abs(tf.fields(w)[1]) for w, _ in shown}
    assert {tf.M_NORMAL, tf.M_MAX} <= significands
    assert any(tf.fclass(w) == 2 for w, _ in shown)
    assert any(0 < abs(x) < Fraction(1, 10**100) for _, x in shown)
    assert any(abs(x) > 10**170 for _, x in shown)
    ties = [w for w, x in shown if tf.value(w) - x == 5]  # ...535 shown ...530
    assert len(ties) == 3


def test_floats_on_detrytus_are_the_models(shell):
    want = cases()
    disk = bin_disk(
        blocks=600, programs=(RFLOAT,), cases="".join(f"{q}\n" for q, _ in want)
    )
    result = run_image(
        shell, input="rfloat < cases\n", disk=disk, max_steps=200_000_000
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out.startswith("$ rfloat < cases\n") and out.endswith("$ \n"), out[-500:]
    got = out[len("$ rfloat < cases\n") : -len("$ \n")].splitlines()
    wrong = [
        f"{q}: machine {g}, model {a}"
        for (q, a), g in zip(want, got, strict=False)
        if g != a
    ]
    assert len(got) == len(want) and not wrong, wrong[:20]


def test_float_operations_are_the_machines_instructions():
    """Had sys.rs's cfg missed, rfloat would carry the host's model, i128
    arithmetic and all, and agree with it by construction. Each operation
    is the instruction of its name instead."""
    from tests.test_trynum import instructions

    ops = instructions(RFLOAT)
    for op in (
        "fadd",
        "fsub",
        "fmul",
        "fdiv",
        "fsqrt",
        "fma",
        "fmin",
        "fmax",
        "fcmp",
        "feq",
        "flt",
        "fle",
        "fclass",
        "fcvt.f.i",
        "fcvt.i.f",
        "fcvt.i.f.rtz",
    ):
        assert op in ops, op


# detrytus ll --no-binary-float's refusal (detrytus docs/rust.md, Without
# the coprocessor): the function, as the IR names it, and the IR line.
REFUSED = re.compile(
    r"detrytus: (?P<file>\S+):(?P<line>\d+): @(?P<function>\S+): (?P<why>.+?)"
    r" \(--no-binary-float\): (?P<ir>.+)"
)


def test_a_binary_float_from_core_does_not_build():
    """rsecs has no f32 or f64 of its own, so the subset rule passes it,
    but core's Duration::as_secs_f64 is f64 arithmetic, which would fault
    on the coprocessor's page, unmapped. The translator refuses it: the
    subset rule guides the source, --no-binary-float is the guarantee."""
    # The premise: the subset checker finds nothing in rsecs at all.
    checked = subprocess.run(
        [subset.checker_binary(), str(RSECS.relative_to(ROOT))],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    assert (checked.returncode, checked.stdout) == (0, ""), checked.stderr
    with pytest.raises(fs.FsError) as refused:
        fs.built(RSECS)
    m = REFUSED.fullmatch(str(refused.value))
    assert m, refused.value
    # rustc inlines run and as_secs_f64 into main: its first use of the
    # device is the u64 of nanoseconds made a double.
    assert (m["function"], m["why"]) == (
        "main",
        "uses the binary floating point coprocessor",
    )
    assert re.fullmatch(r"%\S+ = uitofp (nneg )?i64 %\S+ to double", m["ir"]), m["ir"]
    assert m["file"].endswith(".ll") and int(m["line"]) > 0
