"""Job control (tryst/kernel/jobs.tst and signal.tst): stop
signals stop a process and SIGCONT sets it going, waitpid with
WAIT_UNTRACED reports a stop, process groups and killpg, children that
start held, a stopped orphan sent SIGHUP; the console server's Ctrl-Z
and SIGTTIN; and the shell's jobs, fg, bg and kill."""

import re

import pytest

from tests.kernel import (
    EXIT,
    GETC,
    ROOT,
    assemble_file,
    bin_disk,
    run_image,
    wait_for,
)
from tests.kernel import run as run_kernel
from tests.test_files import L, report, said
from tests.test_ipc import QPINFO, signal, spawn, until_state
from tests.test_signals import (
    EXIT_A1,
    FOREVER,
    RECV_WORD,
    SPAWN,
    action,
    catch,
    child,
    kill,
    sigmask,
)
from tests.test_threads import join, thread
from tests.test_users import set_ids

HARTS = pytest.mark.parametrize("harts", [1, 3])

CTRL_Z = "\x1a"
CTRL_C = "\x03"


def waitpid(pid: str = "s1", options: str = "WAIT_UNTRACED") -> str:
    return (
        f"li a0, SYS_WAITPID\n        mv a1, {pid}\n        li a2, {options}\n"
        "        sys"
    )


def both(step: str) -> str:
    """Step, printing the a0 and then the a1 it leaves."""
    return step + "\n        mv s2, a1\n        call putn\n        mv a0, s2"


def state(pid: str = "s1") -> str:
    """a0 = the PI_STATE proc reports for process pid (data=PINFO)."""
    return (
        f"li a0, SYS_PROC\n        mv a1, {pid}\n        la a2, pinfo\n        sys\n"
        "        lw a0, pinfo + PI_STATE"
    )


PINFO = """
        .align 1
pinfo:  .words PROCINFO / 3
"""


def setpgrp(pid: str, pgrp: str, held: int = 0) -> str:
    return (
        f"li a0, SYS_SETPGRP\n        li a1, {pid}\n        li a2, {pgrp}\n"
        f"        li a3, {held}\n        sys"
    )


def setpgrp_r(pid: str, pgrp: str) -> str:
    """setpgrp with both from registers."""
    return (
        f"li a0, SYS_SETPGRP\n        mv a1, {pid}\n        mv a2, {pgrp}\n        sys"
    )


def getpgrp(pid: str) -> str:
    return f"li a0, SYS_GETPGRP\n        mv a1, {pid}\n        sys"


def killpg(group: str, sig: str) -> str:
    return (
        f"li a0, SYS_KILLPG\n        mv a1, {group}\n        li a2, FOR_SELF\n"
        f"        li a3, {sig}\n        sys"
    )


def spawn_to(reg: str, program: int = 1) -> str:
    return (
        f"li a0, SYS_SPAWN\n        li a1, {program}\n        sys\n        mv {reg}, a0"
    )


def test_sigstop_stops_a_process_until_sigcont():
    program = report(
        SPAWN,
        kill("SIGSTOP"),
        both(waitpid()),
        state(),
        kill("SIGCONT"),
        state(),
        kill("SIGKILL"),
        both(wait_for("s1")),
        data=PINFO,
    )
    result = run_kernel(program, FOREVER)
    got = said(result)
    assert got[6] in (L["ST_READY"], L["ST_RUNNING"]), result.console
    got[6] = L["ST_READY"]  # waiting for a hart, or on another
    assert got == [
        1,
        L["KILL_STOPPED"],
        L["WAIT_STOPPED"],
        L["SIGSTOP"],
        L["ST_STOPPED"],
        L["KILL_CAUGHT"],
        L["ST_READY"],
        0,
        L["WAIT_KILLED"],
        L["SIGKILL"],
    ], result.console


def test_a_stop_is_reported_once_and_plain_wait_waits_for_the_end():
    # The child stops itself, then is set going and exits with 7: the
    # first waitpid sees the stop, the second, after SIGCONT, the end.
    child = f"""
        li    a0, SYS_GETPID
        sys
        mv    a1, a0
        li    a0, SYS_KILL
        li    a2, KILL_ANY
        li    a3, SIGTSTP
        sys
        li    a1, 7
        {EXIT_A1}"""
    program = report(
        SPAWN,
        waitpid(),
        kill("SIGCONT"),
        both(waitpid()),
    )
    assert said(run_kernel(program, child)) == [
        1,
        L["WAIT_STOPPED"],
        L["KILL_CAUGHT"],
        L["WAIT_EXITED"],
        7,
    ]


def test_a_second_stop_signal_to_a_stopped_process_does_nothing():
    # The stop is reported once, and the next waitpid gives the end.
    program = report(
        SPAWN,
        kill("SIGSTOP"),
        both(waitpid()),
        kill("SIGTSTP"),
        kill("SIGKILL"),
        both(waitpid()),
    )
    assert said(run_kernel(program, FOREVER)) == [
        1,
        L["KILL_STOPPED"],
        L["WAIT_STOPPED"],
        L["SIGSTOP"],
        L["KILL_STOPPED"],
        0,
        L["WAIT_KILLED"],
        L["SIGKILL"],
    ]


def test_sigstop_cannot_be_caught_ignored_or_blocked_but_sigtstp_can():
    program = report(
        action("SIGSTOP", "SIG_IGN"),
        action("SIGSTOP", "SIG_CATCH"),
        action("SIGTSTP", "SIG_IGN"),
        SPAWN,
        kill("SIGTSTP"),  # the child keeps init's ignoring: it goes on
        kill("SIGSTOP"),  # but this stops it all the same
        kill("SIGCONT"),
        kill("SIGKILL"),
    )
    result = run_kernel(program, FOREVER)
    assert said(result) == [
        L["E_INVAL"],
        L["E_INVAL"],
        L["SIG_DFL"],
        1,
        L["KILL_CAUGHT"],
        L["KILL_STOPPED"],
        L["KILL_CAUGHT"],
        0,
    ], result.console


def test_waitpid_takes_only_wait_untraced():
    result = run_kernel(report(SPAWN, waitpid("s1", "2")), FOREVER)
    assert said(result)[1] == L["E_INVAL"]


