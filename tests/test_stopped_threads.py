"""A stopped process runs no user code (kernel/rust/trykern/src/signal.rs,
stop and renote): each of its threads parks the next time it would go
back to user mode, however it got into the kernel. A thread running on
another hart when the stop comes must not lose its note on the way: not
in sigmask, not in sigreturn, and a thread it starts then must not begin
without one (inherit_thread).

Program 1 makes passes, calling init, process 0, on each while its
process runs. Init answers a call, waits until the caller runs with its
answer, stops program 1 and waits for the stop to be reported. A thread
in user mode then runs at most until its next trap, where it parks;
after two time slices, init adds up the user-mode ticks (PI_CPU) of
every record but its own, and again six slices later. A rise is user
code run while the process was stopped. If there is none it sets
program 1 going and tries again, up to ROUNDS times, as where the stop
finds it varies. On one hart the stop always finds program 1 off the
hart, and it parks as it resumes; on three the stop can find it in user
mode, which is the case at issue. (The count is ticks, not messages: a
stopped process's calls may wait untaken.)"""

import pytest

from tests.kernel import run as run_kernel
from tests.kernel import wait_for
from tests.test_files import L, report, said
from tests.test_job_control import PINFO, both, waitpid
from tests.test_signals import SPAWN, kill

HARTS = pytest.mark.parametrize("harts", [1, 3])

ROUNDS = 9

# Program 1's words, named apart from init's (one program's labels are
# all the image's): its number, its passes, the proc buffer and a stack
# for its thread.
DATA = """
        .align 1
c_me:   .word 0
c_count: .word 0
c_info: .words PROCINFO / 3
        .zero 30
c_stack:
"""

GETPID = """
        li    a0, SYS_GETPID
        sys
        sw    a0, c_me"""

# A while in user mode with no trap, where the stop may find the thread,
# so that the next call it makes is the one under test: 500 to 4,000
# turns, by the count, so that each round's stop finds it at another
# point (how long init takes to stop it is the kernel's business).
SPIN = """
        lw    t0, c_count
        li    t1, 8
        rem   t0, t0, t1
        addi  t0, t0, 1
        li    t1, 500
        mul   t0, t0, t1
2:      addi  t0, t0, -1
        bnez  t0, 2b"""

# One pass: count it and ask proc for the process's state; unless that
# is ST_STOPPED, call init with the count. Leaves c_info + PI_STATE as
# proc gave it. (A thread that parks in proc comes back, once set going,
# with ST_STOPPED in hand, and calls on its next pass.)
PASS = """
        lw    t0, c_count
        addi  t0, t0, 1
        sw    t0, c_count
        li    a0, SYS_PROC
        lw    a1, c_me
        la    a2, c_info
        sys
        lw    t0, c_info + PI_STATE
        li    t1, ST_STOPPED
        beq   t0, t1, 9f
        li    a0, SYS_CALL
        li    a1, 0
        lw    a2, c_count
        li    a3, 0
        sys
9:"""

# Each pass calls sigmask, with the mask as it was.
BY_SIGMASK = f"""
        .gp   USER_GP
{GETPID}
1:
{SPIN}
        li    a0, SYS_SIGMASK
        li    a1, SIG_BLOCK
        li    a2, 0
        sys
{PASS}
        j     1b
{DATA}"""

# Each pass calls sigreturn: a SIGUSR1 to itself once, whose handler
# keeps the frame, and each sigreturn goes back to it, just after the
# kill, with the kill's registers.
BY_SIGRETURN = f"""
        .gp   USER_GP
{GETPID}
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, c_handler
        sys
        li    a0, SYS_KILL
        lw    a1, c_me
        li    a2, KILL_ANY             # itself, which FOR_SELF does not reach
        li    a3, SIGUSR1
        sys
{PASS}
{SPIN}
        li    a0, SYS_SIGRETURN
        lw    a1, c_frame
        sys
c_handler:
        sw    a1, c_frame
        li    a0, SYS_SIGRETURN
        sys
        .align 1
c_frame: .word 0
{DATA}"""

