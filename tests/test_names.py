"""Server names (tryst/kernel/names.tst): register, lookup, waiting for a name,
and names going with their server."""

import pytest

from tests.kernel import EXIT, build, exit_with, kernel_with, run, run_image, wait_for
from tests.test_brk import HEAP_START, brk
from tests.test_files import L, report, said
from tests.test_files import run as run_files
from tests.test_threads import join, texit, thread


def register(name: str, version: int | str) -> str:
    load = "la" if name.isidentifier() else "li"  # a label, or an address
    return f"""
        li    a0, SYS_REGISTER
        {load}    a1, {name}
        li    a2, {version}
        sys"""


def lookup(name: str, how: str = "LOOKUP_NOW", pid: str = "zero") -> str:
    return f"""
        li    a0, SYS_LOOKUP
        la    a1, {name}
        li    a2, {how}
        mv    a3, {pid}
        sys"""


VERSION = "        mv    a0, a1"  # print what lookup left in a1


def strings(**texts: str) -> str:
    return "".join(f'{label}: .string "{text}"\n' for label, text in texts.items())


def test_a_registered_name_is_found_with_its_version():
    program = report(
        register("abc", 3),
        lookup("abc"),
        lookup("abc") + "\n" + VERSION,
        lookup("ab"),  # names match whole: neither a prefix
        lookup("abcd"),  # nor a longer name
        register("abc", 4),  # its own name again: a new version
        lookup("abc") + "\n" + VERSION,
        register("eight", 1),
        lookup("eight"),
        data=strings(abc="abc", ab="ab", abcd="abcd", eight="abcdefgh"),
    )
    assert said(run(program)) == [0, 0, 3, L["E_NOENT"], L["E_NOENT"], 0, 4, 0, 0]


def test_what_cannot_be_registered_says_why():
    program = report(
        register("abc", 0),
        register("abc", -1),
        register("empty", 1),
        register("nine", 1),
        register("0", 1),  # not the caller's memory
        lookup("empty"),
        lookup("nine"),
        data=strings(abc="abc", empty="", nine="abcdefghi"),
    )
    assert said(run(program)) == [
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_NAMETOOLONG"],
        L["E_FAULT"],
        L["E_INVAL"],
        L["E_NAMETOOLONG"],
    ]


def test_the_kernel_keeps_nsrv_names():
    n = L["NSRV"]
    labels = {f"n{i}": f"name{i}" for i in range(n + 1)}
    program = report(
        *(register(label, i + 1) for i, label in enumerate(labels)),
        *(lookup(label) + "\n        mv    a0, a1" for label in list(labels)[:n]),
        lookup("other"),  # name0 but for its first code point
        data=strings(**labels, other="game0"),
    )
    assert said(run(program)) == [
        *[0] * n,
        L["E_NOSPC"],
        *range(1, n + 1),
        L["E_NOENT"],
    ]


def test_all_the_names_of_a_server_that_ends_go():
    labels = {f"n{i}": f"name{i}" for i in range(L["NSRV"])}
    own = {f"s{label}": name for label, name in labels.items()}
    server = (
        "\n".join(register(label, 1) for label in own)
        + f"\n        {exit_with('a0')}\n"
        + strings(**own)
    )
    program = report(
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
        wait_for("s1") + "\n        mv    a0, a1",
        *(lookup(label) for label in labels),
        data=strings(**labels),
    )
    assert said(run(program, server)) == [1, 0, *[L["E_NOENT"]] * L["NSRV"]]


# A server that lets init run first, so that init's lookup waits for it,
# registers "srv" with version 7, and then waits for a message forever.
SERVER = """
        .gp   USER_GP
        li    s1, 20
1:      li    a0, SYS_YIELD
        sys
        addi  s1, s1, -1
        bnez  s1, 1b
        li    a0, SYS_REGISTER
        la    a1, srv_name
        li    a2, 7
        sys
        li    a0, SYS_RECV
        sys
srv_name: .string "srv"
"""


