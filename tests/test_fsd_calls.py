"""What the file server's translation calls (servers/fsd/fsd-rust.s, #222).

A `Word` operation is one of the machine's builtins only while it is
inlined (docs/rust-subset.md, the integer rule): left a call, it joins
its arguments from limbs and splits its result, for each use. At fsd's
opt-level z the inliner leaves core's generic code over trynum's types
as calls (a range's `contains`, a slice's, an iterator's `next`), so
fsd and tryfs spell those out, and trynum marks what fsd uses
`#[inline(always)]` (`Neg`, the comparisons). And a word divides with
the machine's `div`: the translator's 64-bit division helpers are what
an `i64` division costs. The tests build the translation (conftest), so
these read the one the suite runs."""

import re

from tools import server

FSD = server.SERVERS["fsd"]
INDIRECT = "(through a register)"


def calls(assembly: str) -> dict[str, set[str]]:
    """Each called name, with the functions that call it: a function's
    own local labels (NAME$L1, NAME$S1) count as the function. A call is
    `call`, `jal` or, to another function, `tail` or `j`; one through a
    register (`jalr`, `jr`) is INDIRECT."""
    found: dict[str, set[str]] = {}
    function = ""
    for line in assembly.splitlines():
        label = re.match(r"([^\s#.][^\s:]*):", line)
        if label:
            name = label.group(1)
            if not (function and name.startswith(function + "$")):
                function = re.sub(r"\$[LS]\d+$", "", name)
            continue
        fields = line.split("#")[0].replace(",", " ").split()
        if not fields:
            continue
        op, target = fields[0], fields[-1]
        if op in ("jalr", "jr", "c.jalr", "c.jr"):
            found.setdefault(INDIRECT, set()).add(function)
        elif op in ("call", "jal") or (
            op in ("tail", "j")
            and target != function
            and not target.startswith(function + "$")
        ):
            found.setdefault(target, set()).add(function)
    return found


def test_calls_finds_each_call_and_its_caller():
    text = """
fs$f:
        call  fs$g
fs$f$L1:
        call  fs$h  # a comment
fs$g:
        ret
"""
    assert calls(text) == {"fs$g": {"fs$f"}, "fs$h": {"fs$f"}}


def test_calls_counts_tail_calls_and_indirect_ones():
    # A jump to another function is a call that does not come back; one
    # through a register has no name, so it is counted as INDIRECT, which
    # no name test could see past.
    text = """
fs$f:
        j     fs$f$L1
fs$f$L1:
        j     fs$f
        tail  fs$g
        j     fs$h
        jal   fs$i
        jal   ra, fs$j
        jalr  ra, 0(t0)
        ret
"""
    assert calls(text) == {
        "fs$g": {"fs$f"},
        "fs$h": {"fs$f"},
        "fs$i": {"fs$f"},
        "fs$j": {"fs$f"},
        INDIRECT: {"fs$f"},
    }


def test_the_file_server_calls_nothing_over_trynum():
    found = calls(FSD.out.read_text())
    over = {name: sorted(by) for name, by in found.items() if "trynum" in name}
    assert over == {}


def test_the_file_server_calls_nothing_through_a_register():
    # Where the target has no name, the test above cannot see it.
    assert INDIRECT not in calls(FSD.out.read_text())


def test_the_file_server_divides_without_the_64_bit_helpers():
    found = calls(FSD.out.read_text())
    helpers = {
        name: sorted(by)
        for name, by in found.items()
        if re.search(r"ll\$[su](div|rem)64", name)
    }
    assert helpers == {}
