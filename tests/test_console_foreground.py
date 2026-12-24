"""Who has the console, as the console server keeps it (tryst/consd): when
it goes back to nobody, what is done with a Ctrl-C typed ahead, what
CN_KEYS changes, and that a read which has ended is forgotten.

A process of another group than the foreground's that reads the console is
stopped with SIGTTIN, and one that reads while it is nobody's is not, so a
reader in a group of its own says which it is. In these builds the console
server is process 1, so init's children are 2 and up."""

import re

import pytest

from tests.kernel import DONE, EXIT, GETC, build, debug_session, wait_for
from tests.kernel import run as run_kernel
from tests.test_files import L, report, said
from tests.test_ipc import until_state
from tests.test_job_control import (
    JOIN_S1,
    PINFO,
    both,
    one_read,
    setpgrp,
    spawn_to,
    state,
    waitpid,
)
from tests.test_server_intr import WAIT, init_code, stopped_job_init, typed
from tests.test_signals import EXIT_A1, FOREVER, READY, RECV, catch, child, kill

HARTS = pytest.mark.parametrize("harts", [1, 3])
CTRL_C = "\x03"
CTRL_Z = "\x1a"

OWN_GROUP = setpgrp("PGRP_CHILDREN", "PGRP_NEW")  # each child from now leads one
GOING = (L["ST_READY"], L["ST_RUNNING"])
STOPPED = [L["WAIT_STOPPED"], L["SIGTTIN"]]
READ_X = [L["WAIT_EXITED"], ord("x")]  # a reader that got the x


def name(pid: str, op: str = "CN_FOREGROUND") -> str:
    """Give the console to the process in register pid, or one named so."""
    load = "mv" if re.fullmatch(r"[ast]\d", pid) else "li"
    return f"CALL_CONSOLE\n        li a2, {op}\n        {load} a3, {pid}\n        sys"


def tell(pid: str) -> str:
    return f"li a0, SYS_SEND\n        mv a1, {pid}\n        li a2, 1\n        sys"


# Wait for init's word, then end.
ENDS_WHEN_TOLD = f"""
        .gp   USER_GP
        {RECV}
        li    a1, 0
        {EXIT}"""


# --- when the console goes back to nobody -----------------------------------


@HARTS
def test_the_console_is_nobodys_once_the_process_that_named_it_ends(harts):
    # Program 1 gives the console to init, which goes on, and ends. The
    # reader is then no background reader.
    namer = f"""
        .gp   USER_GP
        {name("0")}
        mv    a1, a0
        {EXIT}"""
    init = report(
        OWN_GROUP,
        spawn_to("s1"),
        both(wait_for("s1")),
        spawn_to("s2", 2),
        both(waitpid("s2")),
    )
    result = run_kernel(init, namer, one_read(""), input="x", console=True, harts=harts)
    got = said(result)
    assert got[2:4] == [L["WAIT_EXITED"], 0], result.console  # it was named
    assert got[-2:] == READ_X, result.console


@HARTS
def test_the_console_is_nobodys_once_a_foreground_that_leads_no_group_ends(harts):
    # The foreground is a member of a group whose leader goes on, since
    # nobody tells it to end.
    init = report(
        OWN_GROUP,
        spawn_to("s1"),
        JOIN_S1,
        spawn_to("s2"),
        name("s2"),
        tell("s2"),
        wait_for("s2"),
        OWN_GROUP,
        spawn_to("s3", 2),
        both(waitpid("s3")),
        kill("SIGKILL", "s1"),
    )
    result = run_kernel(
        init,
        ENDS_WHEN_TOLD,
        one_read(""),
        input="x",
        console=True,
        harts=harts,
    )
    assert said(result)[-3:-1] == READ_X, result.console


@HARTS
def test_a_group_keeps_the_console_when_its_leader_ends(harts):
    # The rest of the group goes on, not told to end, so a reader of
    # another is stopped.
    init = report(
        OWN_GROUP,
        spawn_to("s1"),
        JOIN_S1,
        spawn_to("s2"),
        name("s1"),
        tell("s1"),
        wait_for("s1"),
        OWN_GROUP,
        spawn_to("s3", 2),
        both(waitpid("s3")),
        kill("SIGKILL", "s2"),
        kill("SIGKILL", "s3"),
    )
    result = run_kernel(
        init,
        ENDS_WHEN_TOLD,
        one_read(""),
        input="x",
        console=True,
        harts=harts,
    )
    assert said(result)[-4:-2] == STOPPED, result.console


