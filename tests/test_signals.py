"""Signals (tryst/kernel/signal.tst): kill sends one, each does
its default, nothing, or runs the process's handler and comes back with
sigreturn; a thread's mask holds signals off; a caught signal cuts a
blocking call short with E_INTR; Ctrl-C is SIGINT; and trystd's signal
module (tests/rsig.rs) from inside a Rust program."""

import re

import pytest

from tests.kernel import (
    CHECKED_STEPS,
    GETC,
    ROOT,
    assemble_file,
    bin_disk,
    build,
    faults,
    kernel_with,
    run_image,
    wait_for,
)
from tests.kernel import run as run_kernel
from tests.test_files import L, report, said

CTRL_C = "\x03"
RSIG = ROOT / "tests" / "rsig.rs"


def child(body: str) -> str:
    """Program 1: body, then its handler c_h, which counts each signal
    and keeps the last, and goes back with sigreturn."""
    return f"""
        .gp   USER_GP
{body}
c_h:    sw    a0, c_got
        lw    t0, c_hits
        addi  t0, t0, 1
        sw    t0, c_hits
        li    a0, SYS_SIGRETURN
        sys
        .align 1
c_got:  .word 0
c_hits: .word 0
"""


def catch(sig: str, handler: str = "c_h") -> str:
    return (
        f"li a0, SYS_SIGACTION\n        li a1, {sig}\n"
        f"        li a2, SIG_CATCH\n        la a3, {handler}\n        sys"
    )


def action(sig: str, how: str) -> str:
    return (
        f"li a0, SYS_SIGACTION\n        li a1, {sig}\n        li a2, {how}\n        sys"
    )


def kill(sig: str, pid: str = "s1", on_behalf: str = "FOR_SELF") -> str:
    return (
        f"li a0, SYS_KILL\n        mv a1, {pid}\n        li a2, {on_behalf}\n"
        f"        li a3, {sig}\n        sys"
    )


def sigmask(how: str, mask: str) -> str:
    return (
        f"li a0, SYS_SIGMASK\n        li a1, {how}\n        li a2, {mask}\n        sys"
    )


SPAWN = "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0"
RECV = "li a0, SYS_RECV\n        sys"
# ... and a0 = the word it got (recv gives 0 in a0, the word in a1).
RECV_WORD = RECV + "\n        mv a0, a1"
# The child tells init it is ready, with a message to process 0.
READY = "li a0, SYS_SEND\n        li a1, 0\n        li a2, 1\n        sys"
WAIT = wait_for("s1") + "\n        mv s2, a1\n        call putn\n        mv a0, s2"
EXIT_A1 = "li a0, SYS_EXIT\n        sys"
FOREVER = "1:      j 1b"


def send(value: int) -> str:
    return f"li a0, SYS_SEND\n        mv a1, s1\n        li a2, {value}\n        sys"


def test_sigterm_ends_a_process_by_default_and_wait_names_it():
    result = run_kernel(report(SPAWN, kill("SIGTERM"), WAIT), FOREVER)
    assert said(result) == [1, 0, L["WAIT_KILLED"], L["SIGTERM"]]
    assert "process 1 killed" in result.console


def test_an_ignored_signal_does_nothing():
    prog = child(
        f"{action('SIGTERM', 'SIG_IGN')}\n        {READY}\n        {RECV}\n"
        f"        {EXIT_A1}"
    )
    result = run_kernel(report(SPAWN, RECV_WORD, kill("SIGTERM"), send(42), WAIT), prog)
    assert said(result) == [1, 1, L["KILL_CAUGHT"], 0, L["WAIT_EXITED"], 42]


# The child catches SIGUSR1, then waits in recv with 777 in s5. Its exit
# code: the signal its handler saw * 100 + how many times it ran, then
# + 10,000 * how far s5 moved and + 1,000 * how far recv's result is from
# E_INTR: 1001 when the handler ran once, the wait was cut short and the
# registers came back.
TALLY = """
        lw    t0, c_got
        li    t1, 100
        mul   t0, t0, t1
        lw    t1, c_hits
        add   t0, t0, t1
        li    t1, 777
        sub   t1, s5, t1
        li    t2, 10000
        mul   t1, t1, t2
        add   t0, t0, t1
        li    t1, E_INTR
        sub   t1, s2, t1
        li    t2, 1000
        mul   t1, t1, t2
        add   a1, t0, t1
        li    a0, SYS_EXIT
        sys
"""


def test_a_caught_signal_runs_the_handler_and_cuts_a_wait_short():
    prog = child(
        f"{catch('SIGUSR1')}\n        li s5, 777\n        {READY}\n        {RECV}\n"
        f"        mv s2, a0\n{TALLY}"
    )
    result = run_kernel(report(SPAWN, RECV_WORD, kill("SIGUSR1"), WAIT), prog)
    assert said(result) == [1, 1, L["KILL_CAUGHT"], L["WAIT_EXITED"], 1001]


def test_a_blocked_signal_waits_until_the_thread_unblocks_it():
    # Blocked, SIGUSR1 neither runs the handler nor cuts recv short: recv
    # gets init's 5. Unblocking takes it before sigmask returns.
    prog = child(
        f"""{catch("SIGUSR1")}
        {sigmask("SIG_BLOCK", "1024")}
        {READY}
        {RECV}
        mv    s2, a1                   # 5
        lw    s3, c_hits               # 0: not yet
        {sigmask("SIG_UNBLOCK", "1024")}
        mv    s4, a0                   # the mask it had: 1024
        lw    t0, c_hits               # 1 now
        li    t1, 10
        mul   t0, t0, t1
        add   t0, t0, s2
        li    t1, 100
        mul   t1, s3, t1
        add   t0, t0, t1
        li    t1, 1000
        mul   t1, s4, t1
        add   a1, t0, t1
        {EXIT_A1}"""
    )
    result = run_kernel(report(SPAWN, RECV_WORD, kill("SIGUSR1"), send(5), WAIT), prog)
    assert said(result) == [1, 1, L["KILL_CAUGHT"], 0, L["WAIT_EXITED"], 1024015]


