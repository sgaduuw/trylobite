"""Users: each process's user and group ids (tryst/kernel/cred.tst),
inherited from its parent, changed by setuid, setgid and setgroups by
Unix's rules, and what kill lets one user do to another's processes."""

import pytest

from tests.kernel import EXIT, exit_with, join, run, thread, wait_for
from tools import fs

E_NOPROC = -2  # include/layout.s
E_INVAL = -10
E_PERM = -21
SIGKILL = 9


def getcred(who: str = "FOR_SELF") -> str:
    """getcred into cred: a0 = its result."""
    return f"""
        li    a0, SYS_GETCRED
        li    a1, {who}
        la    a2, cred
        sys"""


def set_ids(call: str, r: str, e: str, s: str) -> str:
    return f"""
        li    a0, {call}
        li    a1, {r}
        li    a2, {e}
        li    a3, {s}
        sys"""


# Exit with the word at offset `at` of cred: one id.
def exit_cred(at: str) -> str:
    return f"""
        la    t0, cred
        lw    a1, {at}(t0)
        {EXIT}"""


CRED = "cred:   .words CRED / 3"

# A child that waits for a message, so that it is there until sent one.
WAITER = f"li a0, SYS_RECV\n        sys\n        {exit_with('a1')}"


def test_init_and_so_everything_runs_as_root():
    init = f"""
        {getcred()}
        bnez  a0, 9f
        la    t0, cred
        li    a1, 0
        li    t1, 0
1:      add   t2, t0, t1
        lw    t2, 0(t2)
        add   a1, a1, t2               # the sum of every id: 0 for root
        addi  t1, t1, 3
        li    t2, CRED
        blt   t1, t2, 1b
9:      {EXIT}
{CRED}
"""
    result = run(init)
    assert result.code_of(0) == 0, result.console


def test_a_child_runs_as_its_parent_does():
    init = f"""
        {set_ids("SYS_SETGID", "12", "13", "14")}
        {set_ids("SYS_SETUID", "5", "6", "7")}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {exit_with("a1")}
"""
    child = f"""
        {getcred()}
        la    t0, cred
        lw    a1, CR_RUID(t0)
        lw    t1, CR_EUID(t0)
        li    t2, 10
        mul   a1, a1, t2
        add   a1, a1, t1
        lw    t1, CR_SUID(t0)
        mul   a1, a1, t2
        add   a1, a1, t1
        lw    t1, CR_EGID(t0)
        li    t2, 1000
        mul   t1, t1, t2
        add   a1, a1, t1               # 567 and egid 13: 13567
        {EXIT}
{CRED}
"""
    result = run(init, child)
    assert result.code_of(1) == 13567, result.console


def test_only_root_names_any_id():
    # Root becomes real 5, effective and saved 6: it may then swap
    # between the two it has, but not take a third, nor become root.
    init = f"""
        {set_ids("SYS_SETUID", "5", "6", "6")}
        bnez  a0, 9f
        {set_ids("SYS_SETUID", "KEEP_ID", "5", "KEEP_ID")}
        bnez  a0, 9f
        {set_ids("SYS_SETUID", "KEEP_ID", "6", "KEEP_ID")}
        bnez  a0, 9f
        {set_ids("SYS_SETUID", "KEEP_ID", "7", "KEEP_ID")}
        mv    s1, a0                   # E_PERM
        {set_ids("SYS_SETUID", "0", "KEEP_ID", "KEEP_ID")}
        add   s1, s1, a0               # E_PERM again
        {set_ids("SYS_SETGID", "3", "3", "3")}
        add   s1, s1, a0               # and for groups: not root now
        {getcred()}
        la    t0, cred
        lw    t1, CR_EUID(t0)          # 6: the refusals changed nothing
        li    t2, 100
        mul   s1, s1, t2
        add   a0, s1, t1
9:      {exit_with("a0")}
{CRED}
"""
    assert run(init).code_of(0) == 100 * 3 * E_PERM + 6


def test_a_negative_id_is_not_one():
    init = f"""
        {set_ids("SYS_SETUID", "-5", "KEEP_ID", "KEEP_ID")}
        {exit_with("a0")}
"""
    assert run(init).code_of(0) == E_INVAL