def test_process_groups_join_the_parents_unless_it_chose_and_killpg_signals_one():
    program = report(
        "li s0, FOR_SELF\n" + getpgrp("s0"),  # init leads group 0
        spawn_to("s1"),
        getpgrp("s1"),  # the child is in init's group
        "li s0, PGRP_NEW\n" + setpgrp_r("s1", "s0"),
        getpgrp("s1"),  # now in one of its own: 1
        setpgrp("PGRP_CHILDREN", "PGRP_NEW"),
        spawn_to("s3"),
        getpgrp("s3"),  # leads its own: 2
        "li a0, SYS_SETPGRP\n        li a1, PGRP_CHILDREN\n        mv a2, s1\n"
        "        li a3, 0\n        sys",
        spawn_to("s4"),
        getpgrp("s4"),  # joins group 1
        "li s0, 9\n" + setpgrp_r("s3", "s0"),  # nobody's group: not allowed
        killpg("s1", "SIGKILL"),  # 1 and 3 end, 2 goes on
        wait_for("s1"),
        wait_for("s4"),
        kill("SIGTERM", "s3"),
    )
    result = run_kernel(program, FOREVER)
    assert said(result) == [0, 1, 0, 0, 1, 0, 2, 2, 0, 3, 1, L["E_PERM"], 0, 2, 2, 0], (
        result.console
    )


def test_held_children_start_stopped_and_a_stop_meanwhile_outlasts_the_release():
    child = f"li a1, 7\n        {EXIT_A1}"
    program = report(
        setpgrp("PGRP_CHILDREN", "PGRP_NEW", held=1),
        SPAWN,
        state(),  # held: stopped, though nobody was told
        "li s0, PGRP_RELEASE\n" + setpgrp_r("s0", "s1"),
        both(wait_for("s1")),
        spawn_to("s1"),
        kill("SIGTSTP"),  # as a Ctrl-Z before the release
        "li s0, PGRP_RELEASE\n" + setpgrp_r("s0", "s1"),
        both(waitpid()),
        kill("SIGCONT"),
        both(wait_for("s1")),
        data=PINFO,
    )
    result = run_kernel(program, child)
    assert said(result) == [
        0,
        1,
        L["ST_STOPPED"],
        0,
        L["WAIT_EXITED"],
        7,
        2,
        L["KILL_STOPPED"],
        0,
        L["WAIT_STOPPED"],
        L["SIGTSTP"],
        L["KILL_CAUGHT"],
        L["WAIT_EXITED"],
        7,
    ], result.console


def test_sigcont_lets_a_held_child_go():
    child = f"li a1, 7\n        {EXIT_A1}"
    program = report(
        setpgrp("PGRP_CHILDREN", "PGRP_NEW", held=1),
        SPAWN,
        kill("SIGCONT"),
        both(wait_for("s1")),
    )
    assert said(run_kernel(program, child)) == [
        0,
        1,
        L["KILL_CAUGHT"],
        L["WAIT_EXITED"],
        7,
    ]


def test_a_stopped_process_whose_parent_ends_gets_sighup():
    # Program 1 starts program 2, which spins, stops it and exits: with
    # nobody to set it going, program 2 is sent SIGHUP, which ends it,
    # and the machine powers off.
    parent = f"""
        {spawn_to("s1", 2)}
        {kill("SIGSTOP")}
        li    a1, 0
        {EXIT_A1}"""
    init = f"""
        {SPAWN}
        {wait_for("s1")}
        li    a1, 0
        {EXIT_A1}"""
    result = run_kernel(init, parent, FOREVER)
    assert "process 2 killed" in result.console
    assert result.exit_code == 0, result.console


def reader_child() -> str:
    """Program 1: read the console until a code point comes, then exit
    with it (a read cut short by a stop is made again)."""
    return f"""
1:      {GETC}
        li    t0, E_INTR
        beq   a0, t0, 1b
        mv    a1, a0
        {EXIT_A1}"""


def test_ctrl_z_stops_the_foreground_group_and_the_read_goes_on_after():
    # Init starts the reader held, in a group of its own, gives the group
    # the console and releases it: the Ctrl-Z typed ahead stops it and
    # throws away the "ab" before it; after SIGCONT it reads the "c".
    init = report(
        setpgrp("PGRP_CHILDREN", "PGRP_NEW", held=1),
        SPAWN,
        "CALL_CONSOLE\n        li a2, CN_FOREGROUND\n        mv a3, s1\n        sys",
        "li s0, PGRP_RELEASE\n" + setpgrp_r("s0", "s1"),
        both(waitpid()),
        kill("SIGCONT"),
        both(wait_for("s1")),
    )
    result = run_kernel(init, reader_child(), input="ab" + CTRL_Z + "c", console=True)
    assert said(result)[4:] == [
        L["WAIT_STOPPED"],
        L["SIGTSTP"],
        L["KILL_CAUGHT"],
        L["WAIT_EXITED"],
        ord("c"),
    ], result.console


@HARTS
def test_a_background_read_of_the_console_stops_the_reader_with_sigttin(harts):
    # Init names itself the foreground; the reader, in a group of its own,
    # is stopped when it reads, and reads once given the console.
    init = report(
        "li s0, 0\n        CALL_CONSOLE\n        li a2, CN_FOREGROUND\n"
        "        mv a3, s0\n        sys",
        setpgrp("PGRP_CHILDREN", "PGRP_NEW"),
        SPAWN,
        both(waitpid()),
        "CALL_CONSOLE\n        li a2, CN_FOREGROUND\n        mv a3, s1\n        sys",
        kill("SIGCONT"),
        both(wait_for("s1")),
    )
    result = run_kernel(init, reader_child(), input="x", console=True, harts=harts)
    assert said(result)[3:] == [
        L["WAIT_STOPPED"],
        L["SIGTTIN"],
        0,
        L["KILL_CAUGHT"],
        L["WAIT_EXITED"],
        ord("x"),
    ], result.console


# A background read whose SIGTTIN would do nothing is answered E_IO, and
# the server sends no signal: E_INTR would have it read again, for ever
# (tryst/consd/lib.tst, refuse_background). Init's first steps: name
# itself the foreground, then start its children in a group of their own.
BACKGROUND = (
    "li s0, 0\n        CALL_CONSOLE\n        li a2, CN_FOREGROUND\n"
    "        mv a3, s0\n        sys",
    setpgrp("PGRP_CHILDREN", "PGRP_NEW"),
)
# Children from now join s1's group, not held.
JOIN_S1 = (
    "li a0, SYS_SETPGRP\n        li a1, PGRP_CHILDREN\n        mv a2, s1\n"
    "        li a3, 0\n        sys"
)
SIGTTIN_BIT = 2 ** L["SIGTTIN"]  # its bit in a signal set (include/layout.s, NSIG)


