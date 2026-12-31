"""Threads: slots of the process table sharing one process's memory
(docs/kernel.md, Threads). thread starts one, thread_exit and join end
and collect one, futex lets them wait for each other, and exit, a fault
or a kill in any thread ends them all before the pages go back."""

import pytest

from tests.kernel import (
    EXIT,
    LOAD_PAGE_FAULT,
    build,
    exit_with,
    join,
    kernel_with,
    run,
    run_image,
    thread,
    wait_for,
)
from tests.test_disk import drive
from tests.test_files import PUTN, L, report, said
from tests.test_signals import EXIT_A1, READY, RECV_WORD, SPAWN, WAIT, kill, sigmask
from tests.test_wait import process_states

# include/layout.s
E_PERM, E_INVAL, E_NOCHILD, E_BUSY, E_AGAIN, E_FAULT = -21, -10, -2, -19, -27, -12
WAIT_EXITED, WAIT_FAULTED, WAIT_KILLED = 0, 1, 2

# A word every thread of the process sees, below their stacks.
SHARED = "V_USER - 6000"


def texit(code: int) -> str:
    return f"li a0, SYS_TEXIT\n        li a1, {code}\n        sys"


def spin(rounds: int, label: int = 7) -> str:
    return f"""
        li    s0, 0
{label}:      addi  s0, s0, 1
        li    t0, {rounds}
        blt   s0, t0, {label}b"""


def spawn_and_wait(before_wait: str = "") -> str:
    """Init: spawn program 1, wait, exit with 1000 * how it ended + its
    code."""
    return f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {before_wait}
        {wait_for("s1")}
        li    t0, 1000
        mul   a0, a0, t0
        add   a1, a0, a1
        {EXIT}
"""


def test_a_thread_runs_in_the_same_memory_and_join_gives_its_code():
    # The thread doubles its argument into the shared word and ends with
    # 7; the first thread joins it, then exits with what it finds there
    # plus 100 times the code.
    init = f"""
        {thread("worker", arg="li a3, 21")}
        mv    s1, a0
        {join("s1")}
        bnez  a0, 1f
        li    t0, 100
        mul   s2, a1, t0
        li    t0, {SHARED}
        lw    t1, 0(t0)
        add   s2, s2, t1
        {exit_with("s2")}
1:      {exit_with("a0")}
worker: add   a0, a0, a0
        li    t0, {SHARED}
        sw    a0, 0(t0)
        {texit(7)}
"""
    result = run(init)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 742


def test_a_thread_has_its_own_number_and_its_processs():
    # gettid is the thread's slot, getpid its process's: 1000 * tid + pid.
    init = f"""
        {thread("worker")}
        mv    s1, a0
        {join("s1")}
        {exit_with("a1")}
worker: li    a0, SYS_GETTID
        sys
        li    t0, 1000
        mul   s0, a0, t0
        li    a0, SYS_GETPID
        sys
        add   a1, s0, a0
        li    a0, SYS_TEXIT
        sys
"""
    assert run(init).code_of(0) == 1000


def test_the_kernel_writes_a_threads_buffer_into_its_processs_memory():
    # The thread's own record names no pages. The first thread finds what
    # info wrote for the other: how many slots there are.
    init = f"""
        {thread("worker")}
        mv    s1, a0
        {join("s1")}
        bnez  a1, 1f                   # how info went
        li    t0, {SHARED}
        lw    a1, SI_NPROC(t0)
1:      {EXIT}
worker: li    a0, SYS_INFO
        li    a1, {SHARED}
        sys
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
"""
    assert run(init).code_of(0) == L["NPROC"]


def test_a_process_whose_threads_ended_frees_every_slot():
    # Two threads end alone, one joined and one not: once the process
    # exits, every record is free.
    init = f"""
        {thread("worker")}
        mv    s1, a0
        {thread("worker", stack="V_USER - 4500")}
        {join("s1")}
        {spin(3000)}
        li    a1, 0
        {EXIT}
worker: {texit(1)}
"""
    image = build(init)
    result = run_image(image)
    assert result.exit_code == 0, result.console
    assert process_states(result, image) == [0] * image.symbols["NPROC"]


def test_join_refuses_what_it_cannot_join():
    # Itself (E_INVAL), a slot that is not its thread (E_NOCHILD), a bad
    # how (E_INVAL), and a thread still running with JOIN_POLL (E_BUSY):
    # each result a digit of the exit code, in tens.
    init = f"""
        li    a0, SYS_GETTID
        sys
        mv    s1, a0
        {join("s1")}
        mv    s2, a0
        li    s1, 5
        {join("s1")}
        li    t0, 100
        mul   t0, a0, t0
        add   s2, s2, t0
        {thread("worker")}
        mv    s3, a0
        li    a0, SYS_JOIN
        mv    a1, s3
        li    a2, 5
        sys
        li    t0, 10000
        mul   t0, a0, t0
        add   s2, s2, t0
        {join("s3", "JOIN_POLL")}
        li    t0, 1000000
        mul   t0, a0, t0
        add   s2, s2, t0
        {exit_with("s2")}