def test_what_cannot_be_asked_is_refused():
    init = report(
        "li a0, SYS_SIGACTION\n        li a1, SIGKILL\n        li a2, SIG_CATCH\n"
        "        la a3, putn\n        sys",
        action("SIGKILL", "SIG_IGN"),
        action("0", "SIG_IGN"),
        action("NSIG", "SIG_IGN"),
        action("-1", "SIG_IGN"),
        action("SIGUSR1", "3"),
        action("SIGUSR1", "-1"),
        action("SIGUSR1", "SIG_IGN"),  # it had its default
        action("SIGUSR1", "SIG_DFL"),  # it was ignored
        action("SIGUSR1", "SIG_DFL"),  # and is not now
        sigmask("3", "0"),
        sigmask("SIG_BLOCK", "-1"),
        sigmask("SIG_BLOCK", "1536"),  # SIGKILL and SIGUSR1: SIGKILL stays out
        sigmask("SIG_BLOCK", "0"),
        "li s1, 0\n        " + kill("SIGTERM", on_behalf="KILL_ANY"),  # init
        SPAWN,
        kill("NSIG"),
        kill("-1"),
        kill("0"),  # only asks: it is there
        kill("SIGKILL"),
        WAIT,
    )
    result = run_kernel(init, FOREVER)
    inval = L["E_INVAL"]
    assert said(result) == (
        [inval] * 7
        + [L["SIG_DFL"], L["SIG_IGN"], L["SIG_DFL"], inval, inval, 0, 1024]
        + [L["E_PERM"], 1, inval, inval, 0, 0, L["WAIT_KILLED"], L["SIGKILL"]]
    )


def test_a_parent_catching_sigchld_hears_its_child_end():
    handler = """
i_h:    sw    a0, i_got
        li    a0, SYS_SIGRETURN
        sys
        .align 1
i_got:  .word 0
"""
    init = report(catch("SIGCHLD", "i_h"), SPAWN, WAIT, "lw a0, i_got", data=handler)
    result = run_kernel(init, "li a1, 3\n        li a0, SYS_EXIT\n        sys")
    assert said(result) == [L["SIG_DFL"], 1, L["WAIT_EXITED"], 3, L["SIGCHLD"]]


def test_an_alarm_can_send_sigalrm():
    prog = """
        csrr  a1, time
        addi  a1, a1, 2000
        li    a2, 0                    # the time's high word
        li    a3, ALARM_SIGNAL
        li    a0, SYS_ALARM
        sys
1:      j     1b"""
    result = run_kernel(report(SPAWN, WAIT), prog, max_steps=4_000_000)
    assert said(result) == [1, L["WAIT_KILLED"], L["SIGALRM"]]


def test_a_threads_alarm_sends_sigalrm_to_its_process():
    # The process catches it: sent to the thread's own record, which has no
    # actions, it would end the thread.
    handler = """
t_main: csrr  a1, time
        addi  a1, a1, 2000
        li    a2, 0                    # the time's high word
        li    a3, ALARM_SIGNAL
        li    a0, SYS_ALARM
        sys
1:      li    a0, SYS_YIELD
        sys
        j     1b
i_h:    sw    a0, i_got
        li    a0, SYS_SIGRETURN
        sys
        .align 1
i_got:  .word 0
"""
    init = report(
        catch("SIGALRM", "i_h"),
        "li a0, SYS_THREAD\n        la a1, t_main\n        li a2, V_USER - 3000\n"
        "        li a3, 0\n        li a4, 0\n        sys",
        "li s0, 0\n1:      li a0, SYS_YIELD\n        sys\n        addi s0, s0, 1\n"
        "        li t0, 200\n        blt s0, t0, 1b\n        lw a0, i_got",
        data=handler,
    )
    assert said(run_kernel(init, max_steps=4_000_000))[-1] == L["SIGALRM"]


def test_alarm_refuses_an_unknown_how():
    init = report(
        "li a0, SYS_ALARM\n        li a1, NO_ALARM\n        li a2, 0\n"
        "        li a3, 7\n        sys"
    )
    assert said(run_kernel(init)) == [L["E_INVAL"]]


def test_a_child_keeps_the_signals_its_parent_ignores():
    prog = f"{READY}\n        {RECV}\n        {EXIT_A1}"
    init = report(
        action("SIGTERM", "SIG_IGN"), SPAWN, RECV_WORD, kill("SIGTERM"), send(7), WAIT
    )
    result = run_kernel(init, prog)
    assert said(result) == [
        L["SIG_DFL"],
        1,
        1,
        L["KILL_CAUGHT"],
        0,
        L["WAIT_EXITED"],
        7,
    ]