def one_read(signals: str) -> str:
    """A program: set its signals, getc once, exit with what it got."""
    return f"""
        .gp   USER_GP
        {signals}
        {GETC}
        mv    a1, a0
        {EXIT_A1}"""


@HARTS
def test_a_job_member_ignoring_sigttin_gets_e_io_and_stops_nobody(harts):
    # A job of three: its leader is stopped, a member that ignores
    # SIGTTIN reads from the background, and the third spins. The read
    # is answered E_IO, once, and the third is not stopped. (Before, the
    # stopped leader made killpg say KILL_STOPPED, the read was answered
    # E_INTR, and a reader that called again would never stop.)
    init = report(
        *BACKGROUND,
        SPAWN,
        kill("SIGSTOP"),
        both(waitpid()),
        JOIN_S1,
        spawn_to("s3"),  # the third
        spawn_to("s2", 2),  # the member that reads
        both(wait_for("s2")),
        state("s3"),
        killpg("s1", "SIGKILL"),
        wait_for("s1"),
        wait_for("s3"),
        data=PINFO,
    )
    result = run_kernel(
        init, FOREVER, one_read(action("SIGTTIN", "SIG_IGN")), console=True, harts=harts
    )
    got = said(result)
    assert got[-6:-4] == [L["WAIT_EXITED"], L["E_IO"]], result.console
    assert got[-4] in (L["ST_READY"], L["ST_RUNNING"]), result.console


@HARTS
def test_a_reader_blocking_sigttin_gets_e_io_and_is_sent_nothing(harts):
    # Blocked, SIGTTIN would only wait: the read is answered E_IO and no
    # signal is sent, so unblocking it afterwards does not stop the
    # reader, which exits with the read's answer.
    reader = f"""
        .gp   USER_GP
        {sigmask("SIG_BLOCK", SIGTTIN_BIT)}
        {GETC}
        mv    s1, a0
        {sigmask("SIG_UNBLOCK", SIGTTIN_BIT)}
        mv    a1, s1
        {EXIT_A1}"""
    init = report(*BACKGROUND, SPAWN, both(waitpid()), kill("SIGKILL"))
    result = run_kernel(init, reader, console=True, harts=harts)
    assert said(result)[-3:-1] == [L["WAIT_EXITED"], L["E_IO"]], result.console


@HARTS
def test_a_reader_catching_sigttin_gets_e_intr_after_its_handler_and_reads_later(
    harts,
):
    # The reader catches SIGTTIN: its background read is answered E_INTR,
    # after the handler ran once. It tells init, which gives its group the
    # console, and its next read gets the x. It exits with the first
    # answer * 100,000 + c_hits * 1000 + the code point.
    reader = child(
        f"""{catch("SIGTTIN")}
        {GETC}
        mv    s4, a0
        lw    s5, c_hits
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
        {GETC}
        li    t0, 1000
        mul   t0, s5, t0
        add   a1, a0, t0
        li    t0, 100000
        mul   t0, s4, t0
        add   a1, a1, t0
        {EXIT_A1}"""
    )
    init = report(
        *BACKGROUND,
        SPAWN,
        "li a0, SYS_RECV\n        sys",
        "CALL_CONSOLE\n        li a2, CN_FOREGROUND\n        mv a3, s1\n        sys",
        "li a0, SYS_SEND\n        mv a1, s1\n        li a2, 1\n        sys",
        both(waitpid()),
    )
    result = run_kernel(init, reader, input="x", console=True, harts=harts)
    code = L["E_INTR"] * 100_000 + 1000 + ord("x")
    assert said(result)[-2:] == [L["WAIT_EXITED"], code], result.console


@HARTS
def test_a_reading_thread_blocking_sigttin_gets_e_io_though_its_sibling_does_not(
    harts,
):
    # The reader's second thread blocks SIGTTIN and reads; its first,
    # which does not block it, waits to join it. Proc names the reading
    # thread's own mask, so the read is answered E_IO and nothing is sent:
    # sent, SIGTTIN would stop the process through the first thread.
    reader = f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, t_read
        li    a2, V_USER - 3000
        li    a3, 0
        li    a4, 0
        sys
        mv    a1, a0
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
        {EXIT_A1}
t_read:
        {sigmask("SIG_BLOCK", SIGTTIN_BIT)}
        {GETC}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""
    init = report(*BACKGROUND, SPAWN, both(waitpid()), kill("SIGKILL"))
    result = run_kernel(init, reader, console=True, harts=harts)
    assert said(result)[-3:-1] == [L["WAIT_EXITED"], L["E_IO"]], result.console


def send_to(pid: str, value: str) -> str:
    """Send `value` (a register) to process `pid` (a register or a number)."""
    load = "li" if pid.lstrip("-").isdigit() else "mv"
    return (
        f"li a0, SYS_SEND\n        {load} a1, {pid}\n        mv a2, {value}\n"
        "        sys"
    )


def orphaned(group: str) -> str:
    """a0 = orphaned(group), group a register."""
    return f"li a0, SYS_ORPHANED\n        mv a1, {group}\n        sys"


def parent_of_self(reg: str) -> str:
    """reg = this process's PI_PARENT (s0 its pid, data=PINFO)."""
    return (
        "li a0, SYS_PROC\n        mv a1, s0\n        la a2, pinfo\n        sys\n"
        f"        lw {reg}, pinfo + PI_PARENT"
    )


@HARTS
def test_a_background_reader_in_an_orphaned_group_gets_e_io_and_is_not_stopped(harts):
    # Program 1 starts program 2 in a group of its own and ends once told:
    # the group then has nobody outside it to set it going (POSIX's
    # orphaned group), so a background read is answered E_IO and no
    # SIGTTIN is sent, which would stop the reader for good (#180). The
    # reader tells init what orphaned says of its group while its parent
    # lives (0) and after (1), then the read's answer.
    parent = f"""
        {setpgrp("PGRP_CHILDREN", "PGRP_NEW")}
        {spawn_to("s1", 2)}
        li    a0, SYS_RECV
        sys
        li    a1, 0
        {EXIT_A1}"""
    reader = f"""
        .gp   USER_GP
        li    a0, SYS_GETPID
        sys
        mv    s0, a0
        li    a0, SYS_GETPGRP
        li    a1, FOR_SELF
        sys
        mv    s3, a0
        {orphaned("s3")}
        mv    s2, a0
        {send_to("0", "s2")}
        {parent_of_self("s1")}
        {send_to("s1", "s1")}
1:      {parent_of_self("t0")}
        bgez  t0, 1b
        {orphaned("s3")}
        mv    s2, a0
        {send_to("0", "s2")}
        {GETC}
        mv    s2, a0
        {send_to("0", "s2")}
        li    a1, 0
        {EXIT_A1}
{PINFO}"""
    init = report(BACKGROUND[0], SPAWN, RECV_WORD, RECV_WORD, RECV_WORD, wait_for("s1"))
    result = run_kernel(init, parent, reader, console=True, harts=harts)
    assert said(result)[2:5] == [0, 1, L["E_IO"]], result.console


