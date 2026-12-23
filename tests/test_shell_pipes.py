"""The shell's pipelines: a | b runs a and b side by side, a's standard
output a pipe (servers/piped/piped.s) that is b's standard input. bin/upper and
bin/wc are filters to pipe into; a built-in may take one place in a
pipeline."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import L


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, on=None, max_steps=30_000_000) -> str:
    """What the shell printed between booting and its exit, without the
    kernel's lines."""
    # 15 pipelines take about 12 million steps with the descriptor calls
    # in Rust (8.3 million in assembly), before the port's speed pass.
    result = run_image(shell, input=typed, disk=on or bin_disk(), max_steps=max_steps)
    assert result.exit_code == 0, result.console
    console = result.after_boot
    return re.sub(r"trylobite: [^\n]*\n", "", console)


HELLO = "hello from a balanced-ternary machine\n"


def test_programs_pipe_into_each_other(shell):
    assert said(shell, "hello | upper\nhello|upper|wc\n") == (
        f"$ hello | upper\n{HELLO.upper()}$ hello|upper|wc\n1 5 38\n$ \n"
    )


def test_a_built_in_can_write_into_a_pipe_or_read_from_one(shell):
    on = bin_disk(notes="one two\nthree\n")
    assert said(shell, "cat notes | wc\nhello | cat\nls | upper\n", on) == (
        f"$ cat notes | wc\n2 3 14\n$ hello | cat\n{HELLO}"
        "$ ls | upper\nBIN/\nDEV/\n14 NOTES\nSBIN/\n$ \n"
    )


def test_a_pipe_carries_more_than_it_holds(shell):
    # 3,640 code points, five times what a pipe holds, through three
    # programs and a built-in.
    big = ("abcdefghij" * 9 + "\n") * 40
    on = bin_disk(big=big)
    assert said(shell, "cat big | upper | upper | wc\n", on) == (
        "$ cat big | upper | upper | wc\n40 40 3640\n$ \n"
    )


def test_redirections_mix_with_pipes(shell):
    on = bin_disk(notes="quiet words\n")
    out = said(
        shell, "upper < notes | wc > count\ncat count\nhello | upper > up\ncat up\n", on
    )
    assert out == (
        "$ upper < notes | wc > count\n$ cat count\n1 2 12\n"
        f"$ hello | upper > up\n$ cat up\n{HELLO.upper()}$ \n"
    )


def test_each_program_says_how_it_ended(shell):
    out = said(shell, "hello | fail\nfail | wc\n")
    first, second = out.split("$ fail | wc\n")
    assert first == "$ hello | fail\nsh: exit 3\n"
    # wc's count and the shell's word on fail may come in either order, and
    # wc's one write can even land between the shell's parts of its line
    assert "0 0 0\n" in second
    assert second.replace("0 0 0\n", "", 1) == "sh: exit 3\n$ \n"


def test_what_a_pipeline_cannot_do_is_said(shell):
    # A | that ends a line asks for the rest on the next one; at the end
    # of the input, the command is left unfinished.
    out = said(shell, "| hello\npwd | pwd\na | b | c | d | e\nhello | nope\npwd |\n")
    assert out == (
        "$ | hello\nsh: unexpected |\n"
        "$ pwd | pwd\nsh: one built-in to a pipeline\n"
        "$ a | b | c | d | e\nsh: no such program: a\n"
        "$ hello | nope\nsh: no such program: nope\n"
        "$ pwd |\n> \nsh: the input ends inside a command\n"
    )


def test_pipelines_that_stop_partway_leave_nothing_open(shell):
    # Each stops at a program that is not there, after the shell has made
    # its pipe: a built-in parked before it, or a program started. More of
    # them than the shell has descriptors, so a pipe end left open would
    # be seen by the last line. The shell closes the pipe's ends and a
    # parked built-in's descriptors on that path itself (sh/run.tst,
    # several).
    typed = "pwd | nope\n" * 70 + "hello | nope\n" * 10 + "hello | upper | wc\n"
    out = said(shell, typed)
    assert out.count("sh: no such program: nope\n") == 80
    assert out.count("1 5 38\n") == 1


