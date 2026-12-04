"""A descriptor call whose caller is killed before its answer
(user/rust/fsd, Server::serve): a read, a seek or a listing that was
never answered did not happen, so the position its descriptor's other
holders share stays where it was; a write is on the disk once its commit
lands, answered or not, so its position moves with it.

To land the kill there, init stops the disk server first: the child's
call then does its work and blocks in the commit after it (a read's
access time, a write's data), the file server waiting on the disk
(ST_CALL). init kills the child, lets the disk go on, and the server's
reply finds nobody."""

from tests.test_files import disk, open_, read, report, run, said, string
from tools import fs

L = fs.L

# The child: one descriptor call on descriptor 0, its parent's.
CHILD = """
        .gp   USER_GP
        li    a0, {call}
        li    a1, 0
        la    a2, cbuf
        li    a3, 3
        sys
        li    a1, 0
        li    a0, SYS_EXIT
        sys
cbuf:   .ascii "xyz"
"""


def signal(pid: str, sig: str) -> str:
    return f"""
        li    a0, SYS_KILL
        mv    a1, {pid}
        li    a2, FOR_SELF
        li    a3, {sig}
        sys"""


# Stop the disk server, start the child, wait for the file server to
# block on the disk, kill the child, and let the disk go on: a0 how the
# child ended.
KILLED_IN_COMMIT = f"""
        li    a0, SYS_LOOKUP
        la    a1, disk_name
        li    a2, LOOKUP_WAIT
        sys
        mv    s2, a0                   # s2: the disk server
        li    a0, SYS_LOOKUP
        la    a1, fs_name
        li    a2, LOOKUP_WAIT
        sys
        mv    s3, a0                   # s3: the file server
        {signal("s2", "SIGSTOP")}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0                   # s1: the child
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s3
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, ST_CALL
        bne   t0, t1, 1b
        {signal("s1", "SIGKILL")}
        li    a0, SYS_WAIT
        mv    a1, s1
        sys
        mv    s4, a0
        {signal("s2", "SIGCONT")}
        mv    a0, s4"""

DATA = (
    string("p", "f")
    + string("disk_name", "disk")
    + string("fs_name", "fs")
    + """
        .align 1
pinfo:  .words PROCINFO / 3
"""
)


def test_a_read_never_answered_leaves_the_shared_position():
    program = report(
        open_("p"),
        KILLED_IN_COMMIT,
        read(0, 3),
        "        lt    a0, buf",
        data=DATA,
    )
    result = run(program, CHILD.format(call="SYS_READ"), disk=disk(f="abcdef"))
    assert said(result) == [0, L["WAIT_KILLED"], 3, ord("a")], result.console


def test_a_write_never_answered_still_moves_the_shared_position():
    # Pinned so that nobody makes a write wait for its answer as a read
    # does: its trytes are on the disk, and the next write must not land
    # on them.
    program = report(
        open_("p", "O_RDWR"),
        KILLED_IN_COMMIT,
        read(0, 3),
        "        lt    a0, buf",
        data=DATA,
    )
    result = run(program, CHILD.format(call="SYS_WRITE"), disk=disk(f="abcdef"))
    assert said(result) == [0, L["WAIT_KILLED"], 3, ord("d")], result.console