worker: {spin(100000)}
        {texit(0)}
"""
    code = run(init).code_of(0)
    assert code == E_INVAL + 100 * E_NOCHILD + 10000 * E_INVAL + 1000000 * E_BUSY


def test_the_first_thread_cannot_end_alone():
    init = f"""
        {texit(3)}
        {exit_with("a0")}
"""
    assert run(init).code_of(0) == E_PERM


def test_futex_sleeps_until_woken_and_refuses_a_changed_word():
    # The worker sleeps on the shared word while it is 0. The first
    # thread first waits with the wrong value (E_AGAIN), lets the worker
    # get to sleep, sets the word, wakes it (one woken), and joins it.
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        {thread("worker")}
        mv    s1, a0
        li    a0, SYS_FUTEX
        li    a1, {SHARED} - 1
        li    a2, FUTEX_WAIT
        li    a3, 1
        sys
        mv    s2, a0
        {spin(20000)}
        li    t0, {SHARED}
        li    t1, 1
        sw    t1, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED} - 1
        li    a2, FUTEX_WAKE
        li    a3, 9
        sys
        li    t0, 100
        mul   t0, a0, t0
        add   s2, s2, t0
        {join("s1")}
        li    t0, 10000
        mul   t0, a1, t0
        add   s2, s2, t0
        {exit_with("s2")}
worker: li    a0, SYS_FUTEX
        li    a1, {SHARED} - 1
        li    a2, FUTEX_WAIT
        li    a3, 0
        sys
        mv    a1, a0
        addi  a1, a1, 5
        li    a0, SYS_TEXIT
        sys
"""
    # The word is a u32 as Rust lays one out, low byte in its first
    # tryte, which the word's low trits are (detrytus isa.md 5.2).
    result = run(init)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == E_AGAIN + 100 * 1 + 10000 * 5


def test_futex_wait_word_sleeps_until_woken_and_compares_the_whole_word():
    # As the u32 test above, at the word itself. The first wait's value
    # agrees with the word in its low 32 bits and not above them, so a
    # compare that cut the word to a u32 would sleep where this gives
    # E_AGAIN.
    init = f"""
        li    t0, {SHARED}
        li    t1, 1
        sw    t1, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAIT_WORD
        li    a3, 1 + 4294967296
        sys
        mv    s2, a0
        li    t0, {SHARED}
        sw    zero, 0(t0)
        {thread("worker")}
        mv    s1, a0
        {spin(20000)}
        li    t0, {SHARED}
        li    t1, 1
        sw    t1, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAKE
        li    a3, 9
        sys
        li    t0, 100
        mul   t0, a0, t0
        add   s2, s2, t0
        {join("s1")}
        li    t0, 10000
        mul   t0, a1, t0
        add   s2, s2, t0
        {exit_with("s2")}
worker: li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAIT_WORD
        li    a3, 0
        sys
        mv    a1, a0
        addi  a1, a1, 5
        li    a0, SYS_TEXIT
        sys
"""
    result = run(init)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == E_AGAIN + 100 * 1 + 10000 * 5


def test_futex_wait_word_refuses_an_unaligned_word_or_one_not_there():
    # SHARED + 1 is not a word's address; two pages above V_USER is
    # aligned, in reach, and nothing the process has. Each is E_FAULT,
    # and the second counts tens so that both must be.
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED} + 1
        li    a2, FUTEX_WAIT_WORD
        li    a3, 0
        sys
        mv    s2, a0
        li    a0, SYS_FUTEX
        li    a1, V_USER + 2 * PAGE
        li    a2, FUTEX_WAIT_WORD
        li    a3, 0
        sys
        li    t0, 10
        mul   t0, a0, t0
        add   s2, s2, t0
        {exit_with("s2")}
"""
    result = run(init)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == E_FAULT + 10 * E_FAULT


# How many turns each thread of futex ping-pong takes.
TURNS = 200


def turns(me: int, other: int) -> str:
    """TURNS times: wait on the shared word while it is the other's turn,
    then give the turn over and wake the other. Before each, 0 to 40
    rounds, one more each time, as test_ipc's PING: harts step in lockstep,
    and a fixed gap would land each wake at the same point of the other's
    way to sleep."""
    return f"""
        li    s3, {TURNS}
        li    s5, 0
1:      mv    t0, s5
2:      addi  t0, t0, -1
        bgez  t0, 2b
        addi  s5, s5, 1
        li    t0, 40
        blt   s5, t0, 3f
        li    s5, 0
3:      li    t0, {SHARED}
        lw    t1, 0(t0)
        li    t2, {me}
        beq   t1, t2, 4f
        li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAIT_WORD
        li    a3, {other}
        sys
        j     3b
