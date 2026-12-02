"""FS_SPAWNAS: the file server starts a program file as another user and
group, real ids included, for a root caller (docs/filesystem.md), so that
svcd can start each service wholly as its own user. The ids come in a
record, since spawnf's call has no word left for them, and are the
kernel's RA_ record (include/layout.s) at SA_RUNAS."""

from tests.kernel import wait_for
from tests.test_files import disk, disk_program, report, run, said, string
from tools import fs
from tools.fs import Filesystem

L = fs.L

# Exits with its real, effective and saved user ids, then the same three
# group ids, as the digits of one number (each id below 10 here).
WHO = disk_program(
    """
        li    a0, SYS_GETCRED
        li    a1, FOR_SELF
        la    a2, cred
        sys
        la    t0, cred
        li    a1, 0
        li    t2, 10"""
    + "".join(
        f"""
        mul   a1, a1, t2
        lw    t1, {field}(t0)
        add   a1, a1, t1"""
        for field in ("CR_RUID", "CR_EUID", "CR_SUID", "CR_RGID", "CR_EGID", "CR_SGID")
    )
    + """
        li    a0, SYS_EXIT
        sys
cred:   .words CRED / 3
"""
)


def ids(ruid=0, euid=0, suid=0, rgid=0, egid=0, sgid=0) -> int:
    """What WHO exits with for these ids."""
    return int(f"{ruid}{euid}{suid}{rgid}{egid}{sgid}")


# Exits with its argument count, which spawnw gives it in a0.
ARGC = disk_program("""
        mv    s0, a0
        li    a0, SYS_EXIT
        mv    a1, s0
        sys
""")


def spawnfas(
    path: str,
    uid: str,
    at: str = "la    a4, rec",
    args="0",
    n="0",
    gid="KEEP_ID",
    ruid="KEEP_ID",
    rgid="KEEP_ID",
) -> str:
    """FS_SPAWNAS of the file at label path, as user uid and group gid
    (effective and saved) and real ids ruid and rgid, with the record at
    rec filled in first; at loads a4, the record's address."""
    fields = (
        ("SA_ARGS", args),
        ("SA_N", n),
        ("SA_RUNAS + RA_UID", uid),
        ("SA_RUNAS + RA_GID", gid),
        ("SA_RUNAS + RA_RUID", ruid),
        ("SA_RUNAS + RA_RGID", rgid),
    )
    fill = "".join(
        f"""
        li    t1, {value}
        sw    t1, {field}(t0)"""
        for field, value in fields
    )
    return f"""
        la    t0, rec{fill}
        CALL_FS
        li    a2, FS_SPAWNAS
        la    a3, {path}
        {at}
        sys"""


def started_and_ended(step: str) -> list[str]:
    """step, then the child's number and how it exited, as report prints."""
    return [step + "\n        mv    s1, a0", wait_for("s1") + "\n        mv    a0, a1"]


RECORD = "        .align 3\nrec:    .words SPAWNAS / 3\n"
# Three arguments, the command first, each ended by 0.
ARGS = 'args:   .string "argc"\n        .string "x"\n        .string "y"\nargs_end:\n'


def test_root_starts_a_program_file_as_another_user():
    program = report(
        *started_and_ended(spawnfas("p", "7")),
        *started_and_ended(spawnfas("p", "KEEP_ID")),
        data=string("p", "/bin/who") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__who=WHO))
    # Effective and saved 7; the real ids and the group stay the caller's
    # root when the record keeps them.
    assert said(result) == [3, ids(euid=7, suid=7), 4, ids()]


def test_root_names_the_group_and_the_real_ids():
    # svcd's whole user: no 0 left among the child's ids. Then each real id
    # named alone, so that each field is seen to reach its own id.
    program = report(
        *started_and_ended(spawnfas("p", "7", gid="5", ruid="7", rgid="5")),
        *started_and_ended(spawnfas("p", "KEEP_ID", ruid="3")),
        *started_and_ended(spawnfas("p", "KEEP_ID", rgid="4")),
        *started_and_ended(spawnfas("p", "KEEP_ID", gid="6")),
        data=string("p", "/bin/who") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__who=WHO))
    assert said(result) == [
        3,
        ids(7, 7, 7, 5, 5, 5),
        4,
        ids(ruid=3),
        5,
        ids(rgid=4),
        6,
        ids(egid=6, sgid=6),
    ]


