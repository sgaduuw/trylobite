"""A caught signal to a process whose call a server holds (ST_REPLY):
the kernel does not cut the call short, it tells the server, whose next
receive gives NOTE_INTR naming the caller (tryst/kernel/signal.tst,
post, and ipc.tst, take_notice). The server alone decides what the call
did. The notice is checked as receive gives it: only a caller still held
by that server, with a signal its mask lets in, is named, and a signal
that found it held names it once.

Process 1 is a hand-written server, process 2 its client, which catches
SIGUSR1 with test_signals' handler c_h (c_hits counts its runs). The
server's exit code is what one receive gave, as got(): a0 * 1,000,000 +
a1 * 1,000 + a2; the client's is its call's result * 100 + c_hits. The
last test uses the disk server (servers/diskd/diskd.s) instead."""

import pytest

from tests.kernel import OPEN_DISK, new_disk, wait_for
from tests.kernel import run as run_kernel
from tests.test_files import L, report, said
from tests.test_pipes import PINFO, held
from tests.test_signals import (
    EXIT_A1,
    READY,
    RECV_WORD,
    SPAWN,
    WAIT,
    catch,
    child,
    kill,
    sigmask,
)

HARTS = pytest.mark.parametrize("harts", [1, 3])


def notice(what: str, of: int) -> int:
    """got() for a notice from the kernel."""
    return -1_000_000 + L[what] * 1000 + of


def call_from(pid: int, w1: int) -> int:
    """got() for a call of pid's with words w1 and 0."""
    return pid * 1_000_000 + w1 * 1000


def spawn(program: int, into: str) -> str:
    return (
        f"li a0, SYS_SPAWN\n        li a1, {program}\n        sys"
        f"\n        mv {into}, a0"
    )


def waited(pid: str) -> str:
    """Wait for child pid; report then prints how it ended, and its code."""
    return f"{wait_for(pid)}\n        mv s7, a1\n        call putn\n        mv a0, s7"


def server_call(w1: int) -> str:
    """Call the server, process 1, with words w1 and 0."""
    return f"""li    a0, SYS_CALL
        li    a1, 1
        li    a2, {w1}
        li    a3, 0
        sys"""


def go(pid: str) -> str:
    return f"li a0, SYS_SEND\n        mv a1, {pid}\n        li a2, 1\n        sys"


# The server: s1 the call it holds, the first one it receives.
TAKE = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0"""


def got(into: str) -> str:
    """Receive, and keep what it gave in into, as got()."""
    return f"""
        li    a0, SYS_RECEIVE
        sys
        li    t0, 1000
        mul   {into}, a0, t0
        add   {into}, {into}, a1
        mul   {into}, {into}, t0
        add   {into}, {into}, a2"""


# Answer the next call with 0, passing over notices, at most nine: the
# server must not wait for ever when a test fails.
SERVE_ONE = """
        li    s3, 9
2:      bgez  a0, 3f
        addi  s3, s3, -1
        beqz  s3, 4f
        li    a0, SYS_RECEIVE
        sys
        j     2b
3:      mv    a1, a0
        li    a0, SYS_REPLY
        li    a2, 0
        sys