4:      li    t1, {other}
        sw    t1, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAKE
        li    a3, 1
        sys
        addi  s3, s3, -1
        bnez  s3, 1b"""


@pytest.mark.parametrize("harts", [1, 3, 6], indirect=True)
def test_futex_ping_pong_runs_to_its_count_with_no_wake_up_lost():
    # A futex wait tests and sleeps under its process's F, as the wake
    # wakes under it (design 5.1), with no K (C3): two threads hand a turn
    # back and forth TURNS times each, so at 3 and 6 harts a wake lands
    # while the other goes to sleep on another hart, and a lost one leaves
    # both asleep (a deadlock). The worker ends with 7, which join gives.
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        {thread("worker")}
        mv    s1, a0
        {turns(0, 1)}
        {join("s1")}
        {exit_with("a1")}
worker: {turns(1, 0)}
        {texit(7)}
"""
    result = run(init, max_steps=60_000_000)
    assert result.code_of(0) == 7, result.console[-300:]


# A wake held off by the waiter's F: the waiter is held between its test
# and its sleep (futex_hold) while the other thread changes the word and
# wakes. The wake must wait for F and then find the waiter asleep; a wait
# that did not hold F at all would sleep on, unwoken (a deadlock).
# Ping-pong alone does not catch that: its window is a few instructions.
# One that tested the word before F is the next test's.
FUTEX_HELD = 1_500_000  # ticks: the worker is in its window by 400,000


@pytest.mark.parametrize("harts", [2, 3])
def test_a_futex_wake_during_the_waiters_window_wakes_it(harts):
    kernel = kernel_with(
        "data.s", "futex_hold: .word 0", f"futex_hold: .word {FUTEX_HELD}"
    )
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        {thread("worker")}
        mv    s1, a0
1:      csrr  t0, time
        li    t1, 400000
        blt   t0, t1, 1b
        li    t0, {SHARED}
        li    t1, 1
        sw    t1, 0(t0)
        csrr  s4, time
        li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAKE
        li    a3, 1
        sys
        mv    s2, a0                   # how many it woke
        csrr  s3, time
        sub   s3, s3, s4               # how long the wake took
        {join("s1")}
        li    t0, 1
        bne   s2, t0, 2f
        addi  a1, a1, 10               # it woke one
2:      li    t0, 500000
        blt   s3, t0, 3f
        addi  a1, a1, 100              # and waited for F to do it
3:      {exit_with("a1")}
worker: li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAIT_WORD
        li    a3, 0
        sys
        mv    a1, a0
        addi  a1, a1, 5
        li    a0, SYS_TEXIT
        sys
"""
    image = build(init, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=40_000_000)
    # 5: woken with 0; 10: the wake woke one; 100: the precondition, it
    # waited for F, so the waiter was in its window.
    assert result.code_of(0) == 115, (result.code_of(0), result.console[-300:])


def until_time(ticks: int) -> str:
    """Spin until the clock reads `ticks`."""
    return f"""
1:      csrr  t0, time
        li    t1, {ticks}
        blt   t0, t1, 1b"""


def futex_at(at: str, op: str, value: int) -> str:
    return f"""li    a0, SYS_FUTEX
        li    a1, {at}
        li    a2, {op}
        li    a3, {value}
        sys"""


# A wait tests its word under F (the review's, 2026-12-31): a third thread
# holds F, in its own futex window (futex_hold), while the waiter arrives,
# and the word changes before F comes free. Tested under F, the waiter sees
# the new word and leaves with E_AGAIN; tested before it, or not again
# under it, the old word, and it sleeps until init's late wake. A wait
# whose F ended just before its sleep is not caught: that window is a few
# instructions.
@pytest.mark.parametrize("harts", [3])
def test_a_futex_wait_tests_the_word_under_f(harts):
    kernel = kernel_with("data.s", "futex_hold: .word 0", "futex_hold: .word 1500000")
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        sw    zero, 9(t0)
        {thread("holder")}
        mv    s5, a0
        {thread("worker")}
        mv    s1, a0
        {until_time(600000)}
        li    t0, {SHARED}
        li    t1, 1
        sw    t1, 0(t0)
        {until_time(5000000)}
        {futex_at(SHARED, "FUTEX_WAKE", 1)}
        mv    s2, a0
        {futex_at(f"{SHARED} + 9", "FUTEX_WAKE", 1)}
        {join("s5")}
        {join("s1")}
        li    t0, 100
        mul   s2, s2, t0
        add   a1, a1, s2
        {exit_with("a1")}
holder: {futex_at(f"{SHARED} + 9", "FUTEX_WAIT_WORD", 0)}
        li    a1, 0
        li    a0, SYS_TEXIT
        sys
worker: {until_time(200000)}
        csrr  s4, time
        {futex_at(SHARED, "FUTEX_WAIT_WORD", 0)}
        csrr  s3, time
        sub   s3, s3, s4
        li    a1, 0
        bgez  a0, 3f
        addi  a1, a1, 1                # E_AGAIN: it saw the new word
3:      li    t0, 500000
        blt   s3, t0, 4f
        addi  a1, a1, 10               # it waited for F
4:      li    a0, SYS_TEXIT
        sys
"""
    result = run_image(
        build(init, kernel=str(kernel)), harts=harts, max_steps=80_000_000
    )
    # 1: E_AGAIN; 10: the precondition, it waited for the holder's F; 100
    # times what the late wake woke, 0 as nobody slept there.
    assert result.code_of(0) == 11, (result.code_of(0), result.console[-300:])


