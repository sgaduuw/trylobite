"""Users: each process's user and group ids (kernel/rust/trykern/src/cred.rs),
inherited from its parent, changed by setuid, setgid and setgroups by
Unix's rules, and what kill lets one user do to another's processes."""

from tests.kernel import EXIT, exit_with, run, wait_for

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