def test_supplementary_groups_are_roots_to_give():
    init = f"""
        li    a0, SYS_SETGROUPS
        la    a1, groups
        li    a2, 2
        sys
        bnez  a0, 9f
        {getcred()}
        la    t0, cred
        lw    a0, CR_NGROUPS(t0)       # 2
        lw    t1, CR_GROUPS(t0)        # 20
        add   a0, a0, t1
        lw    t1, CR_GROUPS + 3(t0)    # 300
        add   s1, a0, t1
        {set_ids("SYS_SETUID", "5", "5", "5")}
        li    a0, SYS_SETGROUPS
        la    a1, groups
        li    a2, 0
        sys
        li    t0, 1000
        mul   a0, a0, t0
        add   a0, a0, s1               # E_PERM * 1000 + 322
9:      {exit_with("a0")}
groups: .word 20, 300
{CRED}
"""
    assert run(init).code_of(0) == 1000 * E_PERM + 322


def test_too_many_groups_are_refused():
    init = f"""
        li    a0, SYS_SETGROUPS
        la    a1, groups
        li    a2, NGROUPS + 1
        sys
        {exit_with("a0")}
groups: .words NGROUPS + 1
"""
    assert run(init).code_of(0) == E_INVAL


def test_getcred_reads_another_process_and_not_a_free_slot():
    # Process 1, started as root, then init becomes user 5: what process
    # 1 runs as stays its own.
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {set_ids("SYS_SETUID", "5", "5", "5")}
        li    a0, SYS_GETCRED
        mv    a1, s1
        la    a2, cred
        sys
        bnez  a0, 9f
        la    t0, cred
        lw    s2, CR_EUID(t0)          # 0
        {getcred("20")}
        li    t0, 10
        mul   a0, a0, t0
        add   s2, s2, a0               # E_NOPROC * 10
        li    a0, SYS_SEND             # let it go
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        mv    a0, s2
9:      {exit_with("a0")}
{CRED}
"""
    assert run(init, WAITER).code_of(0) == 10 * E_NOPROC


def test_kill_any_reaches_only_your_own_processes():
    # Init starts a reader as root, becomes user 5 and tries to kill it:
    # refused. Then it starts another as user 5, which it may kill.
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {set_ids("SYS_SETUID", "5", "5", "5")}
        li    a0, SYS_KILL
        mv    a1, s1
        li    a2, KILL_ANY
        li    a3, SIGKILL
        sys
        mv    s3, a0                   # E_PERM
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s2, a0
        li    a0, SYS_KILL
        mv    a1, s2
        li    a2, KILL_ANY
        li    a3, SIGKILL
        sys
        li    t0, 10
        mul   s3, s3, t0
        add   s3, s3, a0               # 0: sent
        {wait_for("s2")}
        li    a0, SYS_SEND             # let the first go
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        {exit_with("s3")}
"""
    result = run(init, WAITER, WAITER)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 10 * E_PERM
    assert "process 2 killed" in result.console


IDS = {"SYS_SETUID": "CR_RUID", "SYS_SETGID": "CR_RGID"}


def show(*ids: str) -> str:
    """Print these CR_ words of the caller, a space after each."""
    return getcred() + "".join(
        f"""
        la    t0, cred
        lw    a0, {at}(t0)
        call  num"""
        for at in ids
    )


# Print a0, from 0 to 999, as three digits and a space.
NUM = """
num:    li    t0, 100
        div   t1, a0, t0
        rem   t2, a0, t0
        li    t0, 10
        div   t3, t2, t0
        rem   t4, t2, t0
        la    t5, text
        addi  t1, t1, '0'
        st    t1, 0(t5)
        addi  t3, t3, '0'
        st    t3, 1(t5)
        addi  t4, t4, '0'
        st    t4, 2(t5)
        li    a0, SYS_PUTS
        mv    a1, t5
        sys
        ret
text:   .string "000 "
        .align 1
"""
ALL_IDS = [f"CR_{x}" for x in ("RUID", "EUID", "SUID", "RGID", "EGID", "SGID")]


def shown(result) -> list[int]:
    return [int(w) for w in result.after_boot.split() if w.isdigit() and len(w) == 3]