4:"""


def reply_and_exit(value: str) -> str:
    """Answer the held call with value, then exit with s2."""
    return f"""
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, {value}
        sys
        mv    a1, s2
        li    a0, SYS_EXIT
        sys"""


# Hold the call, take what the next receive gives, and answer E_INTR.
ANSWERS_E_INTR = TAKE + got("s2") + reply_and_exit("E_INTR")

# Hold the call, then answer the next call (init's) and the held one 42.
ANSWERS_THE_NEXT_CALL = TAKE + got("s2") + SERVE_ONE + reply_and_exit("42")

# The client: one call, then exit with its result * 100 + c_hits.
CLIENT = child(
    f"""{catch("SIGUSR1")}
        {server_call(0)}
        li    t0, 100
        mul   a1, a0, t0
        lw    t0, c_hits
        add   a1, a1, t0
        {EXIT_A1}"""
)


@HARTS
def test_a_held_callers_signal_reaches_its_server(harts):
    # The server's next receive names the client; it answers E_INTR, and
    # the client's call returns that, after its handler ran once.
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        kill("SIGUSR1", "s2"),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )
    result = run_kernel(init, ANSWERS_E_INTR, CLIENT, harts=harts)
    assert said(result) == [
        *(1, 2, 0, L["KILL_CAUGHT"]),
        *(L["WAIT_EXITED"], L["E_INTR"] * 100 + 1),
        *(L["WAIT_EXITED"], notice("NOTE_INTR", 2)),
    ]


@HARTS
def test_no_notice_once_the_call_is_answered(harts):
    # The server is in recv, not receive, when the signal comes, and
    # answers 42 before it receives again: the call happened, the client
    # sees 42 and then its handler, and the server's next receive is the
    # client's second call, not a notice. The one-hart case is the
    # decisive one: there the server looks before the client's handler
    # has run, so only the ST_REPLY test keeps the notice out. On three
    # harts the handler has usually run first and nothing is pending
    # anyway; do not drop the one-hart case as redundant.
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        kill("SIGUSR1", "s2"),
        go("s1"),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )
    server = (
        TAKE
        + """
        li    a0, SYS_RECV
        sys
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, 42
        sys"""
        + got("s2")
        + SERVE_ONE
        + "\n        mv a1, s2\n        li a0, SYS_EXIT\n        sys"
    )
    client = child(
        f"""{catch("SIGUSR1")}
        {server_call(0)}
        li    t0, 100
        mul   s4, a0, t0
        lw    t0, c_hits
        add   s4, s4, t0
        {server_call(77)}
        mv    a1, s4
        {EXIT_A1}"""
    )
    result = run_kernel(init, server, client, harts=harts)
    assert said(result) == [
        *(1, 2, 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 4201),
        *(L["WAIT_EXITED"], call_from(2, 77)),
    ]


@HARTS
def test_a_held_call_is_reported_once(harts):
    # The server takes the notice and does nothing with it; its next
    # receive is init's call (88), not the notice again, and the client
    # stays held until the server answers it 42.
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        kill("SIGUSR1", "s2"),
        server_call(88),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )
    # The first receive must be the notice naming the client, or the
    # server exits with 9,000,000 + what it was.
    first_is_the_notice = (
        got("s2")
        + f"""
        li    t0, {notice("NOTE_INTR", 0)}
        add   t0, t0, s1
        beq   s2, t0, 5f
        li    t0, 9000000
        add   s2, s2, t0
        j     6f
