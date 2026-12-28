"""A caught signal that a busy thread lets in (tryst/kernel/signal.tst,
post): the thread is running or ready, so it takes the signal
on its way back to user mode, and post neither wakes a sleeper nor tells
a server. If that thread then blocks the signal (sigmask, or sigreturn
putting back a mask) or ends (thread_exit) before it takes it, the
others must be told then, as post would have told them: a sibling held
in a server is named in a NOTE_INTR, and the handler runs.

The case needs the busy thread in user mode on another hart while the
signal is sent, so the machine has three. Init is the server. Program 1
is the client, pid 1: its first thread, which blocks SIGUSR1, starts
thread B, which lets it in and calls init, and once init holds B's call,
thread A, which lets it in, calls init. Once answered, A spins in user
mode until GO ticks have passed, then makes the call under test. Init
waits until A runs and sends SIGUSR1 at once, at least GO_LEAD before
A's moment (it reads the moment back to check, and says LATE if not):
A is in user mode, with no trap, from before the signal to the call,
which waits for the kernel lock until post is done. The guard times
when the kill starts, not when it takes the lock: a lock that let a
later taker win could in principle put A's call first, and the test
would then pass on a broken kernel. The kernel's lr/sc lock and the
1,000-tick guard against a lead of about 2,500 make that remote, not
impossible. The order rests on
the clock because post walks the table for a process with threads, and
took about 18,000 ticks here, longer than a time slice: no message sent
after it could reach A before a timer trap let A take the signal
itself, and the clock is the one thing A can watch without a trap.
Init then receives, with an alarm so that a notice that never
comes cannot hang the run: a NOTE_INTR naming B, or the alarm. It
answers B's call E_INTR either way.

The client's code is B's result * 100 + the handler's runs * 10 + who
ran it: 1 for B, 2 for A, 4 for C, 3 for another, 0 for nobody, + 1,000
if C's recv returned E_INTR."""

import pytest

from tests.kernel import run as run_kernel
from tests.kernel import wait_for
from tests.test_files import L, report, said
from tests.test_held_signals import (
    SERVE_ONE,
    call_from,
    go,
    got,
    notice,
    reply_and_exit,
    server_call,
    threaded_client,
    threaded_init,
)
from tests.test_held_signals import (
    TAKE as HOLD,
)
from tests.test_pipes import PINFO
from tests.test_signals import catch, kill, sigmask

USR1 = "1024"

# The threads' stacks.
A_STACK = "V_USER - 6000"
B_STACK = "V_USER - 3000"
C_STACK = "V_USER - 9000"

# Thread C, started first when there is a sleeper: it lets the signal in
# and sleeps in recv, a wait a signal may cut short.
SLEEPER = f"""li    a0, SYS_THREAD
        la    a1, k_c
        li    a2, {C_STACK}
        li    a3, 0
        li    a4, 0
        sys
        sw    a0, k_ctid
        mv    s1, a0
1:      li    a0, SYS_YIELD            # until it sleeps
        sys
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, k_info
        sys
        lw    t0, k_info + PI_STATE
        li    t1, ST_RECV
        bne   t0, t1, 1b"""


# A child for A to wait for, made before the threads so that no trap of A's
# comes between the signal and its call. It never ends.
SPAWN_KID = """li    a0, SYS_SPAWN
        li    a1, 2
        sys
        sw    a0, k_kid"""
KID = """
        .gp   USER_GP
1:      li    a0, SYS_RECV
        sys
        j     1b"""