def test_a_child_has_each_of_its_parents_ids_and_all_its_groups():
    init = f"""
        {set_ids("SYS_SETGID", "11", "12", "13")}
        li    a0, SYS_SETGROUPS
        la    a1, groups
        li    a2, NGROUPS
        sys
        {set_ids("SYS_SETUID", "21", "22", "23")}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {exit_with("zero")}
groups: .word 31, 32, 33, 34, 35, 36, 37, 38, 39
"""
    groups = [f"CR_GROUPS + {3 * k}" for k in range(fs.L["NGROUPS"])]
    child = f"""
        {show(*ALL_IDS, "CR_NGROUPS", *groups)}
        {exit_with("zero")}
{NUM}
{CRED}
"""
    assert shown(run(init, child)) == [21, 22, 23, 11, 12, 13, 9, *range(31, 40)]


@pytest.mark.parametrize("call", IDS)
@pytest.mark.parametrize("which", range(3))
def test_anyone_may_take_each_of_the_three_ids_it_has(call, which):
    # User 1 with the three ids 5, 6 and 7 makes any one of them all three.
    mine = ["5", "6", "7"]
    init = f"""
        {set_ids("SYS_SETGID", *mine)}
        {set_ids("SYS_SETUID", *mine)}
        {set_ids(call, *[mine[which]] * 3)}
        bnez  a0, 9f
        {show(*ALL_IDS)}
        li    a0, 0
9:      {exit_with("a0")}
{NUM}
{CRED}
"""
    result = run(init)
    assert result.code_of(0) == 0, result.console
    changed, kept = [5 + which] * 3, [5, 6, 7]
    assert shown(result) == (changed + kept if call == "SYS_SETUID" else kept + changed)


@pytest.mark.parametrize("call", IDS)
def test_all_three_ids_change_or_none(call):
    # The third is not the caller's to take, so the first two stay.
    init = f"""
        {set_ids("SYS_SETGID", "5", "6", "7")}
        {set_ids("SYS_SETUID", "5", "6", "7")}
        {set_ids(call, "7", "7", "8")}
        mv    s1, a0
        {show(*ALL_IDS)}
        {exit_with("s1")}
{NUM}
{CRED}
"""
    result = run(init)
    assert result.code_of(0) == E_PERM
    assert shown(result) == [5, 6, 7, 5, 6, 7]


def test_a_thread_acts_with_its_processs_ids():
    # A thread sets them, reads them and is held to them: once it has left
    # root it may not go back, nor give groups, and its process, which
    # joins it, runs as it said. As root it could do both.
    init = f"""
        {thread("worker")}
        mv    s2, a0
        {join("s2")}
        {show(*ALL_IDS, "CR_NGROUPS", "CR_GROUPS")}
        {exit_with("zero")}
worker: li    a0, SYS_SETGROUPS
        la    a1, groups
        li    a2, 1
        sys
        bnez  a0, bad
        {set_ids("SYS_SETGID", "4", "5", "6")}
        bnez  a0, bad
        {set_ids("SYS_SETUID", "7", "8", "9")}
        bnez  a0, bad
        {show(*ALL_IDS)}
        {set_ids("SYS_SETUID", "0", "KEEP_ID", "KEEP_ID")}
        li    t0, E_PERM
        bne   a0, t0, bad
        li    a0, SYS_SETGROUPS
        la    a1, groups
        li    a2, 0
        sys
        li    t0, E_PERM
        bne   a0, t0, bad
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
bad:    {exit_with("a0")}
groups: .word 30
{NUM}
{CRED}
"""
    result = run(init)
    assert result.code_of(0) == 0, result.console
    ids = [7, 8, 9, 4, 5, 6]
    assert shown(result) == [*ids, *ids, 1, 30]


def test_getcred_wants_a_whole_aligned_buffer():
    at = ["cred + 1", "cred + 2", "cred", "V_USER + 9840 - CRED + 6", "5"]
    init = "".join(
        f"""
        li    a0, SYS_GETCRED
        li    a1, FOR_SELF
        li    a2, {a}
        sys
        neg   a0, a0
        call  num"""
        for a in at
    )
    fault = -fs.L["E_FAULT"]
    result = run(f"{init}\n{exit_with('zero')}\n{NUM}\n{CRED}")
    assert shown(result) == [fault, fault, 0, fault, fault]