5:"""
    )
    server = (
        TAKE
        + first_is_the_notice
        + got("s2")
        + SERVE_ONE
        + "\n6:"
        + reply_and_exit("42")
    )
    result = run_kernel(init, server, CLIENT, harts=harts)
    assert said(result) == [
        *(1, 2, 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 4201),
        *(L["WAIT_EXITED"], call_from(0, 88)),
    ]


def init_calls_after_kill() -> str:
    return report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        kill("SIGUSR1", "s2"),
        server_call(88),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )


@HARTS
def test_an_ignored_signal_tells_no_server(harts):
    client = child(
        f"""li a0, SYS_SIGACTION
        li a1, SIGUSR1
        li a2, SIG_IGN
        sys
        {server_call(0)}
        li    t0, 100
        mul   a1, a0, t0
        lw    t0, c_hits
        add   a1, a1, t0
        {EXIT_A1}"""
    )
    result = run_kernel(
        init_calls_after_kill(), ANSWERS_THE_NEXT_CALL, client, harts=harts
    )
    assert said(result) == [
        *(1, 2, 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 4200),
        *(L["WAIT_EXITED"], call_from(0, 88)),
    ]


@HARTS
def test_a_signal_the_caller_blocks_tells_no_server(harts):
    # The handler runs only once the client unblocks it, after the reply:
    # its code is 42 * 100 + 10 * the runs before + the runs after.
    client = child(
        f"""{catch("SIGUSR1")}
        {sigmask("SIG_BLOCK", "1024")}
        {server_call(0)}
        li    t0, 100
        mul   s4, a0, t0
        lw    t0, c_hits
        li    t1, 10
        mul   t0, t0, t1
        add   s4, s4, t0
        {sigmask("SIG_UNBLOCK", "1024")}
        lw    t0, c_hits
        add   a1, s4, t0
        {EXIT_A1}"""
    )
    result = run_kernel(
        init_calls_after_kill(), ANSWERS_THE_NEXT_CALL, client, harts=harts
    )
    assert said(result) == [
        *(1, 2, 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 4201),
        *(L["WAIT_EXITED"], call_from(0, 88)),
    ]


# A client of two threads: the first starts the second, which calls the
# server, tells init the second's number, and then does `first`; the
# second's code is its call's result. The client exits with c_hits *
# 1000 + the second's code.
STACK = "V_USER - 3000"


def threaded_client(first: str, wait: str) -> str:
    return child(
        f"""{catch("SIGUSR1")}
        li    a0, SYS_THREAD
        la    a1, t_call
        li    a2, {STACK}
        li    a3, 0
        li    a4, 0
        sys
        mv    s3, a0                   # s3: the second thread
        {first}
        li    a0, SYS_SEND             # init: the thread to watch
        li    a1, 0
        mv    a2, s3
        sys
        {wait}
        li    a0, SYS_JOIN
        mv    a1, s3
        li    a2, JOIN_WAIT
        sys
        lw    t0, c_hits
        li    t2, 1000
        mul   t0, t0, t2
        add   a1, t0, a1
        {EXIT_A1}
t_call: {server_call(0)}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""
    )


def in_state(pid: str, state: str) -> str:
    """Wait until process pid is in state (data=PINFO)."""
    return f"""
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, {state}
        bne   t0, t1, 1b
        mv    a0, zero"""


def threaded_init(after_kill: str, first_in: str = "") -> str:
    return report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        # the held thread, from the word recv gives in a1
        "li a0, SYS_RECV\n        sys\n        mv s3, a1\n        mv a0, a1",
        held("s3") + (in_state("s2", first_in) if first_in else ""),
        kill("SIGUSR1", "s2"),
        after_kill,
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )


RECV = "li a0, SYS_RECV\n        sys"
SPIN_UNTIL_CAUGHT = """
7:      lw    t0, c_hits
        beqz  t0, 7b"""
RECV_INTERRUPTED = """
        li    a0, SYS_RECV
        sys
        li    t0, E_INTR               # else a1 is the code
        beq   a0, t0, 7f
        li    a0, SYS_EXIT
        sys
7:"""


@HARTS
@pytest.mark.parametrize("first", ["spins", "waits in recv"])
def test_a_thread_that_can_take_the_signal_takes_it(harts, first):
    # The first thread, running or in recv (a wait a signal cuts short),
    # takes the signal itself: no notice for the second's held call,
    # which the server answers 42 after init's.
    spins = first == "spins"
    wait = SPIN_UNTIL_CAUGHT if spins else RECV_INTERRUPTED
    client = threaded_client("", wait)
    init = threaded_init(server_call(88), "" if spins else "ST_RECV")
    result = run_kernel(init, ANSWERS_THE_NEXT_CALL, client, harts=harts)
    out = said(result)
    assert out[:2] == [1, 2] and out[3:] == [
        *(0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 1042),
        *(L["WAIT_EXITED"], call_from(0, 88)),
    ], out


@HARTS
def test_the_notice_names_the_held_thread(harts):
    # The first thread blocks the signal and waits for init's word: only
    # the held thread lets it in, so the notice names that thread's slot.
    # Its call returns E_INTR and its handler runs; init's word then lets
    # the first thread join it.
    client = threaded_client(sigmask("SIG_BLOCK", "1024"), RECV)
    result = run_kernel(threaded_init(go("s2")), ANSWERS_E_INTR, client, harts=harts)
    out = said(result)
    tid = out[2]
    assert out == [
        *(1, 2, tid, 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 1000 + L["E_INTR"]),
        *(L["WAIT_EXITED"], notice("NOTE_INTR", tid)),
    ]
    assert tid not in (0, 1, 2)


