"""kill and Ctrl-C: ending a process that will not end by itself."""

import os
import shutil
import subprocess

import pytest

from tests import kernel
from tests.kernel import (
    EXIT,
    GETC,
    ROOT,
    assemble_file,
    bin_disk,
    build,
    exit_with,
    kernel_with,
    run,
    run_image,
    wait_for,
)
from tests.test_wait import spawn_and_wait, spin

E_NOCHILD = -2  # include/layout.s
E_PERM = -21
WAIT_KILLED = 2
SIGINT, SIGKILL = 2, 9
CTRL_C = "\x03"

FOREVER = "1: j 1b"  # never makes a system call: only the timer stops it

# Read code points until getc says there are none, then exit with 5: a
# reader that only a kill ends before the input does.
READER = f"""
1:      {GETC}
        bgez  a0, 1b
        li    a1, 5
        {EXIT}
"""


def kill(register: str) -> str:
    return (
        f"li a0, SYS_KILL\n        li a3, SIGKILL\n        mv a1, {register}\n"
        "        li a2, FOR_SELF\n        sys"
    )


def test_kill_ends_a_child_that_never_makes_a_system_call():
    # With more than one hart the spinner may be running elsewhere: it
    # goes at its next timer interrupt.
    result = run(
        spawn_and_wait(before_wait=spin(2000) + "\n        " + kill("s1")), FOREVER
    )
    assert result.exit_code == 0, result.console
    assert "process 1 killed" in result.console
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL


def test_kill_ends_a_child_blocked_in_recv():
    # Nobody will ever send to it: only the kill wakes it.
    blocked = f"li a0, SYS_RECV\n        sys\n        {exit_with('a0')}"
    result = run(spawn_and_wait(before_wait=kill("s1")), blocked)
    assert result.exit_code == 0, result.console  # no deadlock
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL


# A child that does nothing but a call run without K (kernel/data.s,
# free_calls), read on a descriptor it has not, which fails at once, each
# after a stretch in user mode far longer than the call, so that a kill
# lands there and its next trap is the call. How long is timing: with the
# path made to panic, spin(300) reached it in none of 2 and 3 harts by 3
# kill delays, spin(3000) in all 6 (MEASURED 2026-12-30, checked). ktrap
# counts each ending that came this way (free_kills), and the test asserts
# one did, so a change in timing that stops reaching it fails.
FREE_CALLS = f"""
1:      {spin(3000)}
        li    a0, SYS_READ
        li    a1, 99
        li    a2, 0
        li    a3, 0
        sys
        j     1b
"""


@pytest.mark.parametrize("harts", [2, 3])
def test_kill_ends_a_child_killed_as_it_makes_a_call_without_k(harts):
    # Killed while it runs on another hart, it sees PCB_KILLED at its next
    # trap, nearly always one of its calls: one that skipped K, which its
    # ending takes again first (kernel/trap.s, ktrap's 8:). Checked, giving
    # back a K it never took panics (lgive).
    image = build(
        spawn_and_wait(before_wait=spin(2000) + "\n        " + kill("s1")),
        FREE_CALLS,
    )
    result = run_image(image, max_steps=20_000_000, harts=harts)
    assert result.exit_code == 0, result.console
    assert "process 1 killed" in result.console
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL
    (came,) = result.words([image.labels["free_kills"] + image.symbols["KOFF"]])
    assert came == 1, came  # its one ending came by ktrap's 8:


@pytest.mark.parametrize("harts", [2, 3])
def test_a_timer_traps_kill_ending_is_not_counted_as_a_free_calls(harts):
    # FOREVER makes no call: killed while it runs on another hart, its ending
    # comes at a timer trap, which skips K too (ktrap's 8:, s1 = 1), and
    # free_kills must not count it, or test_kill's came == 1 cannot tell.
    image = build(
        spawn_and_wait(before_wait=spin(2000) + "\n        " + kill("s1")), FOREVER
    )
    result = run_image(image, harts=harts)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL
    (came,) = result.words([image.labels["free_kills"] + image.symbols["KOFF"]])
    assert came == 0, came


# A sleep that runs without K (C3) can be killed after ktrap's look at
# PCB_KILLED and before it sleeps, by a kill on another hart: end marks it
# killed but readies only one asleep, and interrupt_sleeper readies it as
# it goes to sleep (its killed_sleeps count says the kill came this way).
# The child is held in that window while init, on the other hart, kills
# it: futex between its test and its sleep (futex_hold), recv before its
# lock (recv_hold), as its test and sleep are one hold of it, and sleep
# (C4a) between its look at the clock and its lock (sleep_hold). Without the
# look it would sleep on, killed, forever.
SLEEPERS = {
    "futex": (
        "futex_hold",
        """
        .gp   USER_GP
        li    a0, SYS_FUTEX
        la    a1, word
        li    a2, FUTEX_WAIT_WORD
        li    a3, 0
        sys
        li    a1, 3
        {EXIT}
        .align 1
word:   .word 0
""",
    ),
    "recv": (
        "recv_hold",
        """
        li    a0, SYS_RECV
        sys
        li    a1, 3
        {EXIT}
""",
    ),
    "sleep": (
        "sleep_hold",
        """
        li    a0, SYS_SLEEP
        li    a1, 100000000
        li    a2, 0
        sys
        li    a1, 3
        {EXIT}
""",
    ),
}
HELD = 1_500_000  # ticks: the child is in its window by 400,000