def test_a_built_in_short_of_descriptors_leaves_none_open(shell):
    # A built-in inside a pipeline is parked on two spare descriptors.
    # Blocks that each save two (< and 2>) nest so deep that, after the
    # pipeline's own two saves and its pipe, one spare is left: the
    # built-in takes it, finds no second, and must close it (sh/run.tst,
    # start_all), so the same line fails the same way again; left open, the
    # pipe it needs runs out first.
    depth = (L["NDESC"] - 7) // 2
    line = "hello | pwd | wc"
    for _ in range(depth):
        line = "{\n" + line + "\n} < o 2> e"
    typed = f"echo > o\n{line}\ncat e\n{line}\ncat e\n"
    out = said(shell, typed, max_steps=100_000_000)
    assert out.count("sh: no descriptor left to redirect with\n") == 2, out
    assert "cannot make a pipe" not in out, out


def test_single_commands_leave_no_descriptor_open(shell):
    # Every way a single command opens a descriptor, 90 times over, more
    # than the shell's 81: then a pipeline and a redirection that need
    # spares: a descriptor left open would run them out.
    typed = (
        "f() { echo fn; }\n"
        "i=0; while [ $i -lt 90 ]; do "
        "echo a > o; cat < o > o2; x=$(echo s); "
        "{ echo g; } > o; f > o; nope > o; cat < missing; read r < o; "
        "echo e 2>&1 > o; hello > o; "
        "i=$((i + 1)); done 2> e\n"
        "y=$(echo p | cat); echo $x $y $i\n"
        "hello | upper | wc > o; cat o\n"
    )
    out = said(shell, typed, max_steps=200_000_000)
    assert "no descriptor left" not in out
    assert "cannot make a pipe" not in out
    lines = [ln for ln in out.splitlines() if not ln.startswith("$")]
    assert lines[-2:] == ["s p 90", "1 5 38"]


def test_ctrl_c_ends_every_program_of_a_pipeline(shell):
    # spin never ends: Ctrl-C reaches the job's whole group, wc with it.
    out = said(shell, "spin | wc\n\x03hello\n")
    assert out.startswith("$ spin | wc\n")
    assert "0 0 0\n" not in out and out.count("sh: killed") == 2
    assert out.endswith(f"$ hello\n{HELLO}$ \n")


@pytest.mark.parametrize(
    "line",
    ["hello | echo $(upper)", "hello | X=$(upper) | wc", "hello | upper | echo $(wc)"],
)
def test_a_substitution_can_read_its_pipelines_input(shell, line):
    # What writes it is of the outer job, which must be going by then.
    out = said(shell, line + "\necho end\n")
    assert out.endswith("$ echo end\nend\n$ \n")
    assert ("HELLO FROM" in out) == line.endswith("$(upper)")


def test_programs_started_after_a_substitution_are_set_going(shell):
    # The outer job's first programs are, before the substitution runs.
    out = said(shell, "hello | upper $(true)\necho end\n")
    assert "HELLO FROM" in out
    assert out.endswith("$ echo end\nend\n$ \n")


def test_a_pipeline_in_an_argument_leaves_the_outer_pipe_open(shell):
    out = said(shell, "echo a b | upper $(hello | cat > o) | wc\n")
    assert "\n1 2 4\n" in out


def test_why_a_program_did_not_start_is_not_lost_in_a_pipe(shell):
    # The pipeline stops there, so nothing would read a pipe it was said in.
    out = said(shell, "nope 2>&1 | cat\n")
    assert out == "$ nope 2>&1 | cat\nsh: no such program: nope\n$ \n"


def test_pipelines_leave_nothing_open(shell):
    # More pipelines than the pipe server has pipes, and than the shell
    # has descriptors.
    out = said(shell, "hello | upper | wc\n" * 15)
    assert out.count("1 5 38\n") == 15