@HARTS
def test_no_notice_once_another_thread_took_the_signal(harts):
    # The first thread blocks the signal, so the kill marks the held
    # thread for the server, which waits in recv, not receive. The first
    # thread then unblocks the signal, takes it, and tells init; only
    # then does the server receive. The held thread has no signal
    # waiting any more, so that receive is init's call, not a notice.
    took = f"""{RECV}
        {sigmask("SIG_UNBLOCK", "1024")}
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys"""
    client = threaded_client(sigmask("SIG_BLOCK", "1024"), took)
    server = f"{TAKE}\n        {RECV}{got('s2')}{SERVE_ONE}{reply_and_exit('42')}"
    after_kill = f"""{go("s2")}
        {RECV}
        {go("s1")}
        {server_call(88)}"""
    result = run_kernel(threaded_init(after_kill), server, client, harts=harts)
    out = said(result)
    assert out == [
        *(1, 2, out[2], 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], 1042),
        *(L["WAIT_EXITED"], call_from(0, 88)),
    ]


# A mark names its own server only. Two servers, processes 1 (A) and 2
# (B), each hold the call of a client that catches SIGUSR1: process 3
# calls A, process 4 calls B. Both are signalled while A and B wait in
# recv, so both marks are set before either server receives. B then
# receives first: its notice must name its own caller, 4, and leave A's
# mark alone, so that A's receive still names 3. Without the PCB_PEER
# test in take_notice's walk, B is given A's caller (the lower slot) and
# clears A's mark, and A never hears.

# Either server: hold the first call (s1), wait for init's word in recv,
# then keep what the next receive gives that is not an ending (B ends
# before A looks, and every server hears it), as got(), answer the held
# call E_INTR and exit with what that receive gave.
EITHER_SERVER = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0
        li    a0, SYS_RECV
        sys
2:      li    a0, SYS_RECEIVE          # passing over the other's ending
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 3f
        li    t0, NOTE_ENDED
        beq   a1, t0, 2b