@HARTS
def test_a_console_given_to_nobody_is_read_by_any_group(harts):
    init = report(
        OWN_GROUP,
        spawn_to("s1"),
        name("s1"),
        name("NO_FOREGROUND"),
        spawn_to("s2", 2),
        both(waitpid("s2")),
        kill("SIGKILL", "s1"),
    )
    result = run_kernel(
        init, FOREVER, one_read(""), input="x", console=True, harts=harts
    )
    assert said(result)[-3:-1] == READ_X, result.console


@HARTS
def test_a_background_read_stops_the_readers_whole_group(harts):
    # The group's leader reads nothing, and is stopped with the reader.
    init = report(
        name("0"),
        OWN_GROUP,
        spawn_to("s1"),
        JOIN_S1,
        spawn_to("s2", 2),
        both(waitpid("s2")),
        both(waitpid("s1")),
        kill("SIGKILL", "s1"),
        kill("SIGKILL", "s2"),
    )
    result = run_kernel(init, FOREVER, one_read(""), console=True, harts=harts)
    assert said(result)[-6:-2] == STOPPED * 2, result.console


# --- which processes a key is for --------------------------------------------


@HARTS
def test_ctrl_c_ends_a_foreground_that_leads_no_group_and_not_its_group(harts):
    init = report(
        OWN_GROUP,
        spawn_to("s1"),
        JOIN_S1,
        spawn_to("s2"),
        name("s2"),
        both(wait_for("s2")),
        state("s1"),
        kill("SIGKILL", "s1"),
        data=PINFO,
    )
    result = run_kernel(init, FOREVER, input=CTRL_C, console=True, harts=harts)
    got = said(result)
    assert got[-4:-2] == [L["WAIT_KILLED"], L["SIGINT"]], result.console
    assert got[-2] in GOING, result.console


@HARTS
def test_ctrl_c_and_ctrl_z_are_input_while_the_foreground_takes_them_as_keys(harts):
    init = report(
        OWN_GROUP,
        spawn_to("s1"),
        name("s1", "CN_KEYS"),
        GETC,
        GETC,
        GETC,
        state("s1"),
        kill("SIGKILL", "s1"),
        data=PINFO,
    )
    result = run_kernel(
        init, FOREVER, input=CTRL_C + CTRL_Z + "x", console=True, harts=harts
    )
    got = said(result)
    assert got[-5:-2] == [ord(CTRL_C), ord(CTRL_Z), ord("x")], result.console
    assert got[-2] in GOING, result.console


@HARTS
def test_a_ctrl_c_typed_while_nobody_reads_ends_a_running_foreground(harts):
    # Typed after the server has looked at the console and found nothing,
    # and init has named the foreground, which the F says.
    init = f"""
        .gp   USER_GP
        {spawn_to("s1")}
        {name("s1")}
        li    a1, 'F'
        li    a0, SYS_PUTC
        sys
        {wait_for("s1")}
        mv    a1, a0
        {EXIT}"""
    image = build(init, FOREVER, console=True)
    session = debug_session(image, typed(CTRL_C), harts=harts)
    assert "F" in session.split("=> ")[0].partition("starting init")[2], session
    assert init_code(session) == L["WAIT_KILLED"], session


@HARTS
def test_the_console_is_nobodys_once_ctrl_c_has_ended_its_foreground(harts):
    # A leader, whose own end would leave the console to its group.
    init = report(
        OWN_GROUP,
        spawn_to("s1"),
        name("s1"),
        both(wait_for("s1")),
        spawn_to("s2", 2),
        both(waitpid("s2")),
    )
    result = run_kernel(
        init, FOREVER, one_read(""), input=CTRL_C + "x", console=True, harts=harts
    )
    got = said(result)
    assert got[-5:-3] == [L["WAIT_KILLED"], L["SIGINT"]], result.console
    assert got[-2:] == READ_X, result.console


# --- input the server holds when a foreground is named ------------------------

# The foreground has ended before it is named, so the server takes in all
# that is typed, looking for a key, and a Ctrl-C there ends nothing and is
# kept.
TYPED_AHEAD = (
    OWN_GROUP,
    spawn_to("s1"),
    until_state("s1", "ST_ZOMBIE"),
    name("s1"),
)


@HARTS
def test_a_key_typed_ahead_takes_what_came_before_it_and_leaves_the_rest(harts):
    init = report(
        *TYPED_AHEAD,
        spawn_to("s2", 2),
        name("s2"),
        both(wait_for("s2")),
        GETC,
        GETC,
        GETC,
        data=PINFO,
    )
    result = run_kernel(
        init,
        DONE,
        FOREVER,
        input="ab" + CTRL_C + "cd",
        console=True,
        harts=harts,
    )
    assert said(result)[-5:] == [
        *(L["WAIT_KILLED"], L["SIGINT"]),
        *(ord("c"), ord("d"), L["GETC_NONE"]),
    ], result.console