def test_threads_asleep_on_a_futex_with_nobody_left_is_a_deadlock():
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        {thread("worker")}
        mv    s1, a0
        {join("s1")}
        {exit_with("a0")}
worker: li    a0, SYS_FUTEX
        li    a1, {SHARED} - 1
        li    a2, FUTEX_WAIT
        li    a3, 0
        sys
        {texit(0)}
"""
    result = run(init)
    assert result.exit_code == 1
    assert "deadlock" in result.console


def test_a_process_asleep_on_a_futex_alone_is_a_deadlock():
    # Nobody is in join here, which would be a deadlock by itself.
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED} - 1
        li    a2, FUTEX_WAIT
        li    a3, 0
        sys
        {exit_with("a0")}
"""
    result = run(init)
    assert result.exit_code == 1, result.console
    assert "deadlock" in result.console


def test_joining_a_thread_that_never_ends_is_a_deadlock():
    # The joined thread sleeps in receive, which waits for nothing by
    # itself: only the thread in join says that something is stuck.
    init = f"""
        {thread("server")}
        mv    s1, a0
        {join("s1")}
        {exit_with("a0")}
server: li    a0, SYS_RECEIVE
        sys
        j     server
"""
    result = run(init)
    assert result.exit_code == 1, result.console
    assert "deadlock" in result.console


def test_exit_in_any_thread_ends_the_whole_process():
    # Program 1's thread exits with 9 while the first thread spins for
    # ever: the parent's wait reports 9, and every slot is free.
    prog = f"""
        {thread("worker")}
1:      j     1b
worker: {spin(2000)}
        li    a1, 9
        {EXIT}
"""
    image = build(spawn_and_wait(), prog)
    result = run_image(image)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 1000 * WAIT_EXITED + 9
    assert "process 1 exited with code 9" in result.console
    assert process_states(result, image) == [0] * image.symbols["NPROC"]


def test_a_fault_in_a_thread_ends_the_whole_process():
    prog = f"""
        {thread("worker")}
        mv    s1, a0
        {join("s1")}
        {exit_with("a1")}
worker: li    t0, 0
        lw    t1, 0(t0)
"""
    result = run(spawn_and_wait(), prog)
    assert result.code_of(0) == 1000 * WAIT_FAULTED + LOAD_PAGE_FAULT


def test_killing_a_thread_kills_its_whole_process():
    # Init kills program 1's thread, slot 2, with KILL_ANY: program 1,
    # asleep in join, ends too, as killed, and says so once.
    prog = f"""
        {thread("worker")}
        mv    s1, a0
        {join("s1")}
        {exit_with("a1")}
worker: j     worker
"""
    kill = f"""
        {spin(20000, 6)}
        li    a0, SYS_KILL
        li    a3, SIGKILL
        li    a1, 2
        li    a2, KILL_ANY
        sys
"""
    image = build(spawn_and_wait(kill), prog)
    result = run_image(image)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 1000 * WAIT_KILLED + 9  # SIGKILL
    assert result.console.count("killed") == 1
    assert "process 1 killed" in result.console
    assert process_states(result, image) == [0] * image.symbols["NPROC"]


def test_the_pages_go_back_only_once_every_thread_has_gone():
    # The thread blocks in recv; exit in the first thread must wait for
    # it before the pages go: a second spawn afterwards finds as many
    # free pages as before the first.
    prog = f"""
        {thread("worker")}
        {spin(2000)}
        li    a1, 0
        {EXIT}
worker: li    a0, SYS_RECV
        sys
        {texit(0)}
"""
    free = """
        li    a0, SYS_INFO
        li    a1, V_USER - 6993
        sys
        li    t0, V_USER - 6993
        lw    a0, SI_FREE(t0)"""
    init = f"""
        {free}
        mv    s3, a0
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {free}
        sub   a1, s3, a0
        {EXIT}
"""
    result = run(init, prog)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 0


def test_threads_run_on_two_harts_at_once():
    # Two threads spin, each then ending with the hart it is on (with
    # more than one, the one the other woke takes the second); the
    # first thread joins both and exits with 10 * one + the other, each
    # as hart + 2 so that hart -1 counts.
    worker = f"""
worker: {spin(100000)}
        li    a0, SYS_HART
        sys
        addi  a1, a0, 2
        li    a0, SYS_TEXIT
        sys
"""
    init = f"""
        {thread("worker")}
        mv    s1, a0
        {thread("worker", stack="V_USER - 4500")}
        mv    s2, a0
        {join("s1")}
        mv    s3, a1
        {join("s2")}
        li    t0, 10
        mul   s3, s3, t0
        add   s3, s3, a1
        {exit_with("s3")}
{worker}
"""
    result = run(init)
    assert result.exit_code == 0, result.console
    one, other = divmod(result.code_of(0), 10)
    if result.harts == 1:
        assert one == other == 2  # hart 0
    else:
        assert one != other