3:      li    t0, 1000
        mul   s2, a0, t0
        add   s2, s2, a1
        mul   s2, s2, t0
        add   s2, s2, a2""" + reply_and_exit("E_INTR")

# Process 3 calls process 1, process 4 calls process 2; each exits with
# its call's result * 100 + its handler's runs.
EITHER_CLIENT = child(
    f"""{catch("SIGUSR1")}
        li    a0, SYS_GETPID
        sys
        addi  a1, a0, -2
        li    a0, SYS_CALL
        li    a2, 0
        li    a3, 0
        sys
        li    t0, 100
        mul   a1, a0, t0
        lw    t0, c_hits
        add   a1, a1, t0
        {EXIT_A1}"""
)


@HARTS
def test_a_notice_names_only_the_servers_own_caller(harts):
    call_a = """li    a0, SYS_CALL
        mv    a1, s1
        li    a2, 88
        li    a3, 0
        sys"""
    init = report(
        spawn(1, "s1"),
        spawn(1, "s2"),
        spawn(2, "s3"),
        spawn(2, "s4"),
        held("s3"),
        held("s4"),
        kill("SIGUSR1", "s3"),
        kill("SIGUSR1", "s4"),
        go("s2"),
        waited("s2"),
        go("s1"),
        call_a,  # A has answered its notice and gone: E_NOPROC either way
        waited("s1"),
        waited("s3"),
        waited("s4"),
        data=PINFO,
    )
    result = run_kernel(init, EITHER_SERVER, EITHER_CLIENT, harts=harts)
    out = said(result)
    exited, caught = L["WAIT_EXITED"], L["KILL_CAUGHT"]
    assert out == [
        *(1, 2, 3, 4, 0, 0, caught, caught, 0),
        *(exited, notice("NOTE_INTR", 4)),  # B: its own caller
        *(0, L["E_NOPROC"]),
        *(exited, notice("NOTE_INTR", 3)),  # A: still told of its own
        *(exited, L["E_INTR"] * 100 + 1),
        *(exited, L["E_INTR"] * 100 + 1),
    ], out


@HARTS
def test_a_stopped_held_caller_is_reported_and_stays_stopped(harts):
    # SIGSTOP, then SIGUSR1: the notice still comes, and the server
    # answers E_INTR. The client then parks, stopped, on its way out of
    # the call; after SIGCONT its handler runs once and the call returns
    # E_INTR.
    stays = """
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s2
        la    a2, pinfo
        sys
        lw    a0, pinfo + PI_STATE
        li    t1, ST_READY
        beq   a0, t1, 1b
        li    t1, ST_RUNNING
        beq   a0, t1, 1b"""
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        kill("SIGSTOP", "s2"),
        kill("SIGUSR1", "s2"),
        waited("s1"),
        stays,
        kill("SIGCONT", "s2"),
        waited("s2"),
        data=PINFO,
    )
    result = run_kernel(init, ANSWERS_E_INTR, CLIENT, harts=harts)
    assert said(result) == [
        *(1, 2, 0, L["KILL_STOPPED"], L["KILL_CAUGHT"]),
        *(L["WAIT_EXITED"], notice("NOTE_INTR", 2)),
        L["ST_STOPPED"],
        L["KILL_CAUGHT"],
        *(L["WAIT_EXITED"], L["E_INTR"] * 100 + 1),
    ]


@HARTS
def test_the_disk_server_finishes_a_read_whose_caller_is_signalled(harts):
    # Three clients (processes 2 to 4; the disk server is 1) each read a
    # block 20 times, catching SIGUSR1, so a read often waits behind
    # another's. init sends SIGUSR1 to process 3 each time it sees its
    # read held. The disk server hears NOTE_INTR and must go on with the
    # read: before it acted on NOTE_ENDED only, it took any other notice
    # for the end of the process it names and dropped a read still
    # waiting for the disk, which then never came back. (A read already
    # in flight was safe by luck: its interrupt came first, the reply
    # went, and the kernel then dropped the stale notice.) Each client
    # exits with the reads that came back * 1000 + c_hits; init prints
    # whether it signalled a held read at all. A signal that lands after
    # a reply, as the client makes its next call, cuts that call short
    # with E_INTR before the server takes it, which is right: the client
    # calls again without counting it. On one hart the clients
    # run in step and process 3's read is in flight each time, so only
    # three harts show the old loss; both check that every read comes
    # back.
    client = child(
        f"""{catch("SIGUSR1")}
        li    a0, SYS_WINDOW
        li    a1, 0
        sys
        li    s3, 20
        li    s4, 0
1:      li    a0, SYS_IOCALL
        li    a1, DISK_FD
        li    a2, IO_READ
        li    a3, 1
        li    a4, V_BLOCK
        sys
        li    t0, E_INTR               # cut short before the server took
        beq   a0, t0, 1b               # it: not a read, so again
        bnez  a0, 2f
        addi  s4, s4, 1
        addi  s3, s3, -1
        bnez  s3, 1b
        li    t0, 1000
        mul   a1, s4, t0
        lw    t0, c_hits
        add   a1, a1, t0
2:      {EXIT_A1}"""
    )
    signal_while_held = (
        """li    s2, 0
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s3
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, ST_ZOMBIE
        beq   t0, t1, 2f
        li    t1, ST_REPLY
        bne   t0, t1, 1b
        """
        + kill("SIGUSR1", "s3")
        + """
        addi  s2, s2, 1
        j     1b
2:      li    a0, 0
        blez  s2, 3f
        li    a0, 1