@pytest.mark.parametrize("harts", [2, 3])
@pytest.mark.parametrize("call", sorted(SLEEPERS))
def test_a_kill_between_a_sleeps_test_and_its_sleep_ends_it(call, harts):
    hold, child = SLEEPERS[call]
    kernel = kernel_with("data.s", f"{hold}: .word 0", f"{hold}: .word {HELD}")
    until = """
1:      csrr  t0, time
        li    t1, 400000
        blt   t0, t1, 1b"""
    image = build(
        spawn_and_wait(before_wait=until + "\n        " + kill("s1")),
        child.format(EXIT=EXIT),
        kernel=str(kernel),
    )
    result = run_image(image, harts=harts, max_steps=40_000_000)
    assert result.exit_code == 0, result.console[-300:]
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL, result.console[-300:]
    (came,) = result.words([image.labels["killed_sleeps"] + image.symbols["KOFF"]])
    assert came == 1, came  # precondition: the kill landed in the window


# A thread started without K (C4b) can meet its process's end: a kill on
# another hart after ktrap's look at PCB_KILLED and before start takes PROC
# has marked every thread killed, and a thread started after that would
# run on, unkilled, and the process never end. start refuses it under PROC
# (start_refused counts it, the test's precondition: the kill landed in the
# window, start_hold), and the caller goes at resume, killed.
STARTS = f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, other
        li    a2, V_USER - 6000
        li    a3, 0
        li    a4, 0
        sys
        li    a1, 3
        {EXIT}
other:  {FOREVER}
"""


@pytest.mark.parametrize("harts", [2, 3])
def test_a_kill_as_a_thread_starts_ends_the_process(harts):
    kernel = kernel_with("data.s", "start_hold: .word 0", f"start_hold: .word {HELD}")
    until = """
1:      csrr  t0, time
        li    t1, 400000
        blt   t0, t1, 1b"""
    image = build(
        spawn_and_wait(before_wait=until + "\n        " + kill("s1")),
        STARTS,
        kernel=str(kernel),
    )
    result = run_image(image, harts=harts, max_steps=40_000_000)
    assert result.exit_code == 0, result.console[-300:]
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL, result.console[-300:]
    (came,) = result.words([image.labels["start_refused"] + image.symbols["KOFF"]])
    assert came == 1, came  # precondition: the kill landed in the window


def test_kill_refuses_a_process_that_is_not_a_child():
    init = f"""
        li    a0, SYS_KILL
        li    a3, SIGKILL
        li    a1, 0                    # itself
        li    a2, FOR_SELF
        sys
        {exit_with("a0")}
"""
    assert run(init).code_of(0) == E_NOCHILD


def test_only_a_driver_kills_on_another_process_behalf():
    # Program 1 would end init's child, program 2, for init: it drives
    # nothing, so it may not. The console server may (Ctrl-C, below).
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s2, a0
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_SEND             # tell program 1 which process
        mv    a1, s1
        mv    a2, s2
        sys
        {wait_for("s1")}
        {kill("s2")}
        {wait_for("s2")}
        {exit_with("a0")}
"""
    prog1 = f"""
        li    a0, SYS_RECV             # a1: program 2
        sys
        li    a0, SYS_KILL
        li    a3, SIGKILL
        li    a2, 0                    # for init
        sys
        {exit_with("a0")}
"""
    result = run(init, prog1, FOREVER)
    assert result.code_of(2) == E_PERM  # program 1, started second
    assert result.code_of(0) == WAIT_KILLED  # init's own kill still works


def foreground_and_wait() -> str:
    """Spawn program 1, give it the console, wait, and exit with
    1000 * how it ended + its code. For a build with the console server."""
    return f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        mv    a3, s1
        sys
        {wait_for("s1")}
        li    t0, 1000
        mul   a0, a0, t0
        add   a1, a0, a1
        {EXIT}