def test_a_thread_cannot_drive_a_device():
    # Only a process can: the registers are mapped in its page tables, and
    # its end is what lets go of the device. So init still can after.
    init = f"""
        {thread("worker")}
        mv    s1, a0
        {join("s1")}
        mv    s2, a1
        {drive("SRC_CONSOLE")}
        add   a1, a0, s2
        {EXIT}
worker: {drive("SRC_CONSOLE")}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
"""
    result = run(init)
    assert result.code_of(0) == E_PERM, result.console


def test_futex_wait_word_reads_the_whole_word_not_only_the_value():
    # The reverse of the whole-word test: here the WORD is past 32 bits
    # and the value agrees with it below them, so a load that cut the
    # word (lw32, a u32 view) would sleep forever where this is E_AGAIN.
    init = f"""
        li    t0, {SHARED}
        li    t1, 1 + 4294967296
        sw    t1, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED}
        li    a2, FUTEX_WAIT_WORD
        li    a3, 1
        sys
        {exit_with("a0")}
"""
    result = run(init)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == E_AGAIN


def test_futex_wait_word_refuses_either_unaligned_offset():
    # A word's address is a multiple of 3; one above and one below it
    # are the two residues, and each is E_FAULT.
    init = f"""
        li    t0, {SHARED}
        sw    zero, 0(t0)
        li    a0, SYS_FUTEX
        li    a1, {SHARED} + 1
        li    a2, FUTEX_WAIT_WORD
        li    a3, 0
        sys
        mv    s2, a0
        li    a0, SYS_FUTEX
        li    a1, {SHARED} - 1
        li    a2, FUTEX_WAIT_WORD
        li    a3, 0
        sys
        li    t0, 10
        mul   t0, a0, t0
        add   s2, s2, t0
        {exit_with("s2")}
"""
    result = run(init)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == E_FAULT + 10 * E_FAULT


@pytest.mark.parametrize("op", ["FUTEX_WAIT", "FUTEX_WAIT_WORD"])
def test_futex_wait_grows_the_stack_page_it_waits_on(op):
    # Two pages below V_USER is in the stack's reach and not yet grown: a
    # wait there grows it, as a store would, finds the new page's 0, and
    # so refuses a 1 with E_AGAIN. The wait tests the word under F without
    # growing (thread.tst, futex), so a page not grown first is E_FAULT.
    init = f"""
        li    a0, SYS_FUTEX
        li    a1, V_USER - 2 * PAGE
        li    a2, {op}
        li    a3, 1
        sys
        {exit_with("a0")}
"""
    result = run(init)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == E_AGAIN


def step(body: str) -> str:
    """The step, which prints the a0 it leaves."""
    return f"{body}\n        call  putn"


def threads(main: str, *workers: str, whole=False, **options):
    """What init prints, running main (step) while its threads run the workers,
    each from w0, w1 and so on, or with whole its result. shared is a word all
    see."""
    code = "\n".join(f"w{k}:    {w}" for k, w in enumerate(workers))
    init = f"""
        .gp   USER_GP
        {main}
        li    a1, 0
        {EXIT}
{code}
{PUTN}
        .align 1
shared: .word 0
info:   .words PROCINFO / 3 + 1
"""
    result = run(init, "1:      j 1b", **options)
    assert result.exit_code == 0, result.console
    return result if whole else said(result)


def start(k: int, stack: int = 3000, arg: str = "0", tp: str = "0") -> str:
    return f"""li    a0, SYS_THREAD
        la    a1, w{k}
        li    a2, V_USER - {stack}
        li    a3, {arg}
        li    a4, {tp}
        sys"""


def futex(op: str, value: str, at: str = "shared - 1") -> str:
    return f"""li    a0, SYS_FUTEX
        la    a1, {at}
        li    a2, {op}
        li    a3, {value}
        sys"""


def until(register: str, state: str) -> str:
    """Yield until the thread in register is in state."""
    return f"""
8:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {register}
        la    a2, info
        sys
        lw    t0, info + PI_STATE
        li    t1, {state}
        bne   t0, t1, 8b"""


SLEEP = futex("FUTEX_WAIT", "0")


