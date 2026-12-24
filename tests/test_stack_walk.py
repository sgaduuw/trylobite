"""The walk that counts how much stack compiled code can take
(tools/stack.py), over the shapes the kernel's build has beside a server's
(tests/test_fsd_build.py, tests/test_server_build.py): Rust and Tryst in one
text, functions that call each other in a ring, and a match's jump table."""

import pytest

from tools import kernel, stack
from tools.build import BuildError


@pytest.fixture
def harts() -> int:
    """Overrides tests/conftest.py's: no machine runs here."""
    return 1


def tryst(name: str, frame: int, *body: str) -> str:
    return function(f"# fn {name.split('$')[1]}, x.tst:1", name, frame, *body)


def rust(name: str, frame: int, *body: str) -> str:
    return function(f"# @{name}, /t/x.ll:1", name, frame, *body)


def function(header: str, name: str, frame: int, *body: str) -> str:
    lines = [f"addi  sp, sp, -{frame}", *body, "ret"]
    text = "".join(
        f"{line}\n" if line.endswith(":") or ":." in line else f"        {line}\n"
        for line in lines
    )
    return f"{header}\n{name}:\n{text}\n"


def depth(text: str, *entries: str, bounds: stack.Bounds | None = None) -> int:
    return stack.stack_depth(text, entries, [], bounds or {}, "it")[0]


def test_a_chain_through_both_languages_is_counted_whole():
    text = (
        tryst("k$a", 9, "call  rk_b")
        + tryst("k$c", 300)
        + rust("rk_b", 60, "call  k$c")
    )
    assert depth(text, "k$a") == 369


def test_the_deepest_of_several_entries_counts():
    text = tryst("k$a", 9) + rust("rk_b", 60) + tryst("k$c", 300)
    assert depth(text, "k$a", "rk_b") == 60
    with pytest.raises(BuildError, match="k\\$d, an entry of it"):
        depth(text, "k$a", "k$d")


def test_a_rust_functions_own_labels_are_no_functions():
    # detrytus ll names them by the function and $L1, $S1 or $ret; what is
    # after one is still the function's.
    text = rust(
        "rk_a",
        9,
        "beqz  a0, rk_a$S1",
        "rk_a$L1:",
        "rk_a$S1:",
        "call  rk_b",
        "rk_a$ret:",
    ) + rust("rk_b", 30)
    assert depth(text, "rk_a") == 39


RING = (
    rust("rk_in", 3, "call  x4post")
    + rust("x4post", 12, "call  x3act")
    + rust("x3act", 90, "call  x4stop", "call  x4leaf")
    + rust("x4stop", 24, "call  x4post")
    + rust("x4leaf", 6)
)


def test_a_ring_counts_all_its_frames_as_often_as_it_may_go_round():
    bounds = {("4post", "3act", "4stop"): 2}
    assert depth(RING, "rk_in", bounds=bounds) == 3 + 2 * (12 + 90 + 24) + 6


def test_a_ring_is_counted_from_whichever_of_its_functions_is_entered():
    bounds = {("4post", "3act", "4stop"): 2}
    for entry in ("x4post", "x3act", "x4stop"):
        assert depth(RING, entry, bounds=bounds) == 2 * (12 + 90 + 24) + 6


def test_a_ring_with_a_function_the_bound_does_not_name_fails_the_build():
    for bounds in ({}, {("4post", "3act"): 2}):
        with pytest.raises(BuildError, match="without a bound: x3act, x4post, x4stop"):
            depth(RING, "rk_in", bounds=bounds)


def by_table(*arms: str) -> str:
    return tryst(
        "k$a", 9, "jalr  zero, 0(t0)", "k$a$3:", f".word {', '.join(arms)}",
        "k$a$1:", "call  k$b", "k$a$2:",
    ) + tryst("k$b", 30)  # fmt: skip


def test_a_jump_by_a_table_of_its_own_labels_stays_in_the_function():
    assert depth(by_table("k$a$1", "k$a$2"), "k$a") == 39


def test_a_jump_by_a_table_to_another_function_fails_the_build():
    # Even where function pointers are written as data, which any other jump
    # through a register is taken to reach.
    pointers = "k$p:\n        .tryte (k$b) % 256\n"
    for text in (by_table("k$a$1", "k$b"), by_table("k$a$1", "k$b") + pointers):
        with pytest.raises(BuildError, match="by a table to k\\$b"):
            depth(text, "k$a")


def test_the_kernel_fits_its_stack():
    # conftest built both parts. The deepest chain is the entropy pool's.
    text = kernel.OUT.read_text() + kernel.TRYST_OUT.read_text()
    most, chain = stack.stack_depth(
        text, kernel.entries(text), kernel.ASSEMBLY, kernel.BOUNDS, "the kernel"
    )
    assert 1000 < most <= kernel.stack_budget() < 2187
    assert chain[0] == "rk_syscall"


def test_a_kernel_that_could_outgrow_its_stack_fails_the_build():
    over = kernel.stack_budget() + 1
    with pytest.raises(
        BuildError, match=f"may take {over} trytes of stack.*rk_syscall"
    ):
        kernel.check_stack(rust("rk_syscall", over))
    assert kernel.check_stack(rust("rk_syscall", over - 1)) == over - 1


def test_the_entries_are_what_the_assembly_calls_not_what_it_mentions():
    text = rust("rk_syscall", 3) + rust("rk_unheard_of", 9)
    assert kernel.entries(text) == ["rk_syscall"]


def test_a_function_whose_address_is_taken_by_la_is_counted_or_refused():
    # A table of other functions, as the kernel's CALLS, must not hide it.
    text = (
        rust("rk_syscall", 3, "la    a1, x4deep", "call  x5apply")
        + rust("x5apply", 3, "jalr  ra, 0(a1)")
        + rust("x4deep", 3009)
        + rust("x7nocall", 3)
        + "CALLS:\n        .tryte (x7nocall) % 256\n"
    )
    assert depth(text, "rk_syscall") == 3 + 3 + 3009


def test_assembly_between_two_compiled_functions_is_refused(tmp_path, monkeypatch):
    # Straight, or by falling into the next label or branching to another.
    bridges = {
        "calls": "bridge:\n        call  rk_low\n        ret\n",
        "falls": "bridge:\n        nop\nnext:\n        call  rk_low\n        ret\n",
        "branches": "bridge:\n        beqz  a0, far\n        ret\n"
        "far:\n        j     rk_low\n",
    }
    text = rust("rk_top", 1500, "call  bridge") + rust("rk_low", 1500)
    assembly = kernel.ASSEMBLY
    for how, body in bridges.items():
        bridge = tmp_path / f"{how}.s"
        bridge.write_text(f"{body}start:\n        call  rk_top\n")
        monkeypatch.setattr(kernel, "ASSEMBLY", [*assembly, bridge])
        with pytest.raises(BuildError, match=r"bridge.*rk_low"):
            kernel.check_stack(text)


def test_a_stack_pointer_moved_in_a_way_the_walk_does_not_know_is_refused():
    # What the compiler writes for a frame past addi's reach.
    for move in ("add   sp, sp, t0", "sub   sp, sp, t0", "lw    sp, 0(a0)"):
        with pytest.raises(BuildError, match="k\\$a moves the stack pointer"):
            depth(tryst("k$a", 9, "li    t0, -24000006", move), "k$a")


def test_the_tryst_build_says_when_the_rust_part_is_not_built(tmp_path):
    with pytest.raises(BuildError, match=r"trykern\.s.*first"):
        kernel.build_tryst(tmp_path / "x.s", rust=tmp_path / "trykern.s")