def test_orphaned_refuses_a_group_out_of_range_and_names_an_empty_one():
    # Init's group (0) is its own: init has no parent, and its children's
    # is init, inside it, so it is orphaned; group 5 has nobody in it.
    init = report(
        "li s0, NPROC\n" + orphaned("s0"),
        "li s0, -1\n" + orphaned("s0"),
        "li s0, 5\n" + orphaned("s0"),
        "li s0, 0\n" + orphaned("s0"),
    )
    result = run_kernel(init)
    assert said(result) == [L["E_INVAL"], L["E_INVAL"], L["E_NOPROC"], 1], (
        result.console
    )


SLEEPER = "1:      li a0, SYS_RECV\n        sys\n        j 1b"


def in_thread(*calls: str) -> tuple[str, str]:
    """A step that does the calls in a thread of the program, leaving each
    a0 in t_got, and the thread's code."""
    body = "".join(
        f"        {c}\n        la    t0, t_got\n        sw    a0, {3 * i}(t0)\n"
        for i, c in enumerate(calls)
    )
    step = thread("t_do") + "\n        mv    s8, a0\n        " + join("s8")
    data = (
        f"t_do:\n{body}        li a0, SYS_TEXIT\n        li a1, 0\n        sys\n"
        f"        .align 1\nt_got:  .words {len(calls)}\n"
    )
    return step, data


def got(i: int) -> str:
    return f"la    t0, t_got\n        lw    a0, {3 * i}(t0)"


def test_a_threads_children_and_group_are_its_processs():
    # Init's child, seen from init's thread: it may put it in a group, choose
    # for the children to come, signal its group, and wait for it.
    step, data = in_thread(
        "li s0, PGRP_NEW\n" + setpgrp_r("s1", "s0"),
        setpgrp("PGRP_CHILDREN", "PGRP_NEW"),
        getpgrp("s1"),
        f"{setpgrp('FOR_SELF', '1')}\n        li s0, FOR_SELF\n        "
        + getpgrp("s0"),
        killpg("s1", "0"),
        kill("SIGSTOP"),
        waitpid(),
        kill("SIGKILL"),
        wait_for("s1"),
        setpgrp("FOR_SELF", "PGRP_NEW"),
    )
    program = report(
        "        la    t0, t_pid\n        sw    zero, 0(t0)\n"
        + SPAWN
        + "\n        la    t0, t_pid\n        sw    a0, 0(t0)",
        step,
        *[got(i) for i in range(10)],
        spawn_to("s4"),
        getpgrp("s4"),
        "li s0, FOR_SELF\n" + getpgrp("s0"),
        data=data.replace(
            "t_do:\n", "t_do:   la    t0, t_pid\n        lw    s1, 0(t0)\n"
        )
        + "t_pid:  .word 0\n",
    )
    result = run_kernel(program, SLEEPER)
    a = said(result)
    assert a[2:12] == [
        0,
        0,
        1,
        1,  # init in its child's
        0,
        L["KILL_STOPPED"],
        L["WAIT_STOPPED"],
        0,
        L["WAIT_KILLED"],
        0,
    ], result.console
    assert a[12] == a[13], result.console  # it leads its own group
    assert a[14] == 0


def test_setpgrp_says_why_it_refuses():
    program = report(
        SPAWN,
        spawn_to("s3", 2),
        "1:" + state("s3") + "\n        li    t0, ST_ZOMBIE\n        bne   a0, t0, 1b",
        "li s0, PGRP_NEW\n" + setpgrp_r("s3", "s0"),  # it has ended
        setpgrp("9", "PGRP_NEW"),  # nobody
        setpgrp("NPROC", "PGRP_NEW"),
        setpgrp("FOR_SELF", "9"),  # a group with nobody in it
        setpgrp("FOR_SELF", "NPROC"),
        setpgrp("FOR_SELF", "-9"),
        setpgrp("PGRP_CHILDREN", "9"),
        setpgrp("PGRP_CHILDREN", "NPROC"),
        setpgrp("PGRP_CHILDREN", "PGRP_SAME", 2),
        setpgrp("PGRP_CHILDREN", "PGRP_SAME", -1),
        setpgrp("PGRP_RELEASE", "NPROC"),
        setpgrp("PGRP_RELEASE", "-1"),
        "li s0, 0\n" + setpgrp_r("s0", "s0"),  # itself by number, as it is
        setpgrp_r("s1", "s1"),  # the child, a group of its own by number
        getpgrp("s1"),
        setpgrp("PGRP_CHILDREN", "PGRP_NEW"),
        setpgrp("PGRP_CHILDREN", "PGRP_SAME"),
        spawn_to("s4"),
        getpgrp("s4"),
        "li s0, NPROC\n" + getpgrp("s0"),
        "li s0, 9\n" + getpgrp("s0"),
        getpgrp("s3"),  # ended
        kill("SIGKILL"),
        kill("SIGKILL", "s4"),
        data=PINFO,
    )
    result = run_kernel(program, SLEEPER, f"li a1, 0\n        {EXIT_A1}")
    nochild, inval, perm = L["E_NOCHILD"], L["E_INVAL"], L["E_PERM"]
    assert said(result)[3:] == [
        nochild,
        nochild,
        nochild,
        perm,
        inval,
        inval,
        perm,
        inval,
        inval,
        inval,
        inval,
        inval,
        0,
        0,
        1,
        0,
        0,
        3,
        0,
        *[L["E_NOPROC"]] * 3,
        0,
        0,
    ], result.console


def killpg_for(group: str, sig: str, on_behalf: str) -> str:
    return killpg(group, sig).replace("FOR_SELF", on_behalf)