def test_a_thread_starts_as_it_was_asked_to():
    # Its argument, tp and sp are the caller's to say, its gp the caller's own:
    # what each is off by, and 7, is its code.
    worker = """addi  a0, a0, -500
        addi  t0, tp, -70
        add   a0, a0, t0
        li    t0, V_USER - 3000
        sub   t0, sp, t0
        add   a0, a0, t0
        li    t0, V_USER + 27
        sub   t0, gp, t0
        add   a0, a0, t0
        addi  a1, a0, 7
        li    a0, SYS_TEXIT
        sys"""
    # la goes by gp, so it is moved for the call alone.
    asked = start(0, arg="500", tp="70").removesuffix("sys")
    main = f"""{asked}li    gp, V_USER + 27
        sys
        li    gp, USER_GP
        mv    s1, a0
        {join("s1")}
        {step("mv a0, a1")}"""
    assert threads(main, worker) == [7]


def test_a_thread_has_its_processs_name_and_no_parent():
    # What proc says of it: its parent, and the name from one end to the other.
    long = "n" * L["PROC_NAME_MAX"]
    main = f"""li    a0, SYS_NAME
        la    a1, name
        sys
        {start(0)}
        mv    s1, a0
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, info
        sys
        {step("lw a0, info + PI_PARENT")}
        li    a0, SYS_PUTS
        la    a1, info + PI_NAME
        sys"""
    worker = f'j w0\n        .align 1\nname:   .string "{long}"'
    result = threads(main, worker, whole=True)
    assert said(result) == [L["NO_PARENT"]]
    assert result.console.count(long) == 1, result.console


def test_there_are_threads_until_every_slot_is_taken():
    # Each sleeps, so no two need stacks at once.
    main = f"""li    s1, 0
9:      {start(0)}
        addi  s1, s1, 1
        bgtz  a0, 9b
        {step("nop")}
        {step("mv a0, s1")}"""
    out = threads(main, f"{SLEEP}\n        {texit(0)}")
    assert out == [L["E_NOSLOT"], L["NPROC"]]


def test_join_gives_a_threads_code_once():
    main = f"""{start(0)}
        mv    s1, a0
        {until("s1", "ST_ZOMBIE")}
        {step(join("s1", "JOIN_POLL"))}
        {step(join("s1"))}"""
    assert threads(main, texit(7)) == [0, E_NOCHILD]


def test_of_two_threads_that_join_one_the_first_gets_its_code():
    # w0 spins until w1 sleeps in join for it, and main soon does too.
    ends = f"""{until("s1", "ST_JOIN")}
        {until("s2", "ST_JOIN")}
        {texit(70)}"""
    joiner = f"""lw    s1, shared
        {join("s1")}
        sub   a1, a1, a0
        li    a0, SYS_TEXIT
        sys"""
    main = f"""li    a0, SYS_GETTID
        sys
        sw    a0, tid
        {start(0)}
        sw    a0, shared
        mv    s1, a0
        {start(1, 6000)}
        mv    s3, a0
        sw    a0, other
        {join("s1")}
        sub   s5, a1, a0
        {join("s3")}
        add   s5, s5, a1
        {step("mv a0, s5")}"""
    data = "\n        .align 1\ntid:    .word 0\nother:  .word 0"
    ends = f"""lw    s1, tid
1:      lw    s2, other
        beqz  s2, 1b
        {ends}"""
    # 70 for one. The other's a1 is still JOIN_WAIT's tid, 1, less E_NOCHILD.
    assert threads(main, ends, joiner + data) == [70 + 1 - E_NOCHILD]


@pytest.mark.parametrize("tid", ["-1", "NPROC", "100000000", "0 - 100000000", "1"])
def test_join_refuses_what_is_no_thread_of_its_process(tid):
    # 1 is a child, another process.
    main = f"""li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    s1, {tid}
        {step(join("s1", "JOIN_POLL"))}
        li    a0, SYS_KILL
        li    a1, 1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys"""
    assert threads(main) == [E_NOCHILD]


def test_a_joined_threads_slot_is_free():
    # Its end hands its code to the join that waits, so there is no more of it.
    main = f"""{start(0)}
        mv    s1, a0
        {step(join("s1"))}
        {step(join("s1", "JOIN_POLL"))}"""
    end = f"{until('zero', 'ST_JOIN')}\n        {texit(7)}"
    assert threads(main, end) == [0, E_NOCHILD]


def test_a_thread_blocks_what_the_thread_that_started_it_does():
    # w0 blocks SIGHUP, which main does not, and starts w1: its code is its mask.
    def mask(how: str) -> str:
        return f"""li    a0, SYS_SIGMASK
        li    a1, SIG_BLOCK
        li    a2, {how}
        sys"""

    middle = f"""{mask("2")}
        {start(1, 6000)}
        mv    s1, a0
        {join("s1")}
        li    a0, SYS_TEXIT
        sys"""
    last = f"""{mask("0")}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""
    main = f"""{start(0)}
        mv    s1, a0
        {join("s1")}
        {step("mv a0, a1")}"""
    assert L["SIGHUP"] == 1
    assert threads(main, middle, last) == [2]


def test_a_thread_cannot_join_its_processs_first():
    worker = f"""{join("zero", "JOIN_POLL")}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""
    main = f"""{start(0)}
        mv    s1, a0
        {join("s1")}
        {step("mv a0, a1")}"""
    assert threads(main, worker) == [E_NOCHILD]