def test_only_root_names_a_user():
    # Effective 5, real and saved still root's: only the effective id counts.
    become = """
        li    a0, SYS_SETUID
        li    a1, KEEP_ID
        li    a2, 5
        li    a3, KEEP_ID
        sys"""
    program = report(
        become,
        spawnfas("p", "7"),
        spawnfas("p", "5"),  # even itself: only root names one
        spawnfas("p", "-2"),  # and not an id at all: that first
        spawnfas("p", "KEEP_ID", gid="5"),  # nor a group,
        spawnfas("p", "KEEP_ID", ruid="5"),  # nor a real user,
        spawnfas("p", "KEEP_ID", rgid="5"),  # nor a real group
        spawnfas("p", "KEEP_ID", rgid="-2"),  # a bad one first in any field
        *started_and_ended(spawnfas("p", "KEEP_ID")),
        data=string("p", "/bin/who") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__who=WHO))
    perm, inval = L["E_PERM"], L["E_INVAL"]
    assert said(result) == [
        0,
        perm,
        perm,
        inval,
        perm,
        perm,
        perm,
        inval,
        3,
        ids(euid=5),
    ]


def test_a_bad_record_starts_nothing():
    program = report(
        spawnfas("p", "7", at="la    a4, rec + 1"),  # not a word's address
        spawnfas("p", "7", at="li    a4, 0"),  # not in its memory
        spawnfas("p", "-2"),  # an id, but not one
        spawnfas("p", "7", ruid="-2"),  # a good user with a bad real id
        *started_and_ended(spawnfas("p", "KEEP_ID")),
        data=string("p", "/bin/who") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__who=WHO))
    # The good one is process 3: none of the others took a slot.
    fault, inval = L["E_FAULT"], L["E_INVAL"]
    assert said(result) == [fault, fault, inval, inval, 3, ids()]


def test_the_record_is_checked_before_the_path_is_looked_up():
    # No such file, but the id or the caller is wrong first: nothing of the
    # filesystem is asked about a call that may not be made.
    become = """
        li    a0, SYS_SETUID
        li    a1, KEEP_ID
        li    a2, 5
        li    a3, KEEP_ID
        sys"""
    program = report(
        spawnfas("nope", "-2"),
        spawnfas("nope", "7", at="la    a4, rec + 1"),
        spawnfas("nope", "KEEP_ID"),  # a good record: then the path
        become,
        spawnfas("nope", "7"),
        data=string("nope", "/bin/nope") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",)))
    assert said(result) == [
        L["E_INVAL"],
        L["E_FAULT"],
        L["E_NOENT"],
        0,
        L["E_PERM"],
    ]


def test_the_record_carries_the_arguments():
    program = report(
        *started_and_ended(spawnfas("p", "7", args="args", n="args_end - args")),
        data=string("p", "/bin/argc") + RECORD + ARGS,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__argc=ARGC))
    assert said(result) == [3, 3]


def setid_disk(mode: str) -> list:
    """A disk whose /bin/who is user 9's and group 9's, with mode."""
    on = disk(dirs=("bin",), bin__who=WHO)
    made = Filesystem.load(on[0])
    made.chown("bin/who", 9, 9)
    made.chmod("bin/who", L["MODE_PROGRAM"] | L[mode])
    made.save(on[0])
    return on


def test_a_setuid_file_runs_as_its_owner_whatever_id_is_given():
    # As a Unix exec after setresuid: the file's bit has the last word on
    # the effective and saved user, and the real ids are what was named.
    program = report(
        *started_and_ended(spawnfas("p", "7")),
        *started_and_ended(spawnfas("p", "KEEP_ID")),
        *started_and_ended(spawnfas("p", "7", gid="5", ruid="7", rgid="5")),
        data=string("p", "/bin/who") + RECORD,
    )
    assert said(run(program, disk=setid_disk("MODE_SETUID"))) == [
        3,
        ids(euid=9, suid=9),
        4,
        ids(euid=9, suid=9),
        5,
        ids(7, 9, 9, 5, 5, 5),
    ]


def test_a_setgid_file_runs_in_its_group_whatever_group_is_given():
    program = report(
        *started_and_ended(spawnfas("p", "KEEP_ID", gid="5")),
        *started_and_ended(spawnfas("p", "7", gid="5", ruid="7", rgid="5")),
        data=string("p", "/bin/who") + RECORD,
    )
    assert said(run(program, disk=setid_disk("MODE_SETGID"))) == [
        3,
        ids(egid=9, sgid=9),
        4,
        ids(7, 7, 7, 5, 9, 9),
    ]