def test_killpg_says_what_the_signal_did_to_the_group():
    # Program 1 ignores SIGTSTP, program 2 does not: whichever comes first,
    # one that stopped is what killpg says.
    ignores = (
        f"{action('SIGTSTP', 'SIG_IGN')}\n        li a0, SYS_SEND\n        li a1, 0\n"
        f"        sys\n{SLEEPER}"
    )
    program = report(
        setpgrp("PGRP_CHILDREN", "PGRP_NEW"),
        spawn_to("s1", 1) + "\n        " + RECV_WORD + "\n        li a0, 0",
        "li a0, SYS_SETPGRP\n        li a1, PGRP_CHILDREN\n        mv a2, s1\n"
        "        li a3, 0\n        sys",
        killpg("s1", "SIGTSTP"),  # only the one that ignores it
        killpg("s1", "0"),
        spawn_to("s3", 2),
        killpg("s1", "SIGTSTP"),  # and one after it that stops
        spawn_to("s4", 1) + "\n        " + RECV_WORD + "\n        li a0, 0",
        kill("SIGCONT", "s3"),
        killpg("s1", "SIGTSTP"),  # and one after that ignores it
        killpg("s1", "-1"),
        killpg("s1", "NSIG"),
        "li s0, NPROC\n" + killpg("s0", "0"),
        "li s0, -1\n" + killpg("s0", "0"),
        "li s0, 9\n" + killpg("s0", "0"),  # nobody in it
        "li s0, 0\n" + killpg("s0", "0"),  # init's own: none below it
        killpg_for("s0", "SIGTERM", "KILL_ANY"),  # nor init itself
        killpg_for("s1", "0", "0"),  # for itself by number: not a driver
        killpg_for("s1", "0", "KILL_ANY"),
        killpg("s1", "SIGKILL"),
    )
    result = run_kernel(program, ignores, SLEEPER)
    caught, stopped = L["KILL_CAUGHT"], L["KILL_STOPPED"]
    assert said(result) == [
        0,
        0,
        0,
        caught,
        0,
        2,
        stopped,
        0,
        caught,
        stopped,
        *[L["E_INVAL"]] * 4,
        L["E_NOPROC"],
        L["E_NOPROC"],
        L["E_NOPROC"],
        L["E_PERM"],
        0,
        0,
    ], result.console


@pytest.mark.parametrize("source", [1, L["NSRC"]])
def test_a_driver_of_any_device_signals_for_another(source):
    # Program 1 starts program 2; init, which drives a device, signals 2 for
    # 1, alone and as a group, though it is not init's child.
    parent = (
        f"{spawn_to('s1', 2)}\n        li a0, SYS_SEND\n        mv a2, s1\n"
        f"        li a1, 0\n        sys\n{SLEEPER}"
    )
    program = report(
        SPAWN,
        RECV_WORD + "\n        mv    s3, a0",
        "li s0, 0\n" + killpg_for("s0", "0", "1"),
        f"li a0, SYS_DRIVE\n        li a1, {source}\n        sys",
        kill("0", "s3"),  # not its child
        kill("0", "s3", "1"),
        kill("0", "s1", "1"),  # nor 1's own
        "li s0, 0\n" + killpg_for("s0", "0", "1"),
        killpg_for("s0", "0", "2"),  # 2 has none below it
        killpg_for("s0", "0", "NPROC"),
        killpg_for("s0", "0", "-9"),
        kill("SIGSTOP", "s3", "1"),
        kill("SIGKILL", "s3", "KILL_ANY"),
        kill("SIGKILL"),
    )
    result = run_kernel(program, parent, SLEEPER)
    assert said(result) == [
        1,
        2,
        L["E_PERM"],
        0,
        L["E_NOCHILD"],
        0,
        L["E_NOCHILD"],
        0,
        L["E_NOPROC"],
        L["E_INVAL"],
        L["E_INVAL"],
        L["KILL_STOPPED"],
        0,
        0,
    ], result.console


def test_kill_refuses_what_it_should_and_says_a_child_had_ended():
    program = report(
        thread("t_spin") + "\n        mv    s3, a0",
        SPAWN,
        "1:" + state() + "\n        li    t0, ST_ZOMBIE\n        bne   a0, t0, 1b",
        kill("-1"),
        kill("NSIG"),
        kill("SIGKILL"),
        kill("0"),
        "li s0, 9\n" + kill("0", "s0", "KILL_ANY"),
        kill("0", "s1", "KILL_ANY"),  # ended
        "li s0, NPROC\n" + kill("0", "s0", "KILL_ANY"),
        "li s0, 0\n" + kill("0", "s0", "KILL_ANY"),
        kill("0", "s3", "KILL_ANY"),  # init's thread
        spawn_to("s1", 2),
        kill("0"),
        kill("SIGKILL"),
        data=PINFO + "t_spin: j t_spin\n",
    )
    result = run_kernel(program, f"li a1, 0\n        {EXIT_A1}", SLEEPER)
    noproc, perm = L["E_NOPROC"], L["E_PERM"]
    assert said(result)[3:] == [
        L["E_INVAL"],
        L["E_INVAL"],
        L["KILL_ENDED"],
        L["KILL_ENDED"],
        noproc,
        noproc,
        noproc,
        perm,
        perm,
        3,
        0,
        0,
    ], result.console


def test_a_signal_to_a_thread_reaches_its_process():
    prog = (
        f"{thread('c_spin')}\n        li a0, SYS_SEND\n        li a1, 0\n        sys\n"
        "c_spin: j c_spin"
    )
    program = report(
        SPAWN,
        RECV_WORD + "\n        li    s3, 2\n        li    a0, 0",
        kill("SIGSTOP", "s3", "KILL_ANY"),
        both(waitpid()),
        state(),
        kill("SIGKILL", "s3", "KILL_ANY"),
        both(wait_for("s1")),
        data=PINFO,
    )
    result = run_kernel(program, prog)
    assert said(result) == [
        1,
        0,
        L["KILL_STOPPED"],
        L["WAIT_STOPPED"],
        L["SIGSTOP"],
        L["ST_STOPPED"],
        0,
        L["WAIT_KILLED"],
        L["SIGKILL"],
    ], result.console


# The start of a thread of init: s1 = its argument, init's child. Its until_waits
# goes on once process or thread pid, init unless it says, sleeps in a wait.
WATCH = "t_do:   mv    s1, a0\n"


def until_waits(label: int, pid: int = 0) -> str:
    return f"""
        li    s3, {pid}
{label}:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s3
        la    a2, t_info
        sys
        lw    a0, t_info + PI_STATE
        li    t0, ST_WAIT
        bne   a0, t0, {label}b"""


T_INFO = """
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
        .align 1
t_info: .words PROCINFO / 3
"""