def client(a: str, sleeper: bool = False, child: bool = False) -> str:
    """Program 1, with thread A's code a (then it ends); with sleeper,
    first a thread C that lets the signal in and sleeps in recv; with
    child, first a child, program 2, whose number is in k_kid."""
    return f"""
        .gp   USER_GP
        {catch("SIGUSR1", "k_h")}
        {sigmask("SIG_BLOCK", USR1)}
        {SPAWN_KID if child else ""}
        {SLEEPER if sleeper else ""}
        li    a0, SYS_THREAD
        la    a1, k_b
        li    a2, {B_STACK}
        li    a3, 0
        li    a4, 0
        sys
        mv    s1, a0
        sw    s1, k_btid
1:      li    a0, SYS_YIELD            # until init holds B's call
        sys
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, k_info
        sys
        lw    t0, k_info + PI_STATE
        li    t1, ST_REPLY
        bne   t0, t1, 1b
        li    a0, SYS_THREAD
        la    a1, k_a
        li    a2, {A_STACK}
        li    a3, 0
        li    a4, 0
        sys
        mv    s2, a0
        sw    s2, k_atid
        li    a0, SYS_JOIN
        mv    a1, s2
        li    a2, JOIN_WAIT
        sys
        li    a0, SYS_JOIN
        mv    a1, s1
        li    a2, JOIN_WAIT
        sys
        lw    a1, k_ctid
        beqz  a1, 1f
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
1:      lw    t0, k_bres               # the code
        li    t1, 100
        mul   s3, t0, t1
        lw    t0, k_hits
        li    t1, 10
        mul   t0, t0, t1
        add   s3, s3, t0
        lw    t0, k_who
        li    t2, 0
        beqz  t0, 2f
        li    t2, 3
        lw    t1, k_btid
        bne   t0, t1, 3f
        li    t2, 1
3:      lw    t1, k_atid
        bne   t0, t1, 3f
        li    t2, 2
3:      lw    t1, k_ctid
        bne   t0, t1, 2f
        li    t2, 4
2:      add   s3, s3, t2
        lw    t0, k_cres
        li    t1, E_INTR
        bne   t0, t1, 2f
        addi  s3, s3, 1000
2:      mv    a1, s3
        li    a0, SYS_EXIT
        sys

k_b:    {sigmask("SIG_UNBLOCK", USR1)}
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 1
        li    a3, 0
        sys
        sw    a0, k_bres
        li    a0, SYS_TEXIT
        li    a1, 0
        sys

k_c:    {sigmask("SIG_UNBLOCK", USR1)}
        li    a0, SYS_RECV
        sys
        sw    a0, k_cres
        li    a0, SYS_TEXIT
        li    a1, 0
        sys

k_a:    {sigmask("SIG_UNBLOCK", USR1)}
{a}
        li    a0, SYS_TEXIT
        li    a1, 0
        sys

k_h:    mv    s8, a1
        li    t0, SIGUSR2              # the one entry of every caught signal
        beq   a0, t0, k_h2
        li    a0, SYS_GETTID
        sys
        sw    a0, k_who
        lw    t0, k_hits
        addi  t0, t0, 1
        sw    t0, k_hits
        li    a0, SYS_SIGRETURN
        mv    a1, s8
        sys

k_h2:   li    t0, {USR1}               # SIGUSR2 (BY_SIGRETURN)
        sw    t0, SF_MASK(s8)
{CALL_AND_SPIN}
        li    a0, SYS_SIGRETURN
        mv    a1, s8
        sys
        .align 1
k_btid: .word 0
k_atid: .word 0
k_bres: .word 0
k_hits: .word 0
k_who:  .word 0
k_go:   .word 0
k_ctid: .word 0
k_cres: .word 0
k_kid:  .word 0
k_info: .words PROCINFO / 3
k_nm:   .string "none"
"""


# A traps GO ticks after it is back in user mode, well within its slice:
# 3,000 short of QUANTUM, named so in the program, so that a shorter slice
# shortens GO too rather than eating the slack (Granny measured passes up
# to 9,500 at QUANTUM 10,000). Init's kill must start at least GO_LEAD
# before that, so that it holds the kernel lock when A traps, and post
# (thousands of ticks here) is still going; the lead measured 2,400 to
# 2,600.
GO = "QUANTUM - 3000"
GO_LEAD = 1000
LATE = 99

# Thread A: call init, then spin in user mode, with no trap, until GO
# ticks after it got back (k_go keeps when).
CALL_AND_SPIN = f"""
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 2
        li    a3, 0
        sys
        csrr  t0, time
        li    t1, {GO}
        add   t1, t0, t1
        sw    t1, k_go
4:      csrr  t0, time
        blt   t0, t1, 4b"""