"""


def test_ctrl_c_kills_the_foreground_process():
    result = run(foreground_and_wait(), FOREVER, input=CTRL_C, console=True)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGINT


def test_ctrl_c_kills_a_foreground_process_reading_the_console():
    # It would read "ab" and then exit with 5 at the end of input; Ctrl-C
    # ends it first, and takes the code points typed before it along.
    result = run(foreground_and_wait(), READER, input="ab" + CTRL_C, console=True)
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGINT


def test_without_a_foreground_ctrl_c_is_an_ordinary_code_point():
    result = run(f"{GETC}\n        {exit_with('a0')}", input=CTRL_C, console=True)
    assert result.code_of(0) == 3


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def test_ctrl_c_stops_a_runaway_program_and_the_shell_carries_on(shell):
    result = run_image(
        shell, input="spin\n" + CTRL_C + "hello\nexit\n", disk=bin_disk()
    )
    assert result.exit_code == 0, result.console
    lines = result.console.splitlines()
    i = lines.index("$ spin")
    assert lines[i + 1 : i + 5] == [
        "trylobite: process 9 killed",
        "sh: killed",
        "$ hello",  # typed after the Ctrl-C: kept
        "hello from a balanced-ternary machine",
    ]


def test_ctrl_c_at_the_prompt_drops_the_line(shell):
    result = run_image(shell, input="hel" + CTRL_C + "hello\nexit\n", disk=bin_disk())
    assert result.exit_code == 0, result.console
    assert "$ hel^C\n$ hello\nhello from" in result.console


def test_killing_the_last_sleeper_lets_the_machine_power_off_at_once():
    # A child asleep until far in the future (as ntpd sleeps 1,024 s
    # between questions), killed: once its parent exits nobody is left,
    # and the machine powers off then, not when the dead child's sleep
    # would have ended. A live console runs an idle machine's clock in
    # real time (about a million ticks a second), so it would wait those
    # 1,000 s out: quitting the shell of `make run` left detrytus running.
    asleep = f"""
        csrr  a1, time
        li    t0, 1000000000
        add   a1, a1, t0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        {exit_with("a0")}"""
    init = spawn_and_wait(before_wait=spin(2000) + "\n        " + kill("s1"))
    image = build(init, asleep)
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    command = [binary, "run", "--live", "--stats", "--ram-pages", str(image.ram_pages)]
    with subprocess.Popen(
        [*command, "--harts", str(kernel.HARTS), str(image.path)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        cwd=ROOT,
    ) as machine:
        try:
            out, err = machine.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            machine.kill()
            pytest.fail("the machine stayed on after its last process ended")
    assert machine.returncode == 0, out + err
    assert "process 1 killed" in out, out


# As FREE_CALLS, with a call that takes K (C4d's putc): its ending gives K
# back before it ends without it (kernel/trap.s, ktrap's 8:).
K_CALLS = f"""
1:      {spin(3000)}
        li    a0, SYS_PUTC
        li    a1, 46
        sys
        j     1b
"""


@pytest.mark.parametrize("harts", [2, 3])
def test_a_child_killed_as_it_makes_a_call_that_takes_k_gives_k_back(harts):
    # Killed as it runs on another hart, its next trap is nearly always its
    # putc, under K (k_kills counts that it was). Its ending runs without K
    # (C4c3) and gives it first: init's putc after the wait takes K again,
    # and init exits. Had it kept K, that putc would wait for good.
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {spin(2000)}
        {kill("s1")}
        {wait_for("s1")}
        li    t0, 1000
        mul   s2, a0, t0
        add   s2, s2, a1
        li    a0, SYS_PUTC
        li    a1, 33
        sys
        mv    a1, s2
        {EXIT}
"""
    image = build(init, K_CALLS)
    result = run_image(image, max_steps=20_000_000, harts=harts)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL
    (came,) = result.words([image.labels["k_kills"] + image.symbols["KOFF"]])
    assert came == 1, came  # precondition: it ended from its putc, under K


EXIT_HELD = 4_000_000  # ticks, exit_hold's: an exit's window before release


@pytest.mark.parametrize("harts", [2, 3])
def test_a_kill_as_a_child_exits_is_said_as_its_parent_hears_it(harts):
    # The child exits at once and is held in exit (exit_hold), past ktrap's
    # look at PCB_KILLED and before release, as init on another hart kills
    # it. The kill ends it first, so its parent hears of a kill, and the
    # console says the same, once: not "exited", which release says only of
    # an exit that is how its process ends (wait.tst, releases; C4c3). No
    # ending came by ktrap's 8: (free_kills), and exit found its process
    # ending after the hold (exit_kills): the kill came in the window, not
    # before the child ran, nor after its release.
    kernel = kernel_with(
        "data.s", "exit_hold: .word 0", f"exit_hold: .word {EXIT_HELD}"
    )
    image = build(
        spawn_and_wait(before_wait=spin(2000) + "\n        " + kill("s1")),
        "li a1, 7\n        " + EXIT,
        kernel=str(kernel),
    )
    result = run_image(image, harts=harts)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 1000 * WAIT_KILLED + SIGKILL, result.console
    koff = image.symbols["KOFF"]
    came, held = result.words(
        [image.labels["free_kills"] + koff, image.labels["exit_kills"] + koff]
    )
    assert came == 0, came  # precondition: the kill came after exit's trap,
    assert held == 1, held  # and by the end of its hold (exit_kills)
    assert "process 1 exited" not in result.console, result.console
    assert result.console.count("process 1 killed") == 1, result.console