@pytest.mark.parametrize("waits_first", [False, True])
def test_waitpid_says_each_stop_once(waits_first):
    # The child stops before init waits, or while it does. The next waitpid
    # sleeps until init's thread, which waits for that, kills the child.
    stop = kill("SIGSTOP")
    data = (
        WATCH
        + (
            until_waits(1) + "\n        " + stop + until_waits(2)
            if waits_first
            else until_waits(1)
        )
        + "\n        "
        + kill("SIGKILL")
        + T_INFO
    )
    program = report(
        SPAWN,
        "li a0, 0" if waits_first else stop,
        thread("t_do", "mv a3, s1"),
        both(waitpid()),
        both(waitpid()),
        data=data,
    )
    result = run_kernel(program, SLEEPER)
    assert said(result)[3:] == [
        L["WAIT_STOPPED"],
        L["SIGSTOP"],
        L["WAIT_KILLED"],
        L["SIGKILL"],
    ], result.console


def test_one_of_two_threads_that_wait_hears_of_a_stop():
    # Init and its thread 2 both wait for the child when thread 3 stops it. The
    # thread sleeps on until the child ends, and its code is what it heard.
    data = (
        f"t_wait: mv    s1, a0\n        {waitpid()}\n        mv    a1, a0\n"
        "        li    a0, SYS_TEXIT\n        sys\n"
        + WATCH
        + until_waits(1)
        + until_waits(2, 2)
        + "\n        "
        + kill("SIGSTOP")
        + T_INFO
    )
    program = report(
        SPAWN,
        thread("t_wait", "mv a3, s1") + "\n        mv    s8, a0",
        thread("t_do", "mv a3, s1"),
        both(waitpid()),
        kill("SIGKILL"),
        both(join("s8")),
        data=data,
    )
    result = run_kernel(program, SLEEPER)
    assert said(result) == [
        1,
        2,
        3,
        L["WAIT_STOPPED"],
        L["SIGSTOP"],
        0,
        0,
        L["WAIT_KILLED"],
    ], result.console


def test_waitpid_without_wait_untraced_sleeps_through_a_stop_before_it():
    data = WATCH + until_waits(1) + "\n        " + kill("SIGKILL") + T_INFO
    program = report(
        SPAWN,
        kill("SIGSTOP"),
        thread("t_do", "mv a3, s1"),
        both(waitpid("s1", "0")),
        data=data,
    )
    result = run_kernel(program, SLEEPER)
    assert said(result)[3:] == [L["WAIT_KILLED"], L["SIGKILL"]], result.console


def test_waitpid_of_a_child_that_stopped_and_then_ended_says_how_it_ended():
    program = report(
        SPAWN,
        kill("SIGSTOP"),
        kill("SIGKILL"),
        "1:" + state() + "\n        li    t0, ST_ZOMBIE\n        bne   a0, t0, 1b",
        both(waitpid()),
        data=PINFO,
    )
    result = run_kernel(program, SLEEPER)
    assert said(result)[4:] == [L["WAIT_KILLED"], L["SIGKILL"]], result.console


def test_a_stop_changes_nothing_in_a_thread_that_does_not_wait():
    # The thread's registers are those of a waitpid for the child, but it works:
    # they stay as they are. On one hart, where it is not running at the stop:
    # one that runs saves its registers over the record's at its next trap.
    data = """
t_do:   mv    a1, a0
        li    a0, SYS_WAITPID
        li    a2, WAIT_UNTRACED
1:      li    t0, SYS_WAITPID
        bne   a0, t0, 2f
        lw    t0, t_end
        beqz  t0, 1b
        li    a1, 0
        j     3f
2:      li    a1, 1
3:      li    a0, SYS_TEXIT
        sys
        .align 1
t_end:  .word 0
"""
    program = report(
        SPAWN,
        thread("t_do", "mv a3, s1") + "\n        mv    s8, a0",
        "li a0, SYS_YIELD\n        sys\n" * 3 + "        " + kill("SIGSTOP"),
        both(waitpid()),
        "li a0, SYS_YIELD\n        sys\n        li    t0, 1\n        la    t1, t_end\n"
        "        sw    t0, 0(t1)\n        " + both(join("s8")),
        kill("SIGKILL"),
        data=data,
    )
    result = run_kernel(program, SLEEPER, harts=1)
    assert said(result)[2:] == [
        L["KILL_STOPPED"],
        L["WAIT_STOPPED"],
        L["SIGSTOP"],
        0,
        0,
        0,
    ], result.console


def test_a_parent_is_sent_sigchld_when_its_child_stops():
    program = report(
        catch("SIGCHLD", "a_h"),
        SPAWN,
        "li a0, 0\n        lw    a0, a_n",
        kill("SIGSTOP"),
        "lw    a0, a_n",
        kill("SIGKILL"),
        data="""
a_h:    lw    t0, a_n
        addi  t0, t0, 1
        la    t1, a_n
        sw    t0, 0(t1)
        li    a0, SYS_SIGRETURN
        sys
        .align 1
a_n:    .word 0
""",
    )
    result = run_kernel(program, SLEEPER)
    assert said(result)[2:5] == [0, L["KILL_STOPPED"], 1], result.console


def test_a_stopped_orphan_that_ignores_sighup_goes_on():
    # Program 1 stops program 2 and ends; process 2 is nobody's child then.
    parent = f"""
        {spawn_to("s1", 2)}
        li    a0, SYS_RECV
        sys
        {kill("SIGSTOP")}
        li    a1, 0
        {EXIT_A1}"""
    ignores = f"""
        {action("SIGHUP", "SIG_IGN")}
        li    a0, SYS_SEND
        li    a1, 1
        sys
{SLEEPER}"""
    program = report(
        SPAWN,
        wait_for("s1"),
        "li s3, 2\n1:"
        + state("s3")
        + "\n        li    t0, ST_RECV\n        bne   a0, t0, 1b",
        kill("SIGKILL", "s3", "KILL_ANY"),
        data=PINFO,
    )
    result = run_kernel(program, parent, ignores)
    assert said(result) == [1, 0, L["ST_RECV"], 0], result.console


def test_a_parent_in_the_group_does_not_keep_it_from_being_orphaned():
    # Init's own group: init has no parent, and its child's is in the group.
    program = report(SPAWN, "li s0, 0\n" + orphaned("s0"), kill("SIGKILL"))
    result = run_kernel(program, SLEEPER)
    assert said(result) == [1, 1, 0], result.console