def test_ctrl_c_runs_a_foreground_handler_and_the_program_goes_on():
    # The child catches SIGINT and reads the console once init has given
    # it the console. The Ctrl-C typed ahead reaches it as SIGINT, throws
    # away the "ab" before it, and the read (cut short or not) then gets
    # the "c" after it: exit code SIGINT * 1000 + 'c'.
    prog = child(
        f"""{catch("SIGINT")}
        {READY}
        {RECV}
1:      li    t0, 0
        {GETC}
        li    t0, E_INTR
        beq   a0, t0, 1b
        lw    t0, c_got
        li    t1, 1000
        mul   t0, t0, t1
        add   a1, t0, a0
        {EXIT_A1}"""
    )
    init = f"""
        {SPAWN}
        {RECV}
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        mv    a3, s1
        sys
        {send(1)}
        {wait_for("s1")}
        li    t0, 10000
        mul   a0, a0, t0
        add   a1, a0, a1
        {EXIT_A1}
"""
    result = run_kernel(init, prog, input="ab" + CTRL_C + "c", console=True)
    # The console server is process 1, so the child is 2; init's code is
    # 10,000 * how the child ended + its code.
    assert result.code_of(2) == L["SIGINT"] * 1000 + ord("c"), result.console
    assert result.code_of(0) == L["SIGINT"] * 1000 + ord("c")


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def test_signals_from_rust(shell):
    result = run_image(
        shell,
        input="rsig\n/bin/kill -l\nexit\n",
        disk=bin_disk(programs=(RSIG,)),
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out.startswith(
        "$ rsig\n"
        "raised 1 10\n"
        "blocked 1\n"
        "unblocked 2 12 had true\n"
        "ignored, was Default\n"
        "kill refused true\n"
        "alarm 1 14\n"
        "thread took it true\n"
        "child killed by SIGINT Some(2) chld 1\n"
        "$ /bin/kill -l\n"
        " 1 HUP\n 2 INT\n 3 QUIT\n 8 FPE\n 9 KILL\n"
    ), out


def test_a_rust_handler_that_calls_leaves_the_cut_call_its_words(shell):
    # The handler runs on six words of its own (crates/trystd/src/signal.rs,
    # entry), so the recv it cut short goes again as itself and gets 42.
    result = run_image(
        shell,
        input="rsig call\n",
        disk=bin_disk(programs=(RSIG,)),
        max_steps=20_000_000,
    )
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out == "$ rsig call\nhandler took 1 recv 0 42 sent 0\n$ \n", out


def test_a_thread_handler_that_calls_leaves_the_cut_call_its_words(shell):
    # As above on a spawned thread: its words are thread::spawn's block,
    # and its handler gets six more of its own.
    result = run_image(
        shell,
        input="rsig thread-call\n",
        disk=bin_disk(programs=(RSIG,)),
        max_steps=20_000_000,
    )
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    want = "thread handler took 1 recv 0 42 sent 0"
    assert out == f"$ rsig thread-call\n{want}\n$ \n", out


def test_a_nested_handler_that_calls_leaves_both_cut_calls_their_words(shell):
    # SIGUSR2 cuts SIGUSR1's handler's recv short and its handler calls:
    # sigreturn gives the first handler its words back, then main its own.
    result = run_image(
        shell,
        input="rsig nested-call\n",
        disk=bin_disk(programs=(RSIG,)),
        max_steps=20_000_000,
    )
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    want = "nested took 1 first 1 main 0 43 sent 0"
    assert out == f"$ rsig nested-call\n{want}\n$ \n", out


def test_a_rust_handler_sees_the_trap_behind_sigfpe(shell):
    # rsig fpe: trap() is None outside a handler and in SIGUSR1's (a sent
    # signal), and SIGFPE's handler gets the division's cause and word.
    # rsig fpe-default divides the same way with SIGFPE at its default:
    # the kernel's fault line names the same instruction word.
    disk = bin_disk(programs=(RSIG,))
    caught = run_image(shell, input="rsig fpe\n", disk=disk, max_steps=20_000_000)
    out = re.sub(r"trylobite: [^\n]*\n", "", caught.after_boot)
    m = re.fullmatch(
        r"\$ rsig fpe\noutside none usr1 none\ntrap (-?\d+) (-?\d+)\n\$ \n", out
    )
    assert m, out
    cause, tval = int(m.group(1)), int(m.group(2))
    ended = run_image(
        shell, input="rsig fpe-default\n", disk=disk, max_steps=20_000_000
    )
    [(_, fault_cause, what, value)] = faults(ended.console)
    assert (fault_cause, what, value) == (cause, "instruction", tval)
    assert cause == L["CAUSE_DIV_ZERO"]


def test_kill_sends_the_signal_it_is_given(shell):
    result = run_image(
        shell,
        input="spin\n"
        + CTRL_C
        + "/bin/kill -USR1 99\n/bin/kill -NOPE 4\n/bin/kill -s HUP\n"
        "/bin/kill -9 4\nps\nexit\n",
        disk=bin_disk(),
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert "kill: 99: no such process\nsh: exit 1\n" in out
    assert "kill: -NOPE: no such signal\nsh: exit 2\n" in out
    assert "usage: kill [-SIGNAL] PID... | kill -l\nsh: exit 2\n" in out
    assert "process 4 killed" in result.console  # the pipe server, with SIGKILL


PIPE_WRITE = """
        CALL_PIPE
        li    a2, PP_PIPE
        sys
        li    a0, SYS_CLOSE            # nobody left to read
        li    a1, 0
        sys
        li    a0, SYS_WRITE
        li    a1, 1
        la    a2, c_got
        li    a3, 1
        sys
        mv    a1, a0
        li    a0, SYS_EXIT
        sys"""


def test_a_write_nobody_can_read_sends_sigpipe():
    result = run_kernel(report(SPAWN, WAIT), child(PIPE_WRITE), pipes=True)
    assert said(result)[1:] == [L["WAIT_KILLED"], L["SIGPIPE"]]


def test_a_writer_ignoring_sigpipe_gets_e_pipe():
    prog = child(action("SIGPIPE", "SIG_IGN") + PIPE_WRITE)
    result = run_kernel(report(SPAWN, WAIT), prog, pipes=True)
    assert said(result)[1:] == [L["WAIT_EXITED"], L["E_PIPE"]]


def test_a_pipeline_writer_ended_by_sigpipe_goes_quietly(shell):
    result = run_image(
        shell,
        input="cat notes | head -n 1\nexit\n",
        disk=bin_disk(notes="a line\n" * 400),
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out == "$ cat notes | head -n 1\na line\n$ exit\n"

    # A program in the built-in's place is ended by SIGPIPE, and the
    # shell says nothing of it.
    result = run_image(
        shell,
        input="upper < notes | head -n 1\nexit\n",
        disk=bin_disk(notes="a line\n" * 400),
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out == "$ upper < notes | head -n 1\nA LINE\n$ exit\n"
    assert re.search(r"process \d+ killed", result.console)


# SIGFPE: a division by zero (cause +10) is the one fault that is a
# signal. s5 is the dividend, 77; a `div` that traps leaves it as it was.
DIVIDE = """
        li    s5, 77
        li    t4, 0
f_div:  div   s5, s5, t4"""


def test_a_caught_sigfpe_runs_the_handler_at_the_division():
    # The frame's pc is the `div` itself, so the handler's first return
    # runs it again and it traps again; the second moves the frame's pc
    # past it (a full word: no compressed form divides) and the child
    # goes on. Its exit code: 100,000 * the handler's runs + 1,000 * the
    # signal + 100 * how far the frame's pc was from the div + s5.
    prog = f"""
        .gp   USER_GP
        {catch("SIGFPE", "f_h")}
{DIVIDE}
        lw    t0, f_hits
        li    t1, 100000
        mul   t0, t0, t1
        lw    t1, f_got
        li    t2, 1000
        mul   t1, t1, t2
        add   t0, t0, t1
        lw    t1, f_pc
        la    t2, f_div
        sub   t1, t1, t2
        li    t2, 100
        mul   t1, t1, t2
        add   t0, t0, t1
        add   a1, t0, s5
        {EXIT_A1}
f_h:    sw    a0, f_got
        lw    t0, f_hits
        addi  t0, t0, 1
        sw    t0, f_hits
        lw    t1, SF_PC(a1)
        sw    t1, f_pc
        li    t2, 2
        blt   t0, t2, 1f
        addi  t1, t1, 3
        sw    t1, SF_PC(a1)
1:      li    a0, SYS_SIGRETURN
        sys
        .align 1
f_got:  .word 0
f_hits: .word 0
f_pc:   .word 0
"""
    result = run_kernel(report(SPAWN, WAIT), prog)
    assert said(result) == [1, L["WAIT_EXITED"], 2 * 100000 + L["SIGFPE"] * 1000 + 77]
    assert "faulted" not in result.console


@pytest.mark.parametrize(
    "how",
    [
        "",  # its default
        action("SIGFPE", "SIG_IGN"),
        catch("SIGFPE") + "\n        " + sigmask("SIG_BLOCK", "256"),
    ],
    ids=["default", "ignored", "blocked"],
)
def test_an_uncaught_division_by_zero_is_a_fault(how):
    # Not caught, or blocked by the thread that divided: the process ends
    # as a fault did before SIGFPE, and its parent's wait says so.
    prog = child(f"{how}\n{DIVIDE}\n        {EXIT_A1}")
    result = run_kernel(report(SPAWN, WAIT), prog)
    assert said(result) == [1, L["WAIT_FAULTED"], L["CAUSE_DIV_ZERO"]]
    [(pid, cause, what, _)] = faults(result.console)
    assert (pid, cause, what) == (1, L["CAUSE_DIV_ZERO"], "instruction")


# The child's handler sends init a frame's words, each a message to
# process 0, and init says them (RECV_WORD).
def send_frame_word(at: str) -> str:
    return f"lw a2, {at}\n        li a0, SYS_SEND\n        li a1, 0\n        sys"


def test_a_caught_sigfpe_s_frame_holds_the_trap():
    # SF_CAUSE is the trap's cause (+10) and SF_TVAL its tval, which for a
    # division by zero is the instruction word: the word at SF_PC, which
    # the child exits with (a message sent just before its end may never
    # be received).
    prog = f"""
        .gp   USER_GP
        {catch("SIGFPE", "t_h")}
{DIVIDE}
        {EXIT_A1}
t_h:    mv    s3, a1
        {send_frame_word("SF_CAUSE(s3)")}
        {send_frame_word("SF_TVAL(s3)")}
        lw    s4, SF_PC(s3)
        lw    a1, 0(s4)
        {EXIT_A1}
"""
    result = run_kernel(report(SPAWN, RECV_WORD, RECV_WORD, WAIT), prog)
    spawned, cause, tval, how, word = said(result)
    assert (spawned, how) == (1, L["WAIT_EXITED"])
    assert cause == L["CAUSE_DIV_ZERO"]
    assert tval == word != 0


def test_a_sent_signal_s_frame_has_no_trap():
    # SIGUSR1 from kill is no trap of the thread's: both words are 0. The
    # stack where the frame's SF_CAUSE and SF_TVAL will go is 0 already
    # (fresh), so the child writes 4242 there first: only a kernel that
    # writes the 0s passes, not one that leaves the words as they were.
    prog = f"""
        .gp   USER_GP
        {catch("SIGUSR1", "u_h")}
        li    t0, SIGFRAME
        sub   s3, sp, t0
        li    t1, 4242
        sw    t1, SF_CAUSE(s3)
        sw    t1, SF_TVAL(s3)
        {READY}
        {RECV}
        li    a1, 0
        {EXIT_A1}
u_h:    mv    s3, a1
        {send_frame_word("SF_CAUSE(s3)")}
        {send_frame_word("SF_TVAL(s3)")}
        mv    a1, s3
        li    a0, SYS_SIGRETURN
        sys
"""
    steps = (SPAWN, RECV_WORD, kill("SIGUSR1"), RECV_WORD, RECV_WORD, WAIT)
    result = run_kernel(report(*steps), prog)
    assert said(result) == [1, 1, L["KILL_CAUGHT"], 0, 0, L["WAIT_EXITED"], 0]


def test_a_division_fault_names_the_instruction_not_an_address():
    # The child sends init its `div`'s word and waits for an answer, so
    # the message is taken before it ends; then it divides by zero with
    # SIGFPE at its default: the kernel's line gives that word as the
    # instruction, where for a page fault tval is the address.
    prog = f"""
        .gp   USER_GP
        la    s4, w_div
        {send_frame_word("0(s4)")}
        {RECV}
        li    s5, 77
        li    t4, 0
w_div:  div   s5, s5, t4
        {EXIT_A1}
"""
    result = run_kernel(report(SPAWN, RECV_WORD, send(1), WAIT), prog)
    spawned, word, sent, how, cause = said(result)
    assert (spawned, sent, how, cause) == (1, 0, L["WAIT_FAULTED"], L["CAUSE_DIV_ZERO"])
    assert faults(result.console) == [(1, L["CAUSE_DIV_ZERO"], "instruction", word)]


def test_kill_can_send_sigfpe():
    # As any other signal: at its default it ends the process.
    result = run_kernel(report(SPAWN, kill("SIGFPE"), WAIT), FOREVER)
    assert said(result) == [1, 0, L["WAIT_KILLED"], L["SIGFPE"]]


# SIGFPE in a process of two threads: it goes to the thread that divided,
# by that thread's own mask, whatever the others block.
FPE_B_STACK = "V_USER - 3000"


def fpe_threads(main_mask: str, b_mask: str) -> str:
    # Main catches SIGFPE, sets its own mask, starts B (which inherits it,
    # then applies b_mask) and joins it. B divides 77 by zero. The handler
    # records which thread ran it and moves the frame's pc past the div.
    # Exit code: 1000 * handler runs + 100 * (handler ran in B) + B's s5.
    return f"""
        .gp   USER_GP
        {catch("SIGFPE", "f_h")}
        {main_mask}
        li    a0, SYS_THREAD
        la    a1, k_b
        li    a2, {FPE_B_STACK}
        li    a3, 0
        li    a4, 0
        sys
        mv    s1, a0
        sw    s1, b_tid
        li    a0, SYS_JOIN
        mv    a1, s1
        li    a2, JOIN_WAIT
        sys
        lw    t0, f_hits
        li    t1, 1000
        mul   t0, t0, t1
        lw    t1, f_who
        lw    t2, b_tid
        bne   t1, t2, 1f
        addi  t0, t0, 100
1:      lw    t1, b_s5
        add   a1, t0, t1
        li    a0, SYS_EXIT
        sys

k_b:    {b_mask}
        li    s5, 77
        li    t4, 0
f_div:  div   s5, s5, t4
        sw    s5, b_s5
        li    a0, SYS_TEXIT
        li    a1, 0
        sys

f_h:    mv    s8, a1
        li    a0, SYS_GETTID
        sys
        sw    a0, f_who
        lw    t0, f_hits
        addi  t0, t0, 1
        sw    t0, f_hits
        lw    t1, SF_PC(s8)
        addi  t1, t1, 3
        sw    t1, SF_PC(s8)
        li    a0, SYS_SIGRETURN
        mv    a1, s8
        sys
        .align 1
b_tid:  .word 0
b_s5:   .word 0
f_hits: .word 0
f_who:  .word 0
"""


@pytest.mark.parametrize("harts", [1, 2])
def test_the_dividing_thread_takes_it_though_main_blocks_it(harts):
    prog = fpe_threads(sigmask("SIG_BLOCK", "256"), sigmask("SIG_UNBLOCK", "256"))
    result = run_kernel(report(SPAWN, WAIT), prog, harts=harts)
    assert said(result) == [1, L["WAIT_EXITED"], 1177], result.console


@pytest.mark.parametrize("harts", [1, 2])
def test_a_dividing_thread_that_blocks_it_faults_the_process(harts):
    prog = fpe_threads("nop", sigmask("SIG_BLOCK", "256"))
    result = run_kernel(report(SPAWN, WAIT), prog, harts=harts)
    assert said(result) == [1, L["WAIT_FAULTED"], L["CAUSE_DIV_ZERO"]], result.console


def test_sigreturn_refuses_a_frame_that_is_misaligned_or_not_there():
    # The kernel loads the frame's words itself: an address that is no
    # word's would trap in the kernel.
    program = report(
        *(
            f"li a0, SYS_SIGRETURN\n        li a1, {frame}\n        sys"
            for frame in ("V_USER - 5999", "V_USER - 6001", "0")
        )
    )
    assert said(run_kernel(program)) == [L["E_FAULT"]] * 3


# What follows is a program that signals itself: program 1, any process but
# init being one it may signal (KILL_ANY). Its handler r_h keeps the signals it
# was called with in r_log, the latest its last two digits.
RAISED = """
r_h:    lw    t0, r_log
        li    t1, 100
        mul   t0, t0, t1
        add   t0, t0, a0
        sw    t0, r_log
        li    a0, SYS_SIGRETURN
        sys
        .align 1
r_log:  .word 0
"""
LOG = "lw a0, r_log"
MASK = sigmask("SIG_BLOCK", "0")
# Every signal a mask may hold.
ALL = sum(1 << s for s in range(1, 31)) - (1 << L["SIGKILL"]) - (1 << L["SIGSTOP"])


def bits(*names: str) -> str:
    """The set of these signals."""
    return str(sum(1 << L[name] for name in names))


def itself(*steps: str, data: str = RAISED, how: str = "WAIT_EXITED"):
    """What program 1 prints as it does each step, its own number in s1; and
    how it must have ended."""
    init = f"""
        {SPAWN}
        {wait_for("s1")}
        li    t0, 1000
        mul   a0, a0, t0
        add   a1, a1, a0
        {EXIT_A1}"""
    me = "li a0, SYS_GETPID\n        sys\n        mv s1, a0"
    result = run_kernel(init, report(me, *steps, data=data))
    assert result.code_of(0) // 1000 == L[how], result.console
    return said(result)[1:], result.code_of(0) % 1000


def raised(sig: str) -> str:
    return kill(sig, on_behalf="KILL_ANY")


def test_a_mask_holds_every_signal_but_sigkill_and_sigstop():
    everything = sigmask("SIG_SETMASK", str(2**31 - 1))
    out, _ = itself(everything, MASK, sigmask("SIG_SETMASK", str(2**31)), MASK)
    assert out == [0, ALL, L["E_INVAL"], ALL]


def test_unblocking_and_blocking_change_only_the_signals_given():
    out, _ = itself(
        sigmask("SIG_SETMASK", bits("SIGUSR1", "SIGUSR2")),
        sigmask("SIG_BLOCK", bits("SIGUSR2", "SIGTERM")),
        sigmask("SIG_UNBLOCK", bits("SIGUSR1", "SIGHUP")),
        sigmask("SIG_SETMASK", bits("SIGHUP")),
        MASK,
    )
    want = [
        "0",
        bits("SIGUSR1", "SIGUSR2"),
        bits("SIGUSR1", "SIGUSR2", "SIGTERM"),
        bits("SIGUSR2", "SIGTERM"),
        bits("SIGHUP"),
    ]
    assert out == [int(w) for w in want]


@pytest.mark.parametrize("sig", ["SIGSTOP", "SIGTSTP", "SIGTTIN", "SIGTTOU"])
def test_each_stop_signal_stops_a_process(sig):
    steps = (SPAWN, kill(sig), kill("SIGCONT"), kill("SIGKILL"), WAIT)
    assert said(run_kernel(report(*steps), FOREVER)) == [
        1,
        L["KILL_STOPPED"],
        L["KILL_CAUGHT"],
        0,
        L["WAIT_KILLED"],
        L["SIGKILL"],
    ]


@pytest.mark.parametrize("sig", ["SIGTSTP", "SIGTTIN", "SIGTTOU"])
def test_a_continue_throws_a_waiting_stop_away(sig):
    # Else the process would stop as it unblocks it, for good.
    out, _ = itself(
        sigmask("SIG_SETMASK", bits(sig)),
        raised(sig),
        raised("SIGCONT"),
        sigmask("SIG_SETMASK", "0"),
    )
    assert out == [0, L["KILL_CAUGHT"], L["KILL_CAUGHT"], int(bits(sig))]


@pytest.mark.parametrize("sig", ["SIGTSTP", "SIGTTIN", "SIGTTOU"])
def test_a_stop_throws_a_waiting_continue_away(sig):
    # Whatever the stop signal itself does: here it is ignored.
    out, _ = itself(
        catch("SIGCONT", "r_h"),
        action(sig, "SIG_IGN"),
        sigmask("SIG_SETMASK", bits("SIGCONT", "SIGUSR1")),
        raised("SIGCONT"),
        raised(sig),
        sigmask("SIG_SETMASK", "0"),
        LOG,
    )
    assert out[-1] == 0


def test_a_blocked_signal_that_ends_the_process_waits_too():
    out, code = itself(
        sigmask("SIG_SETMASK", bits("SIGTERM")),
        raised("SIGTERM"),
        sigmask("SIG_SETMASK", "0"),
        "li a0, 77",
        how="WAIT_KILLED",
    )
    assert (out, code) == ([0, L["KILL_CAUGHT"]], L["SIGTERM"])


def test_a_blocked_stop_waits_until_the_process_unblocks_it():
    prog = child(
        f"""{sigmask("SIG_SETMASK", bits("SIGTSTP"))}
        {READY}
        {RECV}
        {sigmask("SIG_SETMASK", "0")}
        li    a1, 5
        {EXIT_A1}"""
    )
    stopped = (
        "li a0, SYS_WAITPID\n        mv a1, s1\n        li a2, WAIT_UNTRACED\n"
        "        sys\n        mv s2, a1\n        call putn\n        mv a0, s2"
    )
    steps = (SPAWN, RECV_WORD, kill("SIGTSTP"), send(1), stopped, kill("SIGCONT"), WAIT)
    assert said(run_kernel(report(*steps), prog)) == [
        1,
        1,
        L["KILL_CAUGHT"],
        0,
        L["WAIT_STOPPED"],
        L["SIGTSTP"],
        L["KILL_CAUGHT"],
        L["WAIT_EXITED"],
        5,
    ]


def test_a_signal_to_a_process_that_is_ending_does_nothing():
    # Its parent's kills follow each other, so on one hart it has not run since
    # the first: it is there still, and catches SIGUSR1 and ignores SIGCHLD.
    prog = child(f"{catch('SIGUSR1')}\n        {READY}\n        {FOREVER}")
    kills = [kill(s) for s in ("SIGTERM", "SIGUSR1", "SIGCHLD", "SIGSTOP", "SIGKILL")]
    keep = "\n        ".join(
        f"{k}\n        mv s{i + 2}, a0" for i, k in enumerate(kills)
    )
    steps = (SPAWN, RECV_WORD, keep, *(f"mv a0, s{i + 2}" for i in range(5)), WAIT)
    result = run_kernel(report(*steps), prog, harts=1)
    assert said(result)[3:] == [0] * 5 + [L["WAIT_KILLED"], L["SIGTERM"]]


def test_a_signal_to_a_stopped_process_leaves_its_registers_alone():
    # It is parked, not asleep in a call, so its a0 is its own. It exits with it
    # once its handler has run.
    prog = child(
        f"""{catch("SIGUSR1")}
        {READY}
        li    a0, 4242
1:      lw    t0, c_hits
        beqz  t0, 1b
        mv    a1, a0
        {EXIT_A1}"""
    )
    stops = "\n        ".join(["li a0, SYS_YIELD\n        sys"] * 3)
    steps = (SPAWN, RECV_WORD, stops, kill("SIGSTOP"), stops)
    steps += (kill("SIGUSR1"), kill("SIGCONT"), WAIT)
    assert said(run_kernel(report(*steps), prog))[-2:] == [L["WAIT_EXITED"], 4242]


def test_the_lowest_signal_waiting_is_taken_first():
    # Each one's frame goes on the one before, so its handler runs last.
    out, _ = itself(
        catch("SIGHUP", "r_h"),
        catch("SIGUSR1", "r_h"),
        catch("SIGUSR2", "r_h"),
        sigmask("SIG_SETMASK", str(ALL)),
        raised("SIGUSR1"),
        raised("SIGUSR2"),
        raised("SIGHUP"),
        sigmask("SIG_SETMASK", "0"),
        LOG,
    )
    assert out[-1] == L["SIGUSR2"] * 10000 + L["SIGUSR1"] * 100 + L["SIGHUP"]


def test_ignoring_a_signal_throws_away_that_one_alone():
    out, _ = itself(
        catch("SIGUSR1", "r_h"),
        catch("SIGUSR2", "r_h"),
        sigmask("SIG_SETMASK", str(ALL)),
        raised("SIGUSR1"),
        raised("SIGUSR2"),
        action("SIGUSR1", "SIG_IGN"),
        catch("SIGUSR1", "r_h"),
        sigmask("SIG_SETMASK", "0"),
        LOG,
    )
    assert out[-4:] == [L["SIG_CATCH"], L["SIG_IGN"], ALL, L["SIGUSR2"]]


@pytest.mark.parametrize("sig", ["SIGKILL", "SIGSTOP"])
def test_sigaction_leaves_sigkill_and_sigstop_their_default(sig):
    acts = [action(sig, a) for a in ("SIG_DFL", "SIG_IGN", "SIG_CATCH", "SIG_DFL")]
    want = [L["SIG_DFL"], L["E_INVAL"], L["E_INVAL"], L["SIG_DFL"]]
    assert said(run_kernel(report(*acts))) == want


def test_an_entry_is_kept_when_another_signal_gets_its_default():
    out, _ = itself(
        catch("SIGUSR1", "r_h"),
        "li a3, 0\n        " + action("SIGUSR2", "SIG_DFL"),
        "li a3, 0\n        " + action("SIGUSR2", "SIG_IGN"),
        raised("SIGUSR1"),
        LOG,
    )
    assert out[-1] == L["SIGUSR1"]


# A handler that keeps its registers and mask as it starts, and what is in its
# frame: r_got's words are a0, ra, sp - a1, the mask, the frame's address, and
# its SF_SIG, SF_MASK and pc - the address of r_pc.
LOOK = f"""
r_l:    la    t0, r_got
        sw    a0, 0(t0)
        sw    ra, 3(t0)
        sub   t1, sp, a1
        sw    t1, 6(t0)
        sw    a1, 12(t0)
        lw    t1, SF_SIG(a1)
        sw    t1, 15(t0)
        lw    t1, SF_MASK(a1)
        sw    t1, 18(t0)
        lw    t1, SF_PC(a1)
        la    t2, r_pc
        sub   t1, t1, t2
        sw    t1, 21(t0)
        mv    s8, a1
        {MASK}
        sw    a0, r_got + 9
        mv    a1, s8
        li    a0, SYS_SIGRETURN
        sys
        .align 1
r_got:  .words 8
"""


def test_a_handler_starts_as_the_frame_says():
    # From a stack one tryte off a word's address: the frame goes at the word
    # below. ra is 0 in it, and what the thread had is back after.
    kill_at = f"""li    ra, 4242
        addi  sp, sp, -2
        mv    s2, sp
        {raised("SIGUSR1")}
r_pc:   mv    s3, sp
        mv    s4, ra
        addi  sp, sp, 2
        sub   a0, s3, s2"""
    words = [f"lw a0, r_got + {3 * k}" for k in range(8)]
    under = "lw a0, r_got + 12\n        sub a0, s2, a0"
    out, _ = itself(
        catch("SIGUSR1", "r_l"),
        sigmask("SIG_SETMASK", bits("SIGHUP")),
        kill_at,
        "mv a0, s4",
        *words[:4],
        *words[5:],
        under,
        MASK,
        data=LOOK,
    )
    hup = int(bits("SIGHUP"))
    both = int(bits("SIGHUP", "SIGUSR1"))
    usr1 = L["SIGUSR1"]
    assert out[2:4] == [0, 4242]
    assert out[4:11] == [usr1, 0, 0, both, usr1, hup, 0]
    assert L["SIGFRAME"] < out[11] < L["SIGFRAME"] + 3
    assert out[12] == hup


def test_a_signal_with_no_room_for_its_frame_ends_the_process():
    for sp in ("0", f"V_USER + 9842 + {L['SIGFRAME']} - 6"):
        out, code = itself(
            catch("SIGUSR1", "r_h"),
            f"li sp, {sp}\n        {raised('SIGUSR1')}",
            how="WAIT_KILLED",
        )
        assert (len(out), code) == (1, L["SIGUSR1"])


def test_a_division_with_no_room_for_its_frame_is_a_fault():
    out, code = itself(
        catch("SIGFPE", "r_h"),
        "li sp, 0\n        li t0, 1\n        div t0, t0, zero",
        how="WAIT_FAULTED",
    )
    assert (len(out), code) == (1, L["CAUSE_DIV_ZERO"])


@pytest.mark.parametrize(
    "mask, then",
    [("-1", 0), (str(2**31), 0), (str(2**31 - 1), ALL), (str(1 << 10), 1 << 10)],
)
def test_sigreturn_takes_a_mask_only_as_far_as_it_is_one(mask, then):
    # The handler puts mask in its frame, and 4243 where t6 is kept, the last
    # of the registers.
    handler = f"""
r_m:    li    t0, {mask}
        sw    t0, SF_MASK(a1)
        li    t0, 4243
        sw    t0, SF_PC - 3(a1)
        li    a0, SYS_SIGRETURN
        sys
"""
    out, _ = itself(
        catch("SIGUSR1", "r_m"),
        raised("SIGUSR1") + "\n        mv a0, t6",
        MASK,
        data=handler,
    )
    assert out == [L["SIG_DFL"], 4243, then]


def test_a_threads_child_is_its_processs_and_starts_with_its_mask():
    # A thread of init blocks more than init's first does, and starts the child,
    # which exits with its mask once a SIGTERM, which init ignores, did nothing.
    thread = f"""
t_s:    {sigmask("SIG_BLOCK", bits("SIGUSR2"))}
        {SPAWN}
        {kill("SIGTERM")}
        {send(1)}
        {wait_for("s1")}
        li    a0, SYS_TEXIT
        sys
"""
    start = (
        "li a0, SYS_THREAD\n        la a1, t_s\n        li a2, V_USER - 3000\n"
        "        li a3, 0\n        li a4, 0\n        sys\n        mv s1, a0"
    )
    init = report(
        action("SIGTERM", "SIG_IGN"),
        sigmask("SIG_SETMASK", bits("SIGUSR1")),
        start + "\n        li a0, SYS_JOIN\n        mv a1, s1\n"
        "        li a2, JOIN_WAIT\n        sys\n        mv a0, a1",
        MASK,
        data=thread,
    )
    prog = f"""
        {RECV}
        {MASK}
        mv    a1, a0
        {EXIT_A1}"""
    first = int(bits("SIGUSR1"))
    assert said(run_kernel(init, prog)) == [0, 0, first, first]


# The handler puts 777 in its frame's word for r0 (word 13), which is no
# register, and keeps what each frame had there.
HANDLER = """
z_h:    lw    t0, z_n
        addi  t1, t0, 1
        sw    t1, z_n
        lw    t1, 39(a1)
        shi   t0, t0, 1
        la    t2, z_got
        add   t2, t2, t0
        sw    t1, 0(t2)
        li    t0, 777
        sw    t0, 39(a1)
        li    t0, 0
        sw    t0, SF_MASK(a1)
        li    a0, SYS_SIGRETURN
        sys
        .align 1
z_n:    .word 0
z_got:  .words 4
"""


def test_a_frame_holds_0_for_r0_after_a_sigreturn_that_did_not():
    # SIGUSR2 is blocked and waits while SIGUSR1's handler runs, whose frame
    # lets it in: sigreturn goes back straight into the second handler.
    prog = report(
        "li a0, SYS_GETPID\n        sys\n        mv s1, a0",
        catch("SIGUSR1", "z_h"),
        catch("SIGUSR2", "z_h"),
        sigmask("SIG_SETMASK", str(1 << L["SIGUSR2"])),
        raised("SIGUSR2"),
        raised("SIGUSR1"),
        "lw a0, z_n",
        "lw a0, z_got",
        "lw a0, z_got + 3",
        data=HANDLER,
    )
    init = f"{SPAWN}\n        {wait_for('s1')}\n        li a1, 0\n        {EXIT_A1}"
    result = run_kernel(init, prog)
    assert said(result)[-3:] == [2, 0, 0], result.console


def test_a_signal_that_waits_goes_to_the_handler_it_gets_meanwhile():
    out, _ = itself(
        sigmask("SIG_BLOCK", bits("SIGUSR1")),
        raised("SIGUSR1"),
        catch("SIGUSR1", "r_h"),
        sigmask("SIG_UNBLOCK", bits("SIGUSR1")),
        LOG,
    )
    assert out[-1] == L["SIGUSR1"]


def test_the_last_register_comes_back_after_a_handler():
    # t6, r13, is the last word of a frame's registers.
    out, _ = itself(
        catch("SIGUSR1", "r_h"),
        f"li t6, 4242\n        {raised('SIGUSR1')}\n        mv a0, t6",
        LOG,
    )
    assert out[-2:] == [4242, L["SIGUSR1"]]


def test_a_frame_that_runs_out_of_the_process_memory_is_refused():
    # Its first words are at the end of the process's page, the rest past it.
    out, _ = itself(
        "li a0, SYS_SIGRETURN\n        li a1, V_USER + 9840 - 30\n        sys"
    )
    assert out == [L["E_FAULT"]]


# The clock posts an alarm's SIGALRM under PROC, which comes before the
# record's lock it found the alarm under, so it gives that lock first
# (sched.tst, wake_sleepers): meanwhile the process can end and its slot
# take a new tenant, which must not get the signal. Three harts: A, in slot
# 1, sets a SIGALRM alarm and sleeps, so that the clock finds it on a hart
# not running A (a hart's own timer trap calls due before it requeues A, and
# A could not end until that hart's hold did). Once it rings the clock is
# held before PROC (alarm_hold), and init, which slept through the ring,
# kills A, waits for it and spawns Bs until one lands in slot 1. That B
# spins past the window's end and exits 7, so a stale SIGALRM would end it,
# and init exits with how its B ended. Timing, MEASURED 2026-12-31 plain:
# B reached slot 1 at 4.9M ticks, so the window (khold_ticks) lasts 15M,
# scaled for a checked kernel; the precondition below, stale_alarms, says
# whether the reuse still lands in it.
ALARM_AT = 400_000 * CHECKED_STEPS
KILL_AT = ALARM_AT + 60_000 * CHECKED_STEPS
ALARM_HELD = 15_000_000 * CHECKED_STEPS  # ticks
B_UNTIL = ALARM_AT + ALARM_HELD + 2_000_000 * CHECKED_STEPS


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_an_alarm_never_signals_its_slots_next_tenant():
    a = f"""
        li    a1, {ALARM_AT}
        li    a2, 0                    # the time's high word
        li    a3, ALARM_SIGNAL
        li    a0, SYS_ALARM
        sys
        li    a1, 0
        li    a2, 1                    # asleep long after: only the kill ends it
        li    a0, SYS_SLEEP
        sys
        j     ."""
    b = f"""
        li    a0, SYS_GETPID
        sys
        li    t0, 1
        bne   a0, t0, 9f
1:      csrr  t0, time
        li    t1, {B_UNTIL}
        blt   t0, t1, 1b
        li    a1, 7
        li    a0, SYS_EXIT
        sys
9:      li    a1, 0
        li    a0, SYS_EXIT
        sys"""
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a1, {KILL_AT}
        li    a2, 0
        li    a0, SYS_SLEEP
        sys
        {kill("SIGKILL")}
        {wait_for("s1")}
1:      li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s2, a0
        {wait_for("s2")}
        li    t0, 1
        bne   s2, t0, 1b
        li    t0, 1000
        mul   a0, a0, t0
        add   a1, a0, a1
        li    a0, SYS_EXIT
        sys"""
    kernel = kernel_with(
        "data.s", "alarm_hold: .word 0", f"alarm_hold: .word {ALARM_HELD}"
    )
    image = build(init, a, b, kernel=str(kernel))
    result = run_image(image, harts=3, max_steps=2_000_000_000)
    (stale,) = result.words([image.labels["stale_alarms"] + image.symbols["KOFF"]])
    assert result.code_of(0) == 1000 * L["WAIT_EXITED"] + 7, (stale, result.console)
    assert stale == 1, stale  # precondition: it came by the window, once