def test_setgroups_checks_every_word_before_it_changes_any():
    def give(at: str, n: str) -> str:
        return f"""
        li    a0, SYS_SETGROUPS
        li    a1, {at}
        li    a2, {n}
        sys
        neg   a0, a0
        call  num"""

    groups = [f"CR_GROUPS + {3 * k}" for k in range(3)]
    init = f"""
        {give("good", "3")}
        {give("bad", "2")}
        {give("good", "-1")}
        {give("good + 1", "1")}
        {give("good + 1", "0")}
        {give("V_USER + 9840", "2")}
        {show("CR_NGROUPS", *groups)}
        {give("good", "1")}
        {show("CR_NGROUPS", *groups)}
        {exit_with("zero")}
good:   .word 41, 42, 43
bad:    .word 51, -52
{NUM}
{CRED}
"""
    invalid, fault = -E_INVAL, -fs.L["E_FAULT"]
    kept = [3, 41, 42, 43]
    # Fewer groups leave nothing of those before.
    assert shown(run(init)) == [
        0,
        invalid,
        invalid,
        fault,
        fault,
        fault,
        *kept,
        0,
        1,
        41,
        0,
        0,
    ]


@pytest.mark.parametrize("by_thread", [False, True])
@pytest.mark.parametrize(
    "me, target, allowed",
    [
        ("565", "577", True),  # its real id is mine
        ("565", "775", True),  # its saved id is my real one
        ("565", "766", True),  # its saved id is my effective one
        ("565", "677", True),  # its real id is my effective one
        ("555", "656", False),  # only its effective id is
        ("556", "667", False),  # only my saved id is its real one
        ("707", "808", True),  # I act as root
        ("077", "888", False),  # root only by my real id
    ],
)
def test_who_may_kill_whom(me, target, allowed, by_thread):
    # Ids real, effective, saved. Init, root, makes the target become its
    # user, then becomes its own; with `by_thread`, a thread of it asks.
    kill = """
        li    a0, SYS_KILL
        mv    a1, s1
        li    a2, KILL_ANY
        li    a3, SIGKILL
        sys"""
    ask = (
        kill
        if not by_thread
        else f"""
        {thread("worker", "mv a3, s1")}
        mv    s2, a0
        {join("s2")}
        mv    a0, a1"""
    )
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_RECV             # it has its ids
        sys
        {set_ids("SYS_SETUID", *me)}
        {ask}
        mv    s3, a0
        li    a0, SYS_SEND             # let it go, if it is there
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        {exit_with("s3")}
worker: mv    s1, a0
        {kill}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
"""
    child = f"""
        {set_ids("SYS_SETUID", *target)}
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        {WAITER}
"""
    result = run(init, child)
    assert result.code_of(0) == (0 if allowed else E_PERM), result.console
    assert ("process 1 killed" in result.console) == allowed


@pytest.mark.parametrize("ids, taken", [("055", False), ("505", True)])
def test_root_is_the_effective_user(ids, taken):
    # Real 0 alone may not become user 9; effective 0 alone may.
    init = f"""
        {set_ids("SYS_SETUID", *ids)}
        {set_ids("SYS_SETUID", "9", "9", "9")}
        {exit_with("a0")}
"""
    assert run(init).code_of(0) == (0 if taken else E_PERM)


def test_a_thread_is_killed_by_its_processs_ids():
    # The child, user 5, says its thread's number; init, user 5 by then,
    # may kill that, though the thread's own record holds no ids.
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_RECV
        sys
        mv    s2, a1                   # the thread
        {set_ids("SYS_SETUID", "5", "5", "5")}
        li    a0, SYS_GETCRED          # its ids are its process's, too
        mv    a1, s2
        la    a2, cred
        sys
        la    t0, cred
        lw    s4, CR_EUID(t0)
        li    a0, SYS_KILL
        mv    a1, s2
        li    a2, KILL_ANY
        li    a3, SIGKILL
        sys
        mv    s3, a0
        li    a0, SYS_SEND             # let it go, if it is there
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        add   a0, s3, s4
        {exit_with("a0")}
{CRED}
"""
    child = f"""
        {set_ids("SYS_SETUID", "5", "5", "5")}
        {thread("worker")}
        mv    a2, a0
        li    a0, SYS_SEND
        li    a1, 0
        sys
        {WAITER}
worker: li    a0, SYS_YIELD
        sys
        j     worker
"""
    result = run(init, child)
    assert result.code_of(0) == 5, result.console
    assert "process 1 killed" in result.console