@pytest.mark.parametrize(
    "how, options",
    [("SYS_WAIT", "WAIT_UNTRACED"), ("SYS_WAITPID", "0")],  # wait takes none
)
def test_a_wait_without_wait_untraced_does_not_hear_of_a_stop(how, options):
    # Init's thread stops the child and sets it going while init waits for it,
    # and only then ends it.
    data = f"""
t_do:   mv    s1, a0
        li    s7, 20
1:      li    a0, SYS_YIELD
        sys
        addi  s7, s7, -1
        bnez  s7, 1b
        {kill("SIGSTOP")}
        {kill("SIGCONT")}
        {kill("SIGKILL")}
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
"""
    program = report(
        SPAWN,
        thread("t_do", "mv a3, s1") + "\n        mv s8, a0",
        both(f"li a0, {how}\n        mv a1, s1\n        li a2, {options}\n        sys"),
        join("s8"),
        data=data,
    )
    result = run_kernel(program, SLEEPER)
    assert said(result) == [1, 2, L["WAIT_KILLED"], L["SIGKILL"], 0], result.console


def test_a_wait_for_one_child_does_not_hear_of_anothers_stop():
    data = f"""
t_do:   li    s1, 2
        li    s7, 20
1:      li    a0, SYS_YIELD
        sys
        addi  s7, s7, -1
        bnez  s7, 1b
        {kill("SIGSTOP")}
        li    s1, 1
        {kill("SIGTSTP")}
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
"""
    program = report(
        SPAWN,
        spawn_to("s3"),
        thread("t_do") + "\n        mv s8, a0",
        both(waitpid()),
        both(waitpid("s3")),
        kill("SIGKILL", "s3"),
        kill("SIGKILL"),
        join("s8"),
        data=data,
    )
    result = run_kernel(program, SLEEPER)
    a = said(result)
    assert a[3:7] == [
        L["WAIT_STOPPED"],
        L["SIGTSTP"],
        L["WAIT_STOPPED"],
        L["SIGSTOP"],
    ], result.console


def test_a_release_reaches_only_the_callers_own():
    # Program 1 starts process 2 held, in a group of its own. Process 3, which
    # init starts from the same program, releases the group: process 2 is not
    # below it, and stays held. Init's release lets it go, a child's child.
    parent = f"""
        {setpgrp("PGRP_CHILDREN", "PGRP_NEW", 1)}
        {spawn_to("s1", 2)}
        li    a0, SYS_SEND
        li    a1, 0
        sys
{SLEEPER}"""
    prog = f"""
        li    a0, SYS_GETPID
        sys
        li    t0, 3
        beq   a0, t0, 2f
{SLEEPER}
2:      {setpgrp("PGRP_RELEASE", "2")}
        mv    a1, a0
        {EXIT_A1}"""
    program = report(
        SPAWN,
        RECV_WORD + "\n        li    s3, 2\n        li    a0, 0",
        state("s3"),
        spawn_to("s4", 2),
        both(wait_for("s4")),
        state("s3"),
        setpgrp("PGRP_RELEASE", "2"),
        "1:" + state("s3") + "\n        li    t0, ST_RECV\n        bne   a0, t0, 1b",
        killpg("s3", "SIGKILL"),
        kill("SIGKILL"),
        data=PINFO,
    )
    result = run_kernel(program, parent, prog)
    stopped = L["ST_STOPPED"]
    assert said(result) == [
        1,
        0,
        stopped,
        3,
        L["WAIT_EXITED"],
        0,
        stopped,
        0,
        L["ST_RECV"],
        0,
        0,
    ], result.console


def test_a_thread_waiting_hears_of_its_processs_child_and_another_does_not():
    # Init's thread waits for the second child and init for the first: the
    # second ends first, and its code goes to the thread.
    data = f"""
t_do:   li    s1, 2
        {wait_for("s1")}
        la    t0, t_got
        sw    a1, 0(t0)
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
        .align 1
t_got:  .word 0
"""
    prog = f"""
        li    a0, SYS_RECV
        sys
        {EXIT_A1}"""

    def send(pid: int) -> str:
        return (
            f"li a0, SYS_SEND\n        li a1, {pid}\n        li a2, {40 + pid}\n"
            "        sys"
        )

    program = report(
        SPAWN,
        spawn_to("s3"),
        thread("t_do") + "\n        mv    s8, a0",
        "li a0, SYS_YIELD\n        sys",
        send(2),
        join("s8"),
        "la    t0, t_got\n        lw    a0, 0(t0)",
        send(1),
        both(wait_for("s1")),
        data=data,
    )
    result = run_kernel(program, prog)
    assert said(result) == [1, 2, 3, 0, 0, 0, 42, 0, L["WAIT_EXITED"], 41], (
        result.console
    )


def test_a_child_joins_its_parents_group_whoever_leads_it():
    # Process 2 is in the group process 1 leads, and so is what it starts.
    prog = f"""
        li    a0, SYS_GETPID
        sys
        li    t0, 2
        bne   a0, t0, 2f
        {spawn_to("s1", 2)}
        li    a0, SYS_SEND
        li    a1, 0
        sys
2:
{SLEEPER}"""
    program = report(
        SPAWN,
        "li s0, PGRP_NEW\n" + setpgrp_r("s1", "s0"),
        setpgrp("PGRP_CHILDREN", "1"),
        spawn_to("s3"),
        RECV_WORD + "\n        li    s4, 3\n        li    a0, 0",
        getpgrp("s4"),
        killpg("s1", "SIGKILL"),
    )
    result = run_kernel(program, prog, SLEEPER)
    assert said(result) == [1, 0, 0, 2, 0, 1, 0], result.console


def test_neither_an_ended_process_nor_a_thread_is_in_a_group():
    # Program 1 leads a group and ends: nobody is in it, before init waits for
    # it or after. A thread's record names group 0, init's, but only init is in
    # that, which killpg for any process leaves alone.
    program = report(
        setpgrp("PGRP_CHILDREN", "PGRP_NEW"),
        SPAWN,
        "1:" + state() + "\n        li    t0, ST_ZOMBIE\n        bne   a0, t0, 1b",
        orphaned("s1"),
        killpg("s1", "0"),
        wait_for("s1"),
        orphaned("s1"),
        thread("t_spin"),
        "li s0, 0\n" + killpg_for("s0", "0", "KILL_ANY"),
        data=PINFO + "t_spin: j t_spin\n",
    )
    result = run_kernel(program, f"li a1, 0\n        {EXIT_A1}")
    ended, none = L["ST_ZOMBIE"], L["E_NOPROC"]
    assert said(result) == [0, 1, ended, none, none, 0, none, 2, none], result.console


