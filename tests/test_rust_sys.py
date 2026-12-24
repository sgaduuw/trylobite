"""The system-call entry Rust shares (lib/rust-sys.s, #241): syscall takes
a call's number and arguments as six whole words at tp and leaves a0 to
a5 there, makes a call a caught signal cut short again, and abort ends
with RUST_PANIC. Each program here includes its own copy of the file,
its labels prefixed tt$, so that none is a name the image already has."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run, run_image
from tests.test_files import L, report, said
from tests.test_signals import READY, RECV_WORD, SPAWN, WAIT, catch, child, kill, send

# The file, every label it defines and every use of one under tt$. No
# label is an instruction's name (the file keeps to that), so the rewrite
# touches only the labels.
_TEXT = (ROOT / "lib" / "rust-sys.s").read_text()
_LABELS = set(re.findall(r"^([A-Za-z_$.][\w$.]*):", _TEXT, re.M))
SHARED = re.sub(
    r"[A-Za-z_$.][\w$.]*", lambda m: "tt$" + m[0] if m[0] in _LABELS else m[0], _TEXT
)

BIG = 2**33 + 5  # past an i32 both ways; putn prints up to 11 digits
WIDE = 2 * 3**20 + 1


def syscall(n: str, *args: int | str) -> str:
    """Call n with args (the rest 0) through tt$syscall."""
    words = [n, *args, *[0] * (5 - len(args))]
    stores = "\n".join(
        f"        li    t0, {w}\n        sw    t0, {3 * k}(tp)"
        for k, w in enumerate(words)
    )
    return f"{stores}\n        call  tt$syscall"


def program(body: str) -> str:
    """A program with six words at tp and the shared file."""
    return f"""
        .gp   USER_GP
        la    tp, c_words
{body}
{SHARED}
        .align 1
c_words: .words 6
"""


def test_arguments_and_results_cross_whole():
    prog = program(
        f"""{syscall("SYS_SEND", 0, BIG)}
{syscall("SYS_RECV")}
        lw    a1, 3(tp)
        li    a0, SYS_EXIT
        sys"""
    )
    result = run(report(SPAWN, RECV_WORD, send(WIDE), WAIT), prog)
    assert said(result) == [1, BIG, 0, L["WAIT_EXITED"], WIDE]


def test_a_call_a_caught_signal_cut_short_is_made_again():
    # The child waits in tt$syscall's recv when init signals it; its
    # handler runs, and the call goes again and gets init's 42. It exits
    # with a0 * 1000 + a1: 42 only if the call was made again.
    prog = child(
        f"""        la    tp, c_words
        {catch("SIGUSR1")}
        {READY}
{syscall("SYS_RECV")}
        lw    t0, 0(tp)
        li    t1, 1000
        mul   t0, t0, t1
        lw    t1, 3(tp)
        add   a1, t0, t1
        li    a0, SYS_EXIT
        sys
{SHARED}
        .align 1
c_words: .words 6"""
    )
    result = run(report(SPAWN, RECV_WORD, kill("SIGUSR1"), send(42), WAIT), prog)
    assert said(result) == [1, 1, L["KILL_CAUGHT"], 0, L["WAIT_EXITED"], 42]


def test_abort_ends_with_a_panics_code():
    result = run(report(SPAWN, WAIT), program("        call  tt$abort"))
    assert said(result) == [1, L["WAIT_EXITED"], L["RUST_PANIC"]]
    assert L["RUST_PANIC"] == 101


@pytest.mark.xfail(
    strict=True,
    reason="a handler calling on the words at tp leaves the cut-short call "
    "the handler's last words: why trystd's entry gives a handler its own "
    "(signal_words, #241; tests/test_signals.py)",
)
def test_a_handler_calling_through_the_entry_leaves_the_cut_call_its_arguments():
    # A handler that calls on the thread's own words, as trystd's entry
    # did before it moved tp (crates/trystd/src/signal.rs, entry). The
    # recv the signal cut short would go again with its own words and get
    # init's 42; instead it makes the handler's sigreturn again, and the
    # child never ends.
    prog = child(
        f"""        la    tp, c_words
        {catch("SIGUSR1", "g_h")}
        {READY}
{syscall("SYS_RECV")}
        lw    t0, 0(tp)
        li    t1, 1000
        mul   t0, t0, t1
        lw    t1, 3(tp)
        add   a1, t0, t1
        li    a0, SYS_EXIT
        sys
g_h:    sw    a1, 3(tp)
        li    t0, SYS_SIGRETURN
        sw    t0, 0(tp)
        call  tt$syscall
{SHARED}
        .align 1
c_words: .words 6"""
    )
    result = run(
        report(SPAWN, RECV_WORD, kill("SIGUSR1"), send(42), WAIT),
        prog,
        max_steps=2_000_000,
    )
    assert said(result) == [1, 1, L["KILL_CAUGHT"], 0, L["WAIT_EXITED"], 42]


def test_receive_tells_the_calling_thread_from_its_process():
    # rcaller's child calls from its first thread, whose number is the
    # process's, then from a second: `from` is that thread's, `process`
    # still the child's.
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input="rcaller\nexit\n",
        disk=bin_disk(programs=(ROOT / "tests" / "rcaller.rs",), etc_init=""),
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    said = "$ rcaller\nfrom 1 process 1\nfrom 0 process 1\n"
    assert said in result.console, result.console