@HARTS
def test_a_ctrl_c_typed_ahead_stays_input_for_a_foreground_that_takes_keys(harts):
    init = report(
        *TYPED_AHEAD,
        spawn_to("s2", 2),
        name("s2", "CN_KEYS"),
        GETC,
        GETC,
        state("s2"),
        kill("SIGKILL", "s2"),
        data=PINFO,
    )
    result = run_kernel(
        init,
        DONE,
        FOREVER,
        input=CTRL_C + "x",
        console=True,
        harts=harts,
    )
    got = said(result)
    assert got[-4:-2] == [ord(CTRL_C), ord("x")], result.console
    assert got[-2] in GOING, result.console


@HARTS
def test_a_ctrl_c_typed_ahead_that_ends_nothing_again_is_still_input(harts):
    # Two foregrounds, one after the other, that had ended when named.
    init = report(
        *TYPED_AHEAD,
        spawn_to("s2"),
        until_state("s2", "ST_ZOMBIE"),
        name("s2"),
        GETC,
        GETC,
        data=PINFO,
    )
    result = run_kernel(init, DONE, input="a" + CTRL_C, console=True, harts=harts)
    assert said(result)[-2:] == [ord("a"), ord(CTRL_C)], result.console


# --- a read that has ended is forgotten ---------------------------------------


@HARTS
def test_a_reader_that_ended_is_forgotten_and_its_number_free_for_another(harts):
    # The reader is killed while its read is held, and another process
    # takes its number and reads nothing. Were the read still there, that
    # one would be a background reader once init has the console, and be
    # stopped. init exits with its state. Numbers are given out in turn,
    # so init starts processes until this one's comes round. The x comes
    # after that and after init has the console, which the F says: any
    # sooner, it would go to the old read and end it.
    init = f"""
        .gp   USER_GP
        {OWN_GROUP}
        {spawn_to("s1")}
        {until_state("s1", "ST_REPLY")}
        {kill("SIGKILL", "s1")}
        {wait_for("s1")}
again:  {spawn_to("s2", 2)}
        beq   s2, s1, found
        {kill("SIGKILL", "s2")}
        {wait_for("s2")}
        j     again
found:  {name("0")}
        li    a1, 'F'
        li    a0, SYS_PUTC
        sys
        {GETC}
        {state("s2")}
        mv    s3, a0
        {kill("SIGKILL", "s2")}
        mv    a1, s3
        {EXIT}
{PINFO}"""
    image = build(init, one_read(""), FOREVER, console=True)
    script = f"step 12000000\ninput x\n{WAIT}eof\ncontinue\n"
    session = debug_session(image, script, harts=harts)
    assert "F" in session.split("=> ")[0].partition("starting init")[2], session
    assert init_code(session) in GOING, session


@HARTS
def test_a_read_that_a_signal_ended_is_forgotten(harts):
    # The reader's handler runs and it reads no more. Were the read still
    # there, it would be stopped as a background reader once init has the
    # console.
    reader = child(
        f"""{catch("SIGUSR1")}
        {GETC}
        mv    s1, a0
        {READY}
        li    t0, E_INTR
        beq   s1, t0, 1f
        li    a1, 0
        {EXIT_A1}
{FOREVER}"""
    )
    init = f"""
        .gp   USER_GP
        {OWN_GROUP}
        {spawn_to("s1")}
        {until_state("s1", "ST_REPLY")}
        {kill("SIGUSR1", "s1")}
        {RECV}
        {name("0")}
        {GETC}
        {state("s1")}
        mv    s3, a0
        {kill("SIGKILL", "s1")}
        mv    a1, s3
        {EXIT}
{PINFO}"""
    image = build(init, reader, console=True)
    session = debug_session(image, typed("x"), harts=harts)
    assert init_code(session) in GOING, session


@HARTS
def test_ctrl_z_stops_two_readers_of_a_job_before_either_gets_what_follows(harts):
    # The kernel tells the server of each stopped reader in turn. Between
    # the two, the second still has its read, and must not be given the q
    # typed with the key: it is init's, and the r after it.
    told = f"""
        .gp   USER_GP
        {READY}
        {RECV}
1:      {GETC}
        li    t0, E_INTR
        beq   a0, t0, 1b
        mv    a1, a0
        {EXIT}"""
    join = f"""
        {JOIN_S1}
        {spawn_to("s2")}
        {RECV}
        {tell("s2")}
        {until_state("s2", "ST_REPLY")}"""
    image = build(stopped_job_init(join) + PINFO, told, console=True)
    session = debug_session(image, typed(CTRL_Z + "q", "r"), harts=harts)
    assert init_code(session) == ord("q") * 1000 + ord("r"), session