def test_any_thread_can_wake_another():
    # w0 sleeps; w1 wakes it, and its code is how many it woke.
    waker = f"""{futex("FUTEX_WAKE", "9")}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""
    main = f"""{start(0)}
        mv    s1, a0
        {until("s1", "ST_FUTEX")}
        {start(1, 6000)}
        mv    s2, a0
        {join("s2")}
        {step("mv a0, a1")}"""
    assert threads(main, f"{SLEEP}\n        {texit(0)}", waker) == [1]


def test_futex_refuses_what_it_cannot_do():
    main = "\n        ".join(
        step(f)
        for f in (
            futex("FUTEX_WAIT", "0", at="V_USER + 9840"),  # half there
            futex("FUTEX_WAIT", "0", at="V_USER + 20000000"),
            futex("99", "0"),
            futex("-1", "0"),
            futex("FUTEX_WAKE", "-1"),
            futex("FUTEX_WAKE", "0"),
            futex("FUTEX_WAIT", "1"),
        )
    )
    want = [E_FAULT, E_FAULT, E_INVAL, E_INVAL, E_INVAL, 0, E_AGAIN]
    assert threads(main) == want


@pytest.mark.parametrize("k", range(4))
def test_futex_compares_every_byte_of_the_u32(k):
    # The word's four trytes are bytes, low first, whatever a tryte holds
    # past its eight bits; the value is taken modulo 2^32.
    value = 5 * 256**k
    init = f"""li    t0, 5
        la    t1, shared - 1
        st    t0, {k}(t1)
        {step(futex("FUTEX_WAIT", str(value + 1)))}
        {step(futex("FUTEX_WAIT", "0"))}
        {start(0)}
        mv    s1, a0
        {until("s1", "ST_FUTEX")}
        {step(futex("FUTEX_WAKE", "1"))}"""
    sleeper = f"{futex('FUTEX_WAIT', str(value + 2**32))}\n        {texit(0)}"
    assert threads(init, sleeper) == [E_AGAIN, E_AGAIN, 1]


def test_a_futex_byte_is_eight_bits_of_its_tryte():
    # -1 is 255, and 261 is 5.
    init = f"""li    t0, -1
        la    t1, shared - 1
        st    t0, 0(t1)
        li    t0, 261
        st    t0, 1(t1)
        {start(0)}
        mv    s1, a0
        {until("s1", "ST_FUTEX")}
        {step(futex("FUTEX_WAKE", "1"))}"""
    sleeper = f"{futex('FUTEX_WAIT', str(255 + 256 * 5))}\n        {texit(0)}"
    assert threads(init, sleeper) == [1]


def test_futex_wakes_no_more_than_asked_and_only_at_the_address():
    # w0 and w1 sleep on shared, w2 on the word after it.
    main = f"""{start(0)}
        mv    s1, a0
        {start(1, 5000)}
        mv    s2, a0
        {start(2, 7000)}
        mv    s3, a0
        {until("s1", "ST_FUTEX")}
        {until("s2", "ST_FUTEX")}
        {until("s3", "ST_FUTEX")}
        {step(futex("FUTEX_WAKE", "0"))}
        {step(futex("FUTEX_WAKE", "1"))}
        {step(futex("FUTEX_WAKE", "9"))}
        {step(futex("FUTEX_WAKE", "9"))}
        {step(futex("FUTEX_WAKE", "9", at="info - 1"))}
        {join("s3")}
        {step("mv a0, a1")}"""
    sleep = f"{SLEEP}\n        {texit(0)}"
    other = futex("FUTEX_WAIT", "0", at="info - 1") + "\n        mv a1, a0"
    other += "\n        addi a1, a1, 3\n        li a0, SYS_TEXIT\n        sys"
    assert threads(main, sleep, sleep, other, harts=1) == [0, 1, 1, 0, 1, 3]


def test_futex_wakes_no_thread_of_another_process():
    # Both sleep and wake at the same address, each in its own memory.
    at = "V_USER + 9000"
    child = futex("FUTEX_WAIT", "0", at=at)
    init = report(
        SPAWN,
        until("s1", "ST_FUTEX").replace("info", "buf + 1")
        + "\n        "
        + futex("FUTEX_WAKE", "9", at=at),
        "li a0, SYS_KILL\n        mv a1, s1\n        li a2, FOR_SELF\n"
        "        li a3, SIGKILL\n        sys",
    )
    assert said(run(init, child)) == [1, 0, 0]


def test_a_child_of_a_dead_init_ends_while_a_thread_has_its_slot():
    init = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        lw    a0, 0(zero)"""
    # Thread after thread, each joined, until one gets init's slot, 0.
    prog1 = """
1:      li    a0, SYS_THREAD
        la    a1, z_t
        li    a2, V_USER - 3000
        li    a3, 0
        li    a4, 0
        sys
        beqz  a0, 2f
        mv    a1, a0
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
        j     1b
2:      li    a0, SYS_SEND
        li    a1, 2
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
z_t:    li    a0, SYS_GETTID
        sys
        beqz  a0, 3f
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
3:      li    a0, SYS_RECV
        sys"""
    prog2 = f"""
        li    a0, SYS_RECV
        sys
        li    a1, 42
        {EXIT_A1}"""
    result = run(init, prog1, prog2, harts=1)
    assert "process 2 exited with code 42" in result.console, result.console
    assert "panic" not in result.console, result.console