# No sigmask and no sigreturn: the first thread spends a while in user
# mode, starts a thread and joins it, over and over. The thread makes a
# pass, more while the process is stopped, and ends. A stop that
# finds the first thread in user mode parks it at the thread call; the
# new thread is what may run on.
BY_NEW_THREAD = f"""
        .gp   USER_GP
{GETPID}
1:
{SPIN}
        li    a0, SYS_THREAD
        la    a1, c_worker
        la    a2, c_stack
        li    a3, 0
        li    a4, 0
        sys
        mv    a1, a0
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
        j     1b
c_worker:
{PASS}
        lw    t0, c_info + PI_STATE
        li    t1, ST_STOPPED
        beq   t0, t1, c_worker
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
{DATA}"""

# Init's rounds (data=PINFO + SUM). a0 = 1 if program 1 ran user code
# while stopped in the round that ended them, else 0; s8 the rounds
# left; a0 = -1 if waitpid did not report the stop.
STOPS = f"""
        li    s8, {ROUNDS}
1:      li    a0, SYS_RECEIVE          # a call: program 1 is making passes
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s6, a0
        li    a0, SYS_REPLY
        mv    a1, s6
        li    a2, 0
        sys
i_poll: li    a0, SYS_PROC             # until the caller runs with its answer
        mv    a1, s6                   # (or has ended, or called again)
        la    a2, pinfo
        sys
        bnez  a0, 3f
        lw    t0, pinfo + PI_STATE
        li    t1, ST_REPLY
        beq   t0, t1, 2f
        li    t1, ST_READY
        bne   t0, t1, 3f
2:      li    a0, SYS_YIELD
        sys
        j     i_poll
3:      {kill("SIGSTOP")}
        {waitpid()}
        li    t0, WAIT_STOPPED
        bne   a0, t0, 9f
        li    a0, 2
        call  slices
        call  sum
        mv    s3, a0
        li    a0, 6
        call  slices
        call  sum
        li    s4, 0
        bge   s3, a0, 4f
        li    s4, 1                    # it ran while stopped
4:      addi  s8, s8, -1
        bnez  s4, 8f
        beqz  s8, 8f
        {kill("SIGCONT")}
        j     1b
9:      li    s4, -1
8:      mv    a0, s4"""

SUM = """
# slices: let a0 time slices go by, answering any call meanwhile.
slices: li    t0, QUANTUM
        mul   t0, a0, t0
        csrr  a1, time
        add   a1, a1, t0
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 2f
        li    t0, NOTE_ALARM
        bne   a1, t0, 1b
        ret
2:      mv    a1, a0
        li    a0, SYS_REPLY
        li    a2, 0
        sys
        j     1b

# sum: a0 = the user-mode ticks of every record but init's.
sum:    li    t3, 1
        li    t4, 0
1:      li    a0, SYS_PROC
        mv    a1, t3
        la    a2, pinfo
        sys
        bnez  a0, 2f                   # a free slot
        lw    t0, pinfo + PI_CPU
        add   t4, t4, t0
2:      addi  t3, t3, 1
        li    t0, NPROC
        blt   t3, t0, 1b
        mv    a0, t4
        ret
"""


def ran_while_stopped(program: str, harts: int) -> int:
    """1 if program 1 ran user code while stopped, else 0."""
    init = report(
        SPAWN,
        STOPS,
        "mv a0, s8",
        kill("SIGKILL"),
        both(wait_for("s1")),
        data=PINFO + SUM,
    )
    result = run_kernel(init, program, harts=harts)
    got = said(result)
    assert got[0] == 1 and got[3:] == [0, L["WAIT_KILLED"], L["SIGKILL"]], (
        result.console
    )
    return got[1]


@HARTS
def test_a_thread_that_calls_sigmask_while_its_process_stops_parks(harts):
    assert ran_while_stopped(BY_SIGMASK, harts) == 0


@HARTS
def test_a_thread_that_calls_sigreturn_while_its_process_stops_parks(harts):
    assert ran_while_stopped(BY_SIGRETURN, harts) == 0


@HARTS
def test_a_thread_started_while_its_process_stops_parks(harts):
    assert ran_while_stopped(BY_NEW_THREAD, harts) == 0
