"""tests/ternary_float.py, an exact model of detrytus isa.md 7.11 in Python
fractions, written from the specification alone: tests/test_mandel.py holds
the machine to its arithmetic. And no Rust that uses binary floats is linked
into a program."""

import os
import re
import shutil
import subprocess
from fractions import Fraction

import pytest

from tests import ternary_float as tf
from tools import fs, subset

# Rust that must not build: no f32 or f64 of its own, so the subset rule
# passes it, but core's Duration::as_secs_f64 is f64 arithmetic.
SECONDS = """\
#![no_std]
use core::time::Duration;

#[unsafe(no_mangle)]
pub extern "C" fn seconds(n: usize) -> usize {
    let d = Duration::from_millis(n.try_into().unwrap_or_default());
    d.as_secs_f64() as usize
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    loop {}
}
"""


def test_the_model_rounds_as_isa_md_says():
    """The words isa.md's own examples come to (detrytus's tfloats test
    lists them, worked out by hand), and the rounding edges."""
    assert tf.of(1, 2) == -1 * 3**21 + tf.M_MAX  # 1/2 = 0.+++...: E = -1's largest
    assert tf.of(27, 10) == 13_598_459_164
    a = tf.ONE + 1  # 1 + 3^-20
    assert tf.mul(a, a) == tf.ONE + 2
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


# detrytus ll --no-binary-float's refusal (detrytus docs/rust.md, Without
# the coprocessor): the function, as the IR names it, and the IR line.
REFUSED = re.compile(
    r"detrytus: (?P<file>\S+):(?P<line>\d+): @(?P<function>\S+): (?P<why>.+?)"
    r" \(--no-binary-float\): (?P<ir>.+)"
)


def test_a_binary_float_from_core_does_not_build(tmp_path, monkeypatch):
    """It would fault on the coprocessor's page, which nothing maps, so the
    translator refuses it: the subset rule guides the source,
    --no-binary-float is the guarantee."""
    source = tmp_path / "seconds.rs"
    source.write_text(SECONDS)
    # The premise: the subset checker finds nothing in it at all.
    checked = subprocess.run(
        [subset.checker_binary(), str(source)], capture_output=True, text=True
    )
    assert (checked.returncode, checked.stdout) == (0, ""), checked.stderr
    monkeypatch.setattr(fs, "TRYST_RUST", source)
    detrytus = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    with pytest.raises(fs.FsError) as refused:
        fs.tryst_rust(detrytus, ["seconds"], tmp_path / "out.s")
    m = REFUSED.fullmatch(str(refused.value))
    assert m, refused.value
    # rustc inlines as_secs_f64: its first use of the device is the seconds
    # made a double.
    assert (m["function"], m["why"]) == (
        "seconds",
        "uses the binary floating point coprocessor",
    )
    first = r"%\S+ = uitofp (nneg )?i(32|64) %\S+ to double"
    assert re.fullmatch(first, m["ir"]), m["ir"]
    assert m["file"].endswith(".ll") and int(m["line"]) > 0