@pytest.mark.parametrize("pid", ["1000000", "-1000000"])
def test_a_number_far_from_any_process_is_nobodys(pid):
    # As far out as this there is no memory to read a record from.
    program = report(
        f"li s0, {pid}\n" + wait_for("s0"),
        waitpid("s0"),
        kill("0", "s0"),
        kill("0", "s0", "KILL_ANY"),
        getpgrp("s0"),
        orphaned("s0"),
        killpg("s0", "0"),
        setpgrp(pid, "PGRP_NEW"),
        setpgrp("FOR_SELF", pid),
    )
    nobody, inval = L["E_NOPROC"], L["E_INVAL"]  # E_NOCHILD is the same number
    assert L["E_NOCHILD"] == nobody
    assert said(run_kernel(program)) == [*[nobody] * 5, inval, inval, nobody, inval]


def test_killpg_of_any_process_reaches_only_your_users():
    program = report(
        SPAWN,
        setpgrp_r("s1", "s1"),
        killpg_for("s1", "0", "KILL_ANY"),
        set_ids("SYS_SETUID", "5", "5", "5"),
        killpg_for("s1", "SIGKILL", "KILL_ANY"),
        "1:" + state() + "\n        li    t0, ST_RECV\n        bne   a0, t0, 1b",
        kill("SIGKILL"),  # its child all the same
        data=PINFO,
    )
    result = run_kernel(program, SLEEPER)
    assert said(result) == [1, 0, 0, 0, L["E_NOPROC"], L["ST_RECV"], 0], result.console


def test_a_process_may_not_join_a_strangers_group():
    # Program 2 is alone in its group; program 1, its sibling, names it.
    prog = f"""
        {setpgrp("FOR_SELF", "1")}
        mv    a1, a0
        {EXIT_A1}"""
    program = report(
        SPAWN,
        setpgrp_r("s1", "s1"),
        spawn_to("s3", 2),
        both(wait_for("s3")),
        kill("SIGKILL"),
    )
    result = run_kernel(program, SLEEPER, prog)
    assert said(result) == [1, 0, 2, L["WAIT_EXITED"], L["E_PERM"], 0], result.console


def test_a_thread_chooses_that_its_processs_children_start_held():
    step, data = in_thread(setpgrp("PGRP_CHILDREN", "PGRP_SAME", 1))
    program = report(
        step,
        SPAWN,
        "        li    a0, SYS_YIELD\n        sys",
        state(),
        kill("SIGKILL"),
        data=data + PINFO,
    )
    result = run_kernel(program, SLEEPER)
    assert said(result)[1:] == [2, 0, L["ST_STOPPED"], 0], result.console


def test_a_process_alone_in_its_group_may_still_name_it():
    program = report(
        SPAWN,
        setpgrp_r("s1", "s1"),
        "li s0, 0\n" + setpgrp_r("s1", "s0"),  # nobody but init is in group 0
        getpgrp("s1"),
        kill("SIGKILL"),
    )
    result = run_kernel(program, SLEEPER)
    assert said(result) == [1, 0, 0, 0, 0], result.console


# --- the shell -------------------------------------------------------------


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said_to(shell, typed: str) -> str:
    result = run_image(shell, input=typed, disk=bin_disk(), max_steps=60_000_000)
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_ctrl_z_stops_a_job_and_fg_sets_it_going_in_the_foreground(shell):
    out = said_to(shell, "upper\n" + CTRL_Z + "echo $?\njobs\nps\nfg %up\nxy\n")
    assert "[1]+ stopped  upper\n" in out
    assert "\n148\n" in out
    assert "[1]+ stopped  upper\n$ ps" in out
    assert re.search(r"\d+ +\d+ +\S+ +stopped .* upper\n", out), out
    assert "fg %up\nupper\nXY\n" in out


def test_bg_sets_a_job_going_and_it_stops_again_when_it_reads(shell):
    out = said_to(shell, "upper\n" + CTRL_Z + "bg\nwait %1\necho $?\nkill %1\njobs\n")
    assert "[1] upper &\n" in out
    assert re.search(r"\n14[89]\n", out), out  # stopped again (SIGTTIN)
    assert "[1] exit 143  upper\n" in out  # SIGTERM ended it


def test_a_background_job_that_reads_is_stopped(shell):
    out = said_to(shell, "upper &\nwait\nwait %1\necho $?\njobs\nkill -9 %%\n")
    assert "[1] stopped  upper\n" in out
    # 149 (SIGTTIN) if wait saw it stop, 148 (SIGTSTP, which the shell
    # takes it was) if the process table told the prompt first
    assert re.search(r"\n14[89]\n", out), out
    assert "[1]+ stopped  upper\n" in out


def test_ctrl_c_ends_every_program_of_a_pipeline(shell):
    typed = "upper | wc\n" + CTRL_C + "echo after\n"
    result = run_image(shell, input=typed, disk=bin_disk(), max_steps=60_000_000)
    assert result.exit_code == 0, result.console
    killed = re.findall(r"process \d+ killed", result.after_boot)
    assert len(killed) >= 2, result.console
    assert "after\n" in result.after_boot


def test_exit_warns_of_stopped_jobs_once(shell):
    out = said_to(shell, "upper\n" + CTRL_Z + "exit 0\nexit 0\necho not here\n")
    assert "sh: there are stopped jobs\n" in out
    assert "not here" not in out


def test_job_specs_name_jobs(shell):
    out = said_to(
        shell,
        "upper\n" + CTRL_Z + "wc &\nwait\njobs\nkill %-\nfg %9\nbg %nothing\n"
        "kill -9 %%\njobs\n",
    )
    assert "[2] stopped  wc\n" in out  # it read the console
    assert "[1]- stopped  upper\n[2]+ stopped  wc\n" in out
    assert "[1] exit 143  upper\n" in out
    assert "sh: fg: no such job: %9\n" in out
    assert "sh: bg: no such job: %nothing\n" in out


def test_sigterm_to_a_stopped_process_ends_it_without_sigcont():
    # A signal whose action ends the process does so at once, stopped or not.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {signal("SIGSTOP", "s1")}
        {until_state("s1", "ST_STOPPED")}
        {signal("SIGTERM", "s1")}
        {wait_for("s1")}
        mv    a1, a0                   # how it ended
        {EXIT}
{QPINFO}
"""
    assert run_kernel(init, "1:      j     1b").code_of(0) == L["WAIT_KILLED"]
