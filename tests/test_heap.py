"""trystd's heap (lib/rust/trystd/src/heap.rs), from a program's side:
blocks freed in any order merge back into one, and freeing many costs
about as much per block for 2N blocks as for N."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

RHEAP = ROOT / "tests" / "rheap.rs"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def rheap(shell, n: int) -> tuple[str, int]:
    """What `rheap N` said, and the steps the whole run took."""
    result = run_image(
        shell,
        input=f"rheap {n}\n",
        disk=bin_disk(programs=(RHEAP,)),
        max_steps=400_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    return out, result.steps


def test_blocks_freed_in_any_order_merge_back_into_one(shell):
    out, _ = rheap(shell, 500)
    assert out == "$ rheap 500\nmerged true\n$ \n"


def test_freeing_twice_the_blocks_costs_about_twice_as_much(shell):
    # Steps past an empty run: linear in N, not quadratic (which
    # gives about 4 for twice the blocks).
    _, base = rheap(shell, 0)
    _, one = rheap(shell, 2000)
    _, two = rheap(shell, 4000)
    assert (two - base) / (one - base) < 2.6, (base, one, two)