# A blocks the signal by sigmask, then ends.
BY_SIGMASK = CALL_AND_SPIN + f"\n        {sigmask('SIG_BLOCK', USR1)}"

# A ends with the signal let in.
BY_EXIT = CALL_AND_SPIN

# A blocks it by sigreturn: it sends itself SIGUSR2 first, and its
# handler (k_h2) puts SIGUSR1 in the frame's mask, calls init and spins
# there, then goes back, blocking SIGUSR1 as it does.
BY_SIGRETURN = """
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR2
        li    a2, SIG_CATCH
        la    a3, k_h
        sys
        li    a0, SYS_GETPID
        sys
        mv    a1, a0
        li    a0, SYS_KILL
        li    a2, KILL_ANY
        li    a3, SIGUSR2
        sys
"""


TAKE = """
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b"""

# Receive until a notice that is neither an ending nor a closed handle
# (a thread's end is told to every server), at most nine times.
NOTICE = f"""
        li    s7, 9
1:      {got("s5")}
        li    t0, FROM_KERNEL
        bne   a0, t0, 2f
        li    t0, NOTE_ENDED
        bne   a1, t0, 2f
        addi  s7, s7, -1
        bnez  s7, 1b
2:      sub   a0, s5, s3               # of B, whose slot is not fixed"""

INIT = report(
    "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
    TAKE + "\n        mv s3, a0\n        mv a0, a1",  # B's call: its w1, 1
    TAKE + "\n        mv s4, a0\n        mv a0, a1",  # A's call: its w1, 2
    # Answer A, wait until it runs, and send the signal at once: printing
    # takes longer than a time slice. a0 = kill's result, or LATE if the
    # kill did not start GO_LEAD before A's moment (read back through B,
    # held), too close to be sure the kill holds the lock first.
    """li    a0, SYS_REPLY
        mv    a1, s4
        li    a2, 0
        sys
1:      li    a0, SYS_PROC             # until A runs
        mv    a1, s4
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, ST_RUNNING
        bne   t0, t1, 1b
        csrr  s5, time
        """
    + kill("SIGUSR1")
    + f"""
        mv    s6, a0
        li    a0, SYS_COPYIN
        mv    a1, s3
        li    a2, k_go - 1             # a word's trytes, from its first
        la    a3, i_go - 1
        li    a4, 3
        sys
        lw    t0, i_go
        sub   t0, t0, s5
        li    t1, {GO_LEAD}
        mv    a0, s6
        bge   t0, t1, 3f
        li    a0, {LATE}
3:""",
    """csrr  a1, time
        li    t0, 40 * QUANTUM
        add   a1, a1, t0
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys"""
    + NOTICE,
    "li a0, SYS_REPLY\n        mv a1, s3\n        li a2, E_INTR\n        sys",
    wait_for("s1") + "\n        mv a0, a1",
    data=PINFO + "i_go:   .word 0\n",
)


def outcome(a: str, harts: int) -> list[int]:
    return said(run_kernel(INIT, client(a), harts=harts))


# Three harts only: on one, A is never running while init sends.
@pytest.mark.parametrize("harts", [3])
@pytest.mark.parametrize(
    "a", [BY_SIGMASK, BY_SIGRETURN, BY_EXIT], ids=["sigmask", "sigreturn", "exit"]
)
def test_a_busy_thread_that_gives_a_signal_up_tells_the_others(a, harts):
    got = outcome(a, harts)
    # A must not have taken the signal itself: the case is that it gave
    # it up, not that it ran the handler.
    assert got[-1] % 10 != 2, got
    assert got == [
        *(1, 1, 2, L["KILL_CAUGHT"]),
        notice("NOTE_INTR", 0),
        *(0, L["E_INTR"] * 100 + 11),
    ]