def test_a_lookup_waits_for_the_name_and_the_name_goes_with_its_server():
    init = report(
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
        lookup("srv", "LOOKUP_WAIT"),
        lookup("srv") + "\n" + VERSION,
        register("srv", 1),  # somebody else's
        "li a0, SYS_KILL\n        li a3, SIGKILL\n        mv a1, s1\n"
        "        li a2, FOR_SELF\n        sys",
        "li a0, SYS_WAIT\n        mv a1, s1\n        sys",
        lookup("srv"),  # gone with it
        register("srv", 1),  # and free again
        data=strings(srv="srv"),
    )
    assert said(run(init, SERVER)) == [
        1,
        1,
        7,
        L["E_EXIST"],
        0,
        L["WAIT_KILLED"],
        L["E_NOENT"],
        0,
    ]


def test_waiting_for_a_name_nobody_will_register_is_a_deadlock():
    program = report(lookup("none", "LOOKUP_WAIT"), data=strings(none="none"))
    result = run(program)
    assert result.exit_code == 1
    assert "deadlock" in result.console


def test_a_process_waiting_for_a_name_can_be_killed():
    child = f"""
        .gp   USER_GP
        {lookup("none", "LOOKUP_WAIT")}
        mv    a1, a0
        {EXIT}
none:   .string "none"
"""
    init = report(
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
        "li a0, SYS_YIELD\n        sys",
        "li a0, SYS_KILL\n        li a3, SIGKILL\n        mv a1, s1\n"
        "        li a2, FOR_SELF\n        sys",
        "li a0, SYS_WAIT\n        mv a1, s1\n        sys",
    )
    assert said(run(init, child)) == [1, 0, 0, L["WAIT_KILLED"]]


def test_a_second_file_server_finds_the_name_taken_and_leaves():
    # The harness starts the disk server and the file server, program 4,
    # first; this starts another file server and reads how it ended.
    program = report(
        "li a0, SYS_SPAWN\n        li a1, 4\n        sys\n        mv s1, a0",
        "li a0, SYS_WAIT\n        mv a1, s1\n        sys\n        mv s2, a1",
        "mv a0, s2",
    )
    assert said(run_files(program)) == [3, L["WAIT_EXITED"], L["E_EXIST"]]


# A child that lets its parent's lookup start waiting, then exits without
# registering anything.
QUITTER = """
        .gp   USER_GP
        li    s1, 20
1:      li    a0, SYS_YIELD
        sys
        addi  s1, s1, -1
        bnez  s1, 1b
        li    a0, SYS_EXIT
        li    a1, 0
        sys
"""


def test_a_lookup_while_a_process_lives_ends_with_it():
    # The child ends without registering: the wait ends with E_NOPROC, and
    # the child is still there to wait for.
    init = report(
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
        lookup("srv", "LOOKUP_WHILE", "s1"),
        "li a0, SYS_WAIT\n        mv a1, s1\n        sys",
        lookup("srv", "LOOKUP_WHILE", "s1"),  # ended already
        data=strings(srv="srv"),
    )
    assert said(run(init, QUITTER)) == [
        1,
        L["E_NOPROC"],
        L["WAIT_EXITED"],
        L["E_NOPROC"],
    ]


def test_a_lookup_while_a_process_lives_finds_its_name():
    init = report(
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
        lookup("srv", "LOOKUP_WHILE", "s1") + "\n" + VERSION,
        data=strings(srv="srv"),
    )
    assert said(run(init, SERVER)) == [1, 7]


def test_a_lookup_while_no_process_lives_fails_at_once():
    init = report(
        "li s1, 13" + lookup("srv", "LOOKUP_WHILE", "s1"),  # never started
        "li s1, -1" + lookup("srv", "LOOKUP_WHILE", "s1"),
        "li s1, NPROC" + lookup("srv", "LOOKUP_WHILE", "s1"),
        data=strings(srv="srv"),
    )
    assert said(run(init)) == [L["E_NOPROC"]] * 3