def test_a_thread_of_another_process_cannot_be_joined():
    init = report(
        SPAWN,
        "li a0, SYS_RECV\n        sys\n        mv s2, a1\n        li a0, 0",
        "li a0, SYS_JOIN\n        mv a1, s2\n        li a2, JOIN_POLL\n        sys",
        kill("SIGKILL"),
    )
    prog = f"""
        {start(0)}
        mv    a2, a0
        li    a0, SYS_SEND
        li    a1, 0
        sys
w0:     j     w0"""
    assert said(run(init, prog)) == [1, 0, E_NOCHILD, 0]


def test_a_signal_ends_a_process_when_only_its_second_thread_lets_it_in():
    init = report(SPAWN, RECV_WORD, kill("SIGUSR2"), WAIT)
    prog = f"""
        {start(0)}
        {sigmask("SIG_BLOCK", str(1 << L["SIGUSR2"]))}
        {READY}
w0:     j     w0"""
    out = said(run(init, prog))
    assert out == [1, 1, 0, L["WAIT_KILLED"], L["SIGUSR2"]]


def test_a_thread_in_a_slot_below_its_process_ends_with_it():
    # Program 1 leaves slot 1 free below program 2, which starts threads, each
    # joined, until one has a lower number than its own. That one runs for ever.
    init = f"""
        {SPAWN}
        {wait_for("s1")}
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s1, a0
        {wait_for("s1")}
        {EXIT_A1}"""
    prog2 = f"""
        li    a0, SYS_GETPID
        sys
        mv    s1, a0
1:      {start(0)}
        blt   a0, s1, 2f
        mv    a1, a0
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
        j     1b
2:      li    a1, 9
        {EXIT_A1}
w0:     li    a0, SYS_GETPID
        sys
        mv    s1, a0
        li    a0, SYS_GETTID
        sys
        blt   a0, s1, 3f
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
3:      j     3b"""
    result = run(init, f"li a1, 0\n        {EXIT_A1}", prog2)
    assert result.code_of(0) == 9, result.console


def test_a_futex_value_is_all_32_bits_of_a_u32():
    # -1 is 4294967295 as a u32: four trytes of 255.
    main = f"""la    t0, shared - 1
        li    t1, 255
        st    t1, 0(t0)
        st    t1, 1(t0)
        st    t1, 2(t0)
        st    t1, 3(t0)
        {start(0)}
        mv    s1, a0
        {until("s1", "ST_FUTEX")}
        {step(futex("FUTEX_WAKE", "9"))}"""
    assert threads(main, f"{futex('FUTEX_WAIT', '-1')}\n1:      j 1b") == [1]


def test_futex_wakes_only_what_sleeps_there():
    # One thread yields for ever and one receives, each with the address in a1,
    # where a sleeper has it.
    yields = """li    a0, SYS_YIELD
        la    a1, shared - 1
        sys
        j     w0"""
    receives = """li    a0, SYS_RECV
        la    a1, shared - 1
        sys
1:      j     1b"""
    main = f"""{start(0)}
        {start(1, 4000)}
        mv    s1, a0
        {until("s1", "ST_RECV")}
        {step(futex("FUTEX_WAKE", "9"))}"""
    assert threads(main, yields, receives) == [0]


def test_a_thread_that_receives_is_no_joiner():
    # It receives with the number of the thread that ends in a1, where a joiner
    # has it, and must not take the join.
    main = f"""{start(0)}
        mv    s1, a0
        li    a0, SYS_THREAD
        la    a1, w1
        li    a2, V_USER - 4000
        mv    a3, s1
        li    a4, 0
        sys
        mv    s2, a0
        {until("s2", "ST_RECV")}
        la    t0, shared
        li    t1, 1
        sw    t1, 0(t0)
        {until("s1", "ST_ZOMBIE")}
        {step(join("s1"))}"""
    waits = f"""la    t0, shared
        lw    t0, 0(t0)
        beqz  t0, w0
        {texit(0)}"""
    receives = """mv    a1, a0
        li    a0, SYS_RECV
        sys"""
    assert threads(main, waits, receives) == [0]


def test_a_process_whose_thread_exits_is_not_said_to_be_killed():
    prog = f"""
        {start(0)}
1:      j     1b
w0:     li    a1, 5
        {EXIT_A1}"""
    result = run(report(SPAWN, WAIT), prog)
    assert said(result) == [1, L["WAIT_EXITED"], 5]
    assert "killed" not in result.console