@pytest.mark.parametrize("harts", [3])
def test_a_busy_thread_that_gives_a_signal_up_wakes_a_sleeper(harts):
    # As post would: a thread in a wait a signal may cut short is woken
    # with E_INTR and runs the handler, and no server is told (init's
    # alarm comes; it answers B E_INTR anyway, which is still true).
    got = said(run_kernel(INIT, client(BY_SIGMASK, sleeper=True), harts=harts))
    # The alarm's notice, less B's slot (NOTICE takes it off for B's
    # NOTE_INTR): no server was told.
    alarm, got[4] = got[4], 0
    assert 0 < notice("NOTE_ALARM", 0) - alarm < L["NPROC"], got
    assert got == [
        *(1, 1, 2, L["KILL_CAUGHT"], 0),
        *(0, 1000 + L["E_INTR"] * 100 + 14),
    ]


# Each call that sleeps, made by A with the signal waiting and not yet taken
# (its a0 stored in k_cres): the sleep looks at its signals before its lock
# goes (signal::interrupt_sleeper, design 5.2), so the call gives E_INTR and A
# runs the handler, where sleeping it would never hear of it.
SLEEPS = {
    "recv": ["li    a0, SYS_RECV"],
    # Queued at init (ST_CALL): readying it unmarks init's calling set, so the
    # sleep holds init's lock as well as A's. Init's receive then finds no
    # call of A's, only its alarm.
    "call": ["li    a0, SYS_CALL", "li    a1, 0", "li    a2, 3", "li    a3, 0"],
    "receive": ["li    a0, SYS_RECEIVE"],
    # k_ctid is 0: there is no thread C.
    "futex": [
        "li    a0, SYS_FUTEX",
        "la    a1, k_ctid",
        "li    a2, FUTEX_WAIT_WORD",
        "li    a3, 0",
    ],
    # B is held in init's call, so it has not ended.
    "join": ["li    a0, SYS_JOIN", "lw    a1, k_btid", "li    a2, JOIN_WAIT"],
    # The time's high word 1: far off.
    "sleep": ["li    a0, SYS_SLEEP", "li    a1, 0", "li    a2, 1"],
    # Its child never ends.
    "wait": ["li    a0, SYS_WAIT", "lw    a1, k_kid"],
    # Nobody registers "none".
    "lookup": ["li    a0, SYS_LOOKUP", "la    a1, k_nm", "li    a2, LOOKUP_WAIT"],
}


@pytest.mark.parametrize("harts", [3])
@pytest.mark.parametrize("sleep", SLEEPS)
def test_a_busy_thread_does_not_go_to_sleep_on_a_signal(sleep, harts):
    lines = [*SLEEPS[sleep], "sys", "sw    a0, k_cres"]
    call = "".join(f"\n        {line}" for line in lines)
    a = client(CALL_AND_SPIN + call, child=sleep == "wait")
    got = said(run_kernel(INIT, a, KID, harts=harts))
    alarm, got[4] = got[4], 0
    assert 0 < notice("NOTE_ALARM", 0) - alarm < L["NPROC"], got
    assert got == [
        *(1, 1, 2, L["KILL_CAUGHT"], 0),
        *(0, 1000 + L["E_INTR"] * 100 + 12),
    ]


def test_blocking_again_tells_no_server_again():
    # One notice per signal. The first thread already blocks the signal,
    # so the kill tells the server holding the second thread's call; the
    # server ignores the notice and says so to init, which tells the
    # first thread to block the signal again (nothing new) and call the
    # server. The server's next receive is that call, not a second
    # notice: only a signal a thread has just stopped letting in is
    # given up. The second thread's call is answered 42, then its handler
    # runs (1,042).
    server = f"""{HOLD}
        {got("s2")}
        li    a0, SYS_SEND             # init: the notice is ignored
        li    a1, 0
        li    a2, 1
        sys
        {got("s2")}
        {SERVE_ONE}
        {reply_and_exit("42")}"""
    again = f"""li    a0, SYS_RECV
        sys
        {sigmask("SIG_BLOCK", USR1)}
        {server_call(77)}"""
    client = threaded_client(sigmask("SIG_BLOCK", USR1), again)
    init = threaded_init(f"li a0, SYS_RECV\n        sys\n        {go('s2')}")
    out = said(run_kernel(init, server, client))
    assert out == [
        *(1, 2, out[2], 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 1042),
        *(L["WAIT_EXITED"], call_from(2, 77)),
    ]