3:"""
    )
    init = OPEN_DISK + report(  # the clients inherit the disk
        spawn(1, "s1"),
        spawn(1, "s3"),
        spawn(1, "s4"),
        signal_while_held,
        waited("s1"),
        waited("s3"),
        waited("s4"),
        data=PINFO,
    )
    result = run_kernel(
        init,
        client,
        disk=(new_disk(), 4),
        disk_server=True,
        harts=harts,
        max_steps=60_000_000,
    )
    out = said(result)
    exited = L["WAIT_EXITED"]
    assert out[:6] == [2, 3, 4, 1, exited, 20000], (out, result.console)
    assert out[6] == exited and out[8:] == [exited, 20000], out
    assert out[7] // 1000 == 20 and out[7] % 1000 >= 1, out  # handler ran


# Every held thread's server is told, not only the first's. Process 3's
# first thread is held by server A (process 1), which only ever answers
# when init calls it; its second thread is held by server B (process 2),
# which answers its held call only on a NOTE_INTR naming it (E_INTR), or
# 42 once init calls it to clean up. The first thread is the first of the
# process's held threads, so a kernel that told only the first server
# would tell A alone, and B's caller, with its handler, would wait.

# One program is both servers, by its process number. A (1): hold the
# first call, then answer the next call (init's), passing over notices,
# and the held one 42. B (2): hold the first call; if the next receive is
# a call (init's), answer it 0 and the held call 42, else the held call
# E_INTR. Each exits with what its first receive after the hold gave.
TWO_SERVERS = (
    TAKE
    + """
        li    a0, SYS_GETPID
        sys
        mv    s6, a0                   # s6: 1 for A, 2 for B"""
    + got("s2")
    + """
        li    t0, 1
        bne   s6, t0, 6f"""
    + SERVE_ONE
    + reply_and_exit("42")
    + """
6:      bltz  a0, 5f
        mv    a1, a0
        li    a0, SYS_REPLY
        li    a2, 0
        sys"""
    + reply_and_exit("42")
    + "\n5:"
    + reply_and_exit("E_INTR")
)

