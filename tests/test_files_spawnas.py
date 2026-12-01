"""spawnas: the file server starts a program file as another user, for a
root caller (FS_SPAWNAS, docs/filesystem.md), so that svcd can start each
service as its own user. The id comes in a record, since spawnf's call
has no word left for it."""

from tests.kernel import wait_for
from tests.test_files import disk, disk_program, report, run, said, string
from tools import fs
from tools.fs import Filesystem

L = fs.L

# Exits with its real, effective and saved user ids as one number,
# ruid * 100 + euid * 10 + suid (each below 10 here).
WHO = disk_program("""
        li    a0, SYS_GETCRED
        li    a1, FOR_SELF
        la    a2, cred
        sys
        la    t0, cred
        lw    a1, CR_RUID(t0)
        li    t1, 10
        mul   a1, a1, t1
        lw    t1, CR_EUID(t0)
        add   a1, a1, t1
        li    t1, 10
        mul   a1, a1, t1
        lw    t1, CR_SUID(t0)
        add   a1, a1, t1
        li    a0, SYS_EXIT
        sys
cred:   .words CRED / 3
""")

# Exits with its argument count, which spawnw gives it in a0.
ARGC = disk_program("""
        mv    s0, a0
        li    a0, SYS_EXIT
        mv    a1, s0
        sys
""")


def spawnas(path: str, uid: str, at: str = "la    a4, rec", args="0", n="0") -> str:
    """FS_SPAWNAS of the file at label path, as user uid, with the record
    at rec filled in first; at loads a4, the record's address."""
    return f"""
        la    t0, rec
        li    t1, {args}
        sw    t1, SA_ARGS(t0)
        li    t1, {n}
        sw    t1, SA_N(t0)
        li    t1, {uid}
        sw    t1, SA_UID(t0)
        CALL_FS
        li    a2, FS_SPAWNAS
        la    a3, {path}
        {at}
        sys"""


def started_and_ended(step: str) -> list[str]:
    """step, then the child's number and how it exited, as report prints."""
    return [step + "\n        mv    s1, a0", wait_for("s1") + "\n        mv    a0, a1"]


RECORD = "        .align 3\nrec:    .words 3\n"
# Three arguments, the command first, each ended by 0.
ARGS = 'args:   .string "argc"\n        .string "x"\n        .string "y"\nargs_end:\n'


def test_root_starts_a_program_file_as_another_user():
    program = report(
        *started_and_ended(spawnas("p", "7")),
        *started_and_ended(spawnas("p", "KEEP_ID")),
        data=string("p", "/bin/who") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__who=WHO))
    # Effective and saved 7; the real id is still the caller's root: that
    # one svcd sets itself (sbin/svcd.rs).
    assert said(result) == [3, 77, 4, 0]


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
        spawnas("p", "7"),
        spawnas("p", "5"),  # even itself: only root names one
        spawnas("p", "-2"),  # and not an id at all: that first
        *started_and_ended(spawnas("p", "KEEP_ID")),
        data=string("p", "/bin/who") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__who=WHO))
    assert said(result) == [0, L["E_PERM"], L["E_PERM"], L["E_INVAL"], 3, 50]


def test_a_bad_record_starts_nothing():
    program = report(
        spawnas("p", "7", at="la    a4, rec + 1"),  # not a word's address
        spawnas("p", "7", at="li    a4, 0"),  # not in its memory
        spawnas("p", "-2"),  # an id, but not one
        *started_and_ended(spawnas("p", "KEEP_ID")),
        data=string("p", "/bin/who") + RECORD,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__who=WHO))
    # The good one is process 3: none of the others took a slot.
    assert said(result) == [L["E_FAULT"], L["E_FAULT"], L["E_INVAL"], 3, 0]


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
        spawnas("nope", "-2"),
        spawnas("nope", "7", at="la    a4, rec + 1"),
        spawnas("nope", "KEEP_ID"),  # a good record: then the path
        become,
        spawnas("nope", "7"),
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
        *started_and_ended(spawnas("p", "7", args="args", n="args_end - args")),
        data=string("p", "/bin/argc") + RECORD + ARGS,
    )
    result = run(program, disk=disk(dirs=("bin",), bin__argc=ARGC))
    assert said(result) == [3, 3]


def test_a_setuid_file_runs_as_its_owner_whatever_id_is_given():
    # As a Unix exec after setuid: the file's bit has the last word.
    on = disk(dirs=("bin",), bin__who=WHO)
    made = Filesystem.load(on[0])
    made.chown("bin/who", 9, 9)
    made.chmod("bin/who", L["MODE_PROGRAM"] | L["MODE_SETUID"])
    made.save(on[0])
    program = report(
        *started_and_ended(spawnas("p", "7")),
        *started_and_ended(spawnas("p", "KEEP_ID")),
        data=string("p", "/bin/who") + RECORD,
    )
    assert said(run(program, disk=on)) == [3, 99, 4, 99]
