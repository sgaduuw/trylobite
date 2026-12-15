"""The shell's pipelines: a | b runs a and b side by side, a's standard
output a pipe (servers/piped/piped.s) that is b's standard input. bin/upper and
bin/wc are filters to pipe into; a built-in may take one place in a
pipeline."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, on=None) -> str:
    """What the shell printed between booting and its exit, without the
    kernel's lines."""
    # 15 pipelines take about 12 million steps with the descriptor calls
    # in Rust (8.3 million in assembly), before the port's speed pass.
    result = run_image(shell, input=typed, disk=on or bin_disk(), max_steps=30_000_000)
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
    # be seen by the last line. close_strays answers for them (sh/run.rs).
    typed = "pwd | nope\n" * 70 + "hello | nope\n" * 10 + "hello | upper | wc\n"
    out = said(shell, typed)
    assert out.count("sh: no such program: nope\n") == 80
    assert out.count("1 5 38\n") == 1


def test_ctrl_c_ends_every_program_of_a_pipeline(shell):
    # spin never ends: Ctrl-C reaches the job's whole group, wc with it.
    out = said(shell, "spin | wc\n\x03hello\n")
    assert out.startswith("$ spin | wc\n")
    assert "0 0 0\n" not in out and out.count("sh: killed") == 2
    assert out.endswith(f"$ hello\n{HELLO}$ \n")


def test_pipelines_leave_nothing_open(shell):
    # More pipelines than the pipe server has pipes, and than the shell
    # has descriptors.
    out = said(shell, "hello | upper | wc\n" * 15)
    assert out.count("1 5 38\n") == 15