# The client: the first thread starts the second, which calls B; tells
# init the second's number; and calls A. It exits with c_hits *
# 1,000,000 + its own call's result * 1000 + the second's call's result.
TWO_SERVER_CLIENT = child(
    f"""{catch("SIGUSR1")}
        li    a0, SYS_THREAD
        la    a1, t_call
        li    a2, {STACK}
        li    a3, 0
        li    a4, 0
        sys
        mv    s3, a0                   # s3: the second thread
        li    a0, SYS_SEND             # init: the thread to watch
        li    a1, 0
        mv    a2, s3
        sys
        {server_call(0)}
        mv    s4, a0                   # s4: A's answer
        li    a0, SYS_JOIN
        mv    a1, s3
        li    a2, JOIN_WAIT
        sys
        li    t0, 1000
        mul   t1, s4, t0
        add   a1, a1, t1
        lw    t0, c_hits
        li    t2, 1000000
        mul   t0, t0, t2
        add   a1, a1, t0
        {EXIT_A1}
t_call: li    a0, SYS_CALL
        li    a1, 2
        li    a2, 0
        li    a3, 0
        sys
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""
)


def left_held(pid: str, tries: int) -> str:
    """1 once process pid is no longer held, or 0 after tries yields
    (data=PINFO)."""
    return f"""
        li    s5, {tries}
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, ST_REPLY
        li    a0, 1
        bne   t0, t1, 2f
        addi  s5, s5, -1
        bnez  s5, 1b
        li    a0, 0
2:"""


@HARTS
def test_every_held_threads_server_is_told(harts):
    # B hears of the signal and answers its caller E_INTR while A, which
    # never answers on a notice, still holds the first thread: the second
    # thread leaves its call, and its handler runs, before init lets A
    # answer. init's clean-up call to B then finds B gone (E_NOPROC).
    call = """li    a0, SYS_CALL
        mv    a1, {}
        li    a2, 88
        li    a3, 0
        sys"""
    init = report(
        spawn(1, "s1"),
        spawn(1, "s2"),
        spawn(2, "s3"),
        # the second thread, from the word recv gives in a1
        "li a0, SYS_RECV\n        sys\n        mv s4, a1\n        mv a0, a1",
        held("s4") + held("s3"),
        kill("SIGUSR1", "s3"),
        left_held("s4", 300),
        call.format("s2"),
        call.format("s1"),
        waited("s3"),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )
    result = run_kernel(init, TWO_SERVERS, TWO_SERVER_CLIENT, harts=harts)
    out = said(result)
    tid = out[3]
    exited = L["WAIT_EXITED"]
    assert out[:3] == [1, 2, 3] and tid not in (0, 1, 2, 3), out
    assert out[4:] == [
        *(0, L["KILL_CAUGHT"], 1),  # the second thread left B's call
        *(L["E_NOPROC"], 0),  # B was gone; A answered init
        *(exited, 1_000_000 + 42 * 1000 + L["E_INTR"]),
        *(exited, notice("NOTE_INTR", tid)),  # B heard of its own caller
        *(exited, out[-1]),
    ], out
    # A was told too, unless the second thread had taken the signal by
    # the time A looked; either way it went on holding its call.
    assert out[-1] in (notice("NOTE_INTR", 3), call_from(0, 88)), out


# A stop tells the server too: a held call of a stopped process is the
# server's to end, so that the stopped process does not keep a read that
# takes what is typed or written for whoever runs next. The server here
# waits in recv for init's word, then takes one receive: a notice
# naming its caller (it answers E_INTR) or init's clean-up call (it
# answers that 0 and its caller 42). It exits with what that receive gave.
STOP_SERVER = (
    TAKE
    + """
        li    a0, SYS_RECV
        sys"""
    + got("s2")
    + """
        bltz  a0, 5f
        mv    a1, a0
        li    a0, SYS_REPLY
        li    a2, 0
        sys"""
    + reply_and_exit("42")
    + "\n5:"
    + reply_and_exit("E_INTR")
)

# A client that catches nothing: one call, then exit with its result *
# 100 + c_hits.
PLAIN_CLIENT = child(
    f"""{server_call(0)}
        li    t0, 100
        mul   a1, a0, t0
        lw    t0, c_hits
        add   a1, a1, t0
        {EXIT_A1}"""
)


def stopped_how(pid: str) -> str:
    """waitpid(pid, WAIT_UNTRACED); report prints how, then the signal."""
    return (
        f"li a0, SYS_WAITPID\n        mv a1, {pid}\n        li a2, WAIT_UNTRACED\n"
        "        sys\n        mv s7, a1\n        call putn\n        mv a0, s7"
    )


@HARTS
def test_a_stop_tells_the_server_holding_the_call(harts):
    # SIGSTOP to the held client: the server's next receive names it, and
    # it answers E_INTR; init's clean-up call then finds the server gone.
    # The client parks on its way out of the call, and after SIGCONT the
    # call returns E_INTR, for trystd to make again.
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        kill("SIGSTOP", "s2"),
        go("s1"),
        server_call(88),
        stopped_how("s2"),
        kill("SIGCONT", "s2"),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )
    result = run_kernel(init, STOP_SERVER, PLAIN_CLIENT, harts=harts)
    assert said(result) == [
        *(1, 2, 0, L["KILL_STOPPED"], 0, L["E_NOPROC"]),
        *(L["WAIT_STOPPED"], L["SIGSTOP"], L["KILL_CAUGHT"]),
        *(L["WAIT_EXITED"], L["E_INTR"] * 100),
        *(L["WAIT_EXITED"], notice("NOTE_INTR", 2)),
    ]


@HARTS
def test_a_sigcont_before_the_server_looks_drops_the_stop_notice(harts):
    # SIGSTOP and SIGCONT both come before the server receives: its
    # caller is going again, so the receive is init's call, not a notice,
    # and the call goes on to its answer, 42.
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        kill("SIGSTOP", "s2"),
        kill("SIGCONT", "s2"),
        go("s1"),
        server_call(88),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )
    result = run_kernel(init, STOP_SERVER, PLAIN_CLIENT, harts=harts)
    assert said(result) == [
        *(1, 2, 0, L["KILL_STOPPED"], L["KILL_CAUGHT"], 0, 0),
        *(L["WAIT_EXITED"], 4200),
        *(L["WAIT_EXITED"], call_from(0, 88)),
    ]


@HARTS
def test_a_held_callers_notice_comes_before_the_other_notices(harts):
    # init notifies the server and then signals its held caller while the
    # server waits in recv: both notices wait, and the first receive gives
    # NOTE_INTR. A notice about a call the server holds now comes before
    # any that could have it answer the call otherwise: the console
    # server, told of a stopped reader, must end its read before its
    # interrupt has it hand the reader what was typed after Ctrl-Z.
    notify = "li a0, SYS_NOTIFY\n        mv a1, s1\n        sys"
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        held("s2"),
        notify,
        kill("SIGUSR1", "s2"),
        go("s1"),
        waited("s2"),
        waited("s1"),
        data=PINFO,
    )
    server = TAKE + "\n        li a0, SYS_RECV\n        sys" + got("s2")
    server += reply_and_exit("E_INTR")
    result = run_kernel(init, server, CLIENT, harts=harts)
    assert said(result) == [
        *(1, 2, 0, 0, L["KILL_CAUGHT"], 0),
        *(L["WAIT_EXITED"], L["E_INTR"] * 100 + 1),
        *(L["WAIT_EXITED"], notice("NOTE_INTR", 2)),
    ]


@pytest.mark.parametrize(
    "other, state", [("1: j 1b", "ST_READY"), ("li a0, SYS_RECV\n sys", "ST_RECV")]
)
def test_no_server_is_told_of_a_signal_another_thread_takes(other, state):
    # Init is the server, and receives at once after the kill, so on one hart the
    # client's other thread, ready or woken to take the signal, has not run yet:
    # it hears of its alarm alone.
    client = child(
        f"""{catch("SIGUSR1")}
        li    a0, SYS_THREAD
        la    a1, t_call
        li    a2, {STACK}
        li    a3, 0
        li    a4, 0
        sys
        {other}
9:      j     9b
t_call: li    a0, SYS_CALL
        li    a1, 0
        li    a2, 1
        li    a3, 0
        sys
1:      j     1b"""
    )
    asleep = f"""
2:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s2
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, {state}
        bne   t0, t1, 2b"""
    after = f"""
        {kill("SIGUSR1", "s2")}
        mv    s5, a0
        csrr  a1, time
        li    t0, 10 * QUANTUM
        add   a1, a1, t0
        li    a0, SYS_ALARM
        li    a2, 0
        li    a3, ALARM_NOTICE
        sys
        li    a0, SYS_RECEIVE
        sys
        mv    a0, a1"""
    init = report(
        spawn(1, "s2"),
        TAKE.replace(".gp   USER_GP", "") + "\n        mv a0, a1",
        asleep + after,
        "mv a0, s5",
        kill("SIGKILL", "s2"),
        data=PINFO,
    )
    assert said(run_kernel(init, client, harts=1)) == [
        *(1, 1, L["NOTE_ALARM"], L["KILL_CAUGHT"], 0),
    ]


def test_a_server_woken_to_receive_gets_e_intr_from_a_signal_that_comes_first():
    # The notice makes the sleeping server ready to run its receive again, and on
    # one hart the signal comes before it has. The handler starts with the signal's
    # number, not what a receive run in its place gives.
    server = child(
        f"""{catch("SIGUSR1")}
        {READY}
        li    a0, SYS_RECEIVE
        sys
        lw    a1, c_got
        li    t0, 1000
        mul   a1, a1, t0
        sub   a1, a1, a0
        {EXIT_A1}"""
    )
    naps = "\n        ".join(["li a0, SYS_YIELD\n        sys"] * 3)
    both = f"""{naps}
        li    a0, SYS_NOTIFY
        mv    a1, s1
        sys
        {kill("SIGUSR1")}"""
    out = said(run_kernel(report(SPAWN, RECV_WORD, both, WAIT), server, harts=1))
    code = 1000 * L["SIGUSR1"] - L["E_INTR"]
    assert out == [1, 1, L["KILL_CAUGHT"], L["WAIT_EXITED"], code]