def test_a_threads_name_is_the_threads_and_goes_with_it():
    program = report(
        thread("t_srv") + "\n        mv    s1, a0",
        lookup("abc", "LOOKUP_WAIT"),
        register("abc", 2),  # not the first thread's
        "li a0, 1\n        sw a0, t_go",
        join("s1"),
        lookup("abc"),
        data=strings(abc="abc")
        + f"""
t_srv:  {register("abc", 1)}
1:      li    a0, SYS_YIELD
        sys
        lw    t0, t_go
        beqz  t0, 1b
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
        .align 1
t_go:   .word 0
""",
    )
    assert said(run(program)) == [1, 1, L["E_EXIST"], 1, 0, L["E_NOENT"]]


def test_a_lookup_that_asks_for_no_known_way_does_not_wait():
    program = report(lookup("abc", "-1"), lookup("abc", "3"), data=strings(abc="abc"))
    assert said(run(program)) == [L["E_NOENT"]] * 2


def test_a_name_may_run_on_into_the_next_page_but_not_out_of_memory():
    # The heap's first two pages, "abcde" with three of it on the second;
    # and eight code points with no 0 at the end of the last page.
    def write(at: str, text: str, end: bool = True) -> str:
        return (
            f"        li    t0, {at}\n"
            + "".join(
                f"        li    t1, {ord(c)}\n        st    t1, {i}(t0)\n"
                for i, c in enumerate(text)
            )
            + (f"        st    zero, {len(text)}(t0)\n" if end else "")
        )

    cross, last = f"{HEAP_START} + PAGE - 3", f"{HEAP_START} + 2 * PAGE - 8"
    program = report(
        brk(f"{HEAP_START} + PAGE + 1") + "\n        li    a0, 0",
        write(cross, "abcde") + write(last, "abcdefgh", False) + register(cross, 5),
        lookup("abcde"),
        register(last, 5),
        data=strings(abcde="abcde"),
    )
    assert said(run(program)) == [0, 0, 0, L["E_FAULT"]]


def test_a_name_goes_with_the_thread_that_registered_it():
    init = report(
        f"{thread('worker')}\n        mv    s1, a0",
        join("s1"),
        lookup("srv"),
        data=f"worker: {register('srv', 7)}\n        {texit(0)}\n" + strings(srv="srv"),
    )
    assert said(run(init, "1:      j 1b"))[1:] == [0, L["E_NOENT"]]


# kernel/data.s: how long lookup waits, in ticks, between finding no name and
# sleeping for one.
LOOKUP_HOLD = "lookup_hold: .word 0"
LOOKUP_HELD = 4_000_000  # ticks

# A server that registers "srv" once the clock is past 1,500,000, well into
# init's lookup's window, and tells init when it began to.
LATE_SERVER = f"""
        .gp   USER_GP
1:      csrr  t0, time
        li    t1, 1500000
        blt   t0, t1, 1b
        csrr  s1, time
        {register("srv_name", 7)}
        li    a0, SYS_SEND
        li    a1, 0
        mv    a2, s1
        sys
        li    a0, SYS_RECV
        sys
srv_name: .string "srv"
"""


@pytest.mark.parametrize("harts", [2, 3])
def test_a_name_registered_as_a_lookup_goes_to_sleep_wakes_it(harts):
    # lookup (C4c1) finds no name and sleeps in one hold of NAMES, under
    # which register wakes the lookups. A register in between (lookup_hold)
    # waits for that hold, and so finds the lookup asleep and wakes it. init
    # prints the clock before its lookup, the server it found, and when the
    # register began.
    init = report(
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
        "csrr a0, time",
        lookup("srv", "LOOKUP_WAIT"),
        "li a0, SYS_RECV\n        sys\n        mv a0, a1",
        "li a0, SYS_KILL\n        li a3, SIGKILL\n        mv a1, s1\n"
        "        li a2, FOR_SELF\n        sys",
        "li a0, SYS_WAIT\n        mv a1, s1\n        sys",
        data=strings(srv="srv"),
    )
    kernel = kernel_with("data.s", LOOKUP_HOLD, f"lookup_hold: .word {LOOKUP_HELD}")
    image = build(init, LATE_SERVER, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=400_000_000)
    assert result.exit_code == 0, result.console[-400:]
    _, before, found, began, _, how = said(result)
    assert before < began < before + LOOKUP_HELD // 2, result.console  # in it
    assert found == 1 and how == L["WAIT_KILLED"], result.console
