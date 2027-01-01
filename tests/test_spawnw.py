"""spawnw: start a program from a file. The caller reads the file's blocks
into consecutive block windows, from the disk server, and the kernel
copies the image after EXEC_MAGIC and its size into a fresh page at
V_USER, and the pages above it as far as it reaches (include/layout.s);
what the windows do not hold comes after, by loadw.
tools/fs.py makes the program files, from images assembled to run at
V_USER."""

import pytest

from tests.kernel import (
    OPEN_DISK,
    _assemble,
    build,
    build_ram_pages,
    disk_io,
    exit_with,
    join,
    kernel_with,
    new_disk,
    run_image,
    thread,
    wait_for,
)
from tests.kernel import run as run_kernel
from tests.test_files import PUTN, said
from tools import fs
from tools.fs import Filesystem, FsError, program_file

E_NOPROG = -2  # include/layout.s


def run(init: str, *args, **kwargs):
    """A run with the disk server, and init holding its descriptor as
    DISK_FD (OPEN_DISK), for read_into, which its children inherit."""
    return run_kernel(OPEN_DISK + init, *args, disk_server=True, **kwargs)


def program(body: str) -> bytes:
    """A program assembled on its own, as a disk program is."""
    image = _assemble(
        ["-"],
        stdin=f"""
        .include "include/layout.s"
        .section disk, V_USER, V_USER
        .gp   USER_GP
{body}
""",
    )
    return image.path.read_bytes()


def disk_with(blocks: int = 5, **files: list[int] | str):
    """A disk holding these files; returns it and each file's first block."""
    path, first, _ = disk_blocks(blocks, **files)
    return path, first


def disk_blocks(blocks: int = 5, **files: list[int] | str):
    """As disk_with, and each file's blocks too. spawnw takes a file's
    blocks as read from the disk, not through the file server, so every
    file is made to have one: one of INLINE_MAX trytes or fewer, which
    the host tool would keep inline, is padded with zeros past that,
    which spawnw never reads (a program's header says its size)."""
    path = new_disk()
    made = Filesystem.new(blocks)
    for name, contents in files.items():
        trytes = [ord(c) for c in contents] if isinstance(contents, str) else contents
        pad = max(0, fs.L["INLINE_MAX"] + 1 - len(trytes))
        made.write_trytes(name, trytes + [0] * pad)
    made.save(path)
    every = {name: made.stat(name).data for name, _ in made.listdir()}
    first = {name: blocks[0] for name, blocks in every.items()}
    return (path, blocks), first, every


def read_into(window: int, block: int) -> str:
    """Make the window, and read block into it from the disk server,
    process 1, through the disk's descriptor (run opens it)."""
    return f"""
        li    a0, SYS_WINDOW
        li    a1, {window}
        sys
        {disk_io("IO_READ", block, f"V_BLOCK + PAGE * {window}")}
"""


def start_from(
    block: int | list[int],
    window: int = 0,
    parent: str = "FOR_SELF",
    args: str = "0",
    n: str = "0",
    run_as: str = "KEEP_ID",
) -> str:
    """Read the block, or each of a list into the windows from this one on,
    spawnw with n trytes of arguments at args, and exit with the child's
    code, or with spawnw's failure."""
    blocks = block if isinstance(block, list) else [block]
    reads = "".join(read_into(window + k, b) for k, b in enumerate(blocks))
    return f"""
{reads}
        li    a0, SYS_SPAWNW
        li    a1, {window}
        li    a2, {parent}
        li    a3, {args}
        li    a4, {n}
        li    a5, {run_as}
        sys
        bltz  a0, 9f
        mv    s1, a0
        {wait_for("s1")}
        mv    a0, a1
9:      {exit_with("a0")}
"""


GREET = program("""
        la    a1, msg
        li    a0, SYS_PUTS
        sys
        li    a0, SYS_EXIT
        li    a1, 42
        sys
msg:    .string "hello from the disk\\n"
""")


def test_a_program_file_runs_from_the_window():
    disk, first = disk_with(greet=program_file(GREET))
    result = run(start_from(first["greet"]), disk=disk)
    assert "hello from the disk\n" in result.console
    assert result.code_of(2) == 42  # the child
    assert result.code_of(0) == 42  # and its parent, which waited for it


# Exit with 100 * its effective user id + its real one.
WHO_TEXT = """
        li    a0, SYS_GETCRED
        li    a1, FOR_SELF
        la    a2, cred
        sys
        la    t0, cred
        lw    a1, CR_EUID(t0)
        li    t1, 100
        mul   a1, a1, t1
        lw    t1, CR_RUID(t0)
        add   a1, a1, t1
        li    a0, SYS_EXIT
        sys
cred:   .words CRED / 3
"""
WHO = program(WHO_TEXT)


def test_a_root_caller_may_start_a_program_as_another_user():
    disk, first = disk_with(who=program_file(WHO))
    result = run(start_from(first["who"], run_as="7"), disk=disk)
    assert result.code_of(0) == 700  # effective 7, real still root's 0
    assert run(start_from(first["who"]), disk=disk).code_of(0) == 0


def test_only_root_may_start_one_as_another_user():
    disk, first = disk_with(who=program_file(WHO))
    become = """
        li    a0, SYS_SETUID
        li    a1, 5
        li    a2, 5
        li    a3, 5
        sys"""
    result = run(become + start_from(first["who"], run_as="7"), disk=disk)
    assert result.code_of(0) == -21  # E_PERM
    result = run(become + start_from(first["who"], run_as="5"), disk=disk)
    assert result.code_of(0) == -21  # even as itself: only root names one


# Exit with every id getcred reports but the saved user id and the
# groups, a decimal digit each: euid egid sgid ruid rgid.
WHOALL = program("""
        li    a0, SYS_GETCRED
        li    a1, FOR_SELF
        la    a2, cred
        sys
        la    t0, cred
        li    t2, 10
        lw    a1, CR_EUID(t0)
        mul   a1, a1, t2
        lw    t1, CR_EGID(t0)
        add   a1, a1, t1
        mul   a1, a1, t2
        lw    t1, CR_SGID(t0)
        add   a1, a1, t1
        mul   a1, a1, t2
        lw    t1, CR_RUID(t0)
        add   a1, a1, t1
        mul   a1, a1, t2
        lw    t1, CR_RGID(t0)
        add   a1, a1, t1
        li    a0, SYS_EXIT
        sys
cred:   .words CRED / 3
""")

# The parent's group ids are 3, so that a child's are told from root's 0.
SETGID_3 = """
        li    a0, SYS_SETGID
        li    a1, 3
        li    a2, 3
        li    a3, 3
        sys"""


def start_as(
    block: int,
    uid: str,
    gid: str,
    record: str = "record",
    parent_setup: str = "",
    then: str = "",
    ruid: str = "KEEP_ID",
    rgid: str = "KEEP_ID",
) -> str:
    """Take group 3, run parent_setup, fill the record with uid and gid,
    effective and saved, and ruid and rgid, real, and spawnas from window
    0 with the record's address `record`: exit with the child's code. If
    spawnas fails, run `then` with its failure in a0 (by default nothing)
    and exit with a0."""
    return f"""
        {SETGID_3}
{parent_setup}
{read_into(0, block)}
        la    t0, record
        li    t1, {uid}
        sw    t1, RA_UID(t0)
        li    t1, {gid}
        sw    t1, RA_GID(t0)
        li    t1, {ruid}
        sw    t1, RA_RUID(t0)
        li    t1, {rgid}
        sw    t1, RA_RGID(t0)
        li    a0, SYS_SPAWNAS
        li    a1, 0
        li    a2, FOR_SELF
        li    a3, 0
        li    a4, 0
        li    a5, {record}
        sys
        bltz  a0, 8f
        mv    s1, a0
        {wait_for("s1")}
        mv    a0, a1
        j     9f
8:
{then}
9:      {exit_with("a0")}
record: .words RUNAS / 3
"""


def test_a_root_caller_may_start_a_program_as_another_user_and_group():
    disk, first = disk_with(whoall=program_file(WHOALL))
    cases = {
        ("5", "7", "KEEP_ID", "KEEP_ID"): 57703,  # effective and saved 5 and 7,
        # real the parent's, 0 and 3
        ("KEEP_ID", "7", "KEEP_ID", "KEEP_ID"): 7703,
        ("5", "KEEP_ID", "KEEP_ID", "KEEP_ID"): 53303,
        ("KEEP_ID", "KEEP_ID", "KEEP_ID", "KEEP_ID"): 3303,  # all the parent's
        ("5", "7", "5", "7"): 57757,  # every id named
        ("KEEP_ID", "KEEP_ID", "5", "7"): 3357,  # only the real ones
    }
    for (uid, gid, ruid, rgid), code in cases.items():
        program = start_as(first["whoall"], uid, gid, ruid=ruid, rgid=rgid)
        result = run(program, disk=disk)
        assert result.code_of(0) == code, (uid, gid, ruid, rgid)


# After a refused spawnas, keep its failure in s2, start the same file
# with a plain spawnw, wait for it, and leave with the failure in a0.
PLAIN_AFTER = f"""
        mv    s2, a0
        li    a0, SYS_SPAWNW
        li    a1, 0
        li    a2, FOR_SELF
        li    a3, 0
        li    a4, 0
        li    a5, KEEP_ID
        sys
        mv    s1, a0
        {wait_for("s1")}
        mv    a0, s2"""

BECOME_5 = """
        li    a0, SYS_SETUID
        li    a1, 5
        li    a2, 5
        li    a3, 5
        sys"""

# The last whole word of the page: V_USER is its centre and a multiple of
# 3, so its top tryte is V_USER + 9841, and the word at V_USER + 9840
# holds 9839 to 9841. A record whose last word is that one starts
# RUNAS - 3 trytes below it (FITS, 9831: its four words hold 9830 to
# 9841); one word further on, its last word would hold 9842 to 9844,
# past the page.
LAST_WORD = 9840
FITS = LAST_WORD - (fs.L["RUNAS"] - 3)
PAST_PAGE = f"V_USER + {FITS + 3}"


K = "KEEP_ID"


@pytest.mark.parametrize(
    "ids, record, parent_setup, failure, plain",
    [
        (("5", "7", K, K), "record + 1", "", fs.L["E_FAULT"], 3303),  # not aligned
        (("5", "7", K, K), PAST_PAGE, "", fs.L["E_FAULT"], 3303),  # past the page
        (("5", "-2", K, K), "record", "", fs.L["E_INVAL"], 3303),  # group below KEEP_ID
        (("-2", "7", K, K), "record", "", fs.L["E_INVAL"], 3303),  # a user below it
        ((K, K, "-2", K), "record", "", fs.L["E_INVAL"], 3303),  # a real user
        # A good effective pair does not start a child with a bad real id.
        (("5", "7", K, "-2"), "record", "", fs.L["E_INVAL"], 3303),
        # Not root: not even its own group may be named, nor a real id.
        ((K, "3", K, K), "record", BECOME_5, fs.L["E_PERM"], 53353),
        ((K, K, "5", K), "record", BECOME_5, fs.L["E_PERM"], 53353),
        ((K, K, K, "3"), "record", BECOME_5, fs.L["E_PERM"], 53353),
    ],
)
def test_spawnas_refuses_a_bad_record_and_starts_nothing(
    ids, record, parent_setup, failure, plain
):
    # The page-edge case's precondition: the word is the page's last, whole,
    # and the record's last word is RA_RGID, RUNAS - 3 from its first.
    assert fs.L["V_USER"] % 3 == 0 and LAST_WORD % 3 == 0
    assert fs.L["PAGE"] // 2 == LAST_WORD + 1  # its top tryte is the page's
    assert fs.L["RA_RGID"] - fs.L["RA_UID"] == fs.L["RUNAS"] - 3
    uid, gid, ruid, rgid = ids
    disk, first = disk_with(whoall=program_file(WHOALL))
    program = start_as(
        first["whoall"],
        uid,
        gid,
        record,
        parent_setup,
        then=PLAIN_AFTER,
        ruid=ruid,
        rgid=rgid,
    )
    result = run(program, disk=disk)
    assert result.code_of(0) == failure
    # The plain spawnw's child is process 2 (1 is the disk server), so
    # spawnas took no slot, and it runs as the parent: no ids changed.
    children = [pid for pid, _ in result.exits() if pid >= 2]
    assert children == [2], result.console  # one child, once
    assert result.code_of(2) == plain


def test_a_non_root_caller_may_spawnas_keeping_both_ids():
    disk, first = disk_with(whoall=program_file(WHOALL))
    result = run(
        start_as(first["whoall"], "KEEP_ID", "KEEP_ID", parent_setup=BECOME_5),
        disk=disk,
    )
    assert result.code_of(0) == 53353  # as spawnw: euid 5, groups 3, real 5 and 3


def test_a_record_ending_on_the_pages_last_tryte_is_read():
    # Words at 9831 to 9840 hold 9830 to 9841: exactly the page's last
    # twelve trytes.
    assert fs.L["PAGE"] // 2 == 9841 and FITS == 9831
    assert fs.L["RA_RGID"] == fs.L["RUNAS"] - 3  # the last word, at 9840
    setup = f"""
        li    t0, V_USER + {FITS}
        li    t1, 5
        sw    t1, RA_UID(t0)
        li    t1, 7
        sw    t1, RA_GID(t0)
        li    t1, 6
        sw    t1, RA_RUID(t0)
        li    t1, 8
        sw    t1, RA_RGID(t0)"""
    disk, first = disk_with(whoall=program_file(WHOALL))
    result = run(
        start_as(first["whoall"], "KEEP_ID", "KEEP_ID", f"V_USER + {FITS}", setup),
        disk=disk,
    )
    assert result.code_of(0) == 57768  # the real ids too, from the last word


# Ask for root back, setuid(0, 0, 0), and exit with what it says.
BACK_TO_ROOT = program("""
        li    a0, SYS_SETUID
        li    a1, 0
        li    a2, 0
        li    a3, 0
        sys
        mv    a1, a0
        li    a0, SYS_EXIT
        sys
""")


@pytest.mark.parametrize(
    "ruid, rgid, code",
    [
        # The parent's real user, root, still among its ids: it may.
        ("KEEP_ID", "KEEP_ID", 0),
        # Real ids 5 and 7 too: no 0 left among its ids.
        ("5", "7", fs.L["E_PERM"]),
    ],
)
def test_a_child_given_real_ids_cannot_become_root_again(ruid, rgid, code):
    disk, first = disk_with(back=program_file(BACK_TO_ROOT))
    program = start_as(first["back"], "5", "7", ruid=ruid, rgid=rgid)
    result = run(program, disk=disk)
    assert result.code_of(0) == code


def test_the_whole_image_lands_and_nothing_else():
    # The image's last word sits at the page's top word; below V_USER the
    # page is clear, and the child has no window of its own.
    body = """
        li    t0, V_USER - 9840
        lw    a1, 0(t0)
        lw    t1, last
        add   a1, a1, t1
        li    a0, SYS_PUTS
        li    a1, V_BLOCK
        sys                            # E_RANGE: no window
        lw    t1, last
        add   a1, a0, t1
        li    a0, SYS_EXIT
        sys
        .org  V_USER + 9840
last:   .word 77
"""
    disk, first = disk_with(top=program_file(program(body)))
    result = run(start_from(first["top"]), disk=disk)
    assert result.code_of(2) == 77 + -2  # E_RANGE


# A program of three blocks: code in its own page, words in the two pages
# above it, the last at the top of the third block's reach, and its sum
# as the exit code. Its stack is below V_USER, clear of all of it.
BIG = program("""
        lw    a1, one
        lw    t0, two
        add   a1, a1, t0
        lw    t0, three
        add   a1, a1, t0
        addi  sp, sp, -3               # the stack: below the image
        sw    a1, 0(sp)
        lw    a1, 0(sp)
        li    a0, SYS_EXIT
        sys
        .org  V_USER + PAGE
one:    .word 100
        .org  V_USER + 2 * PAGE
two:    .word 20
        .org  V_USER - 1 + 3 * PAGE - 6 - 2
three:  .word 3
""")


def test_a_program_of_several_blocks_runs_from_as_many_windows():
    file = program_file(BIG)
    assert len(file) == 3 * fs.PAGE  # three blocks, the last one full
    disk, _, every = disk_blocks(8, big=file)
    assert len(every["big"]) == 3
    result = run(start_from(every["big"]), disk=disk)
    assert result.code_of(2) == 123
    assert result.code_of(0) == 123
    # From any window, so long as the rest follow it.
    assert run(start_from(every["big"], window=6), disk=disk).code_of(0) == 123


def loadw(child: str, window: int | str) -> str:
    return f"""
        li    a0, SYS_LOADW
        mv    a1, {child}
        li    a2, {window}
        sys"""


def spawnw_from_window_0(parent: str) -> str:
    return f"""
        li    a0, SYS_SPAWNW
        li    a1, 0
        mv    a2, {parent}
        li    a3, 0
        li    a4, 0
        li    a5, KEEP_ID
        sys"""


def test_the_rest_of_an_image_comes_by_loadw():
    # The first two blocks: the child waits for the rest, which spawnw
    # says in a1; the third, read into window 0, completes it.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    first, second, third = every["big"]
    body = f"""
{read_into(0, first)}
{read_into(1, second)}
        li    t0, FOR_SELF
{spawnw_from_window_0("t0")}
        mv    s1, a0
        mv    s2, a1                   # what is still to come
{read_into(0, third)}
{loadw("s1", 0)}
        mv    s3, a0                   # 0: it has it all
{loadw("s1", 0)}
        mv    s4, a0                   # E_NOPROC: loading no longer
        {wait_for("s1")}
        li    t0, PAGE
        sub   s2, s2, t0               # 0: a block's worth was still to come
        add   a1, a1, s2
        add   a1, a1, s3
        li    t0, 1000
        mul   s4, s4, t0
        add   a1, a1, s4
        {exit_with("a1")}
"""
    assert run(body, disk=disk).code_of(0) == 123 + 1000 * fs.L["E_NOPROC"]


def test_only_the_loader_may_load_and_only_from_a_window():
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    body = f"""
{read_into(0, every["big"][0])}
        li    t0, FOR_SELF
{spawnw_from_window_0("t0")}
        mv    s1, a0
{loadw("s1", 5)}
        mv    s2, a0                   # E_INVAL: no window 5
        li    s3, 0
{loadw("s3", 0)}
        mv    s3, a0                   # E_NOPROC: process 0 is not loading
        li    a0, SYS_KILL             # a loading process can be killed
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_for("s1")}
        li    t0, 100
        mul   s2, s2, t0
        add   a1, a1, s2               # the signal
        li    t0, 10000
        mul   s3, s3, t0
        add   a1, a1, s3
        {exit_with("a1")}
"""
    expect = fs.L["SIGKILL"] + 100 * fs.L["E_INVAL"] + 10000 * fs.L["E_NOPROC"]
    assert run(body, disk=disk).code_of(0) == expect


def test_a_program_still_loading_ends_with_its_loader():
    # Program 1 starts BIG from its first block alone, for init, whose
    # call it holds, and ends: BIG can never have the rest, so it ends
    # too, killed, and init hears so.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_CALL
        mv    a1, s1
        li    a2, 0
        sys
        mv    s2, a0                   # BIG's process number
        {wait_for("s2")}
        li    t0, 100
        mul   a0, a0, t0
        add   a1, a1, a0
        {exit_with("a1")}
"""
    loader = f"""
{read_into(0, every["big"][0])}
        li    a0, SYS_RECEIVE
        sys
        mv    s1, a0                   # the caller
{spawnw_from_window_0("s1")}
        mv    a2, a0
        li    a0, SYS_REPLY
        mv    a1, s1
        sys
        {exit_with("zero")}
"""
    result = run(init, prog1=loader, disk=disk)
    assert result.code_of(0) == 100 * fs.L["WAIT_KILLED"] + fs.L["SIGKILL"]


def test_a_loader_may_abandon_a_program_it_is_loading():
    # loadw's LOADW_ABANDON: the loader gives up a child it cannot finish
    # (a block that fails its sum, a disk error) and stays. The child
    # ends, killed, and is nobody's child from then on, so its slot goes
    # back at once: the file server answers its caller E_IO, never the
    # child's number, so a parent could never wait for it. Init, the
    # parent, gets E_NOCHILD from wait, at once, while the loader still
    # runs. Only the loader may abandon: init gets E_NOPROC from loadw.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0                   # the loader
        li    a0, SYS_CALL
        mv    a1, s1
        li    a2, 0
        sys
        mv    s2, a0                   # BIG's process number
        li    a0, SYS_LOADW
        mv    a1, s2
        li    a2, LOADW_ABANDON
        sys
        mv    s3, a0                   # E_NOPROC: not its loader
        li    a0, SYS_CALL
        mv    a1, s1
        li    a2, 0
        sys                            # the loader abandons it
        mv    s4, a0                   # what its loadw said
        li    a0, 0
        li    a1, 0
        bnez  s4, 1f                   # still loading: waiting would hang
        {wait_for("s2")}
1:      li    t0, 10000
        mul   s3, s3, t0
        add   a0, a0, s3
        li    t0, 1000000
        mul   s4, s4, t0
        add   s5, a0, s4
        li    a0, SYS_CALL             # the loader has run all along: now
        mv    a1, s1                   # it may go
        li    a2, 0
        sys
        {exit_with("s5")}
"""
    loader = f"""
{read_into(0, every["big"][0])}
        li    a0, SYS_RECEIVE
        sys
        mv    s1, a0                   # the caller
{spawnw_from_window_0("s1")}
        mv    s2, a0
        mv    a2, a0
        li    a0, SYS_REPLY
        mv    a1, s1
        sys
        li    a0, SYS_RECEIVE
        sys
{loadw("s2", "LOADW_ABANDON")}
        mv    a2, a0
        li    a0, SYS_REPLY
        mv    a1, s1
        sys
        li    a0, SYS_RECEIVE
        sys
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, 0
        sys
        {exit_with("zero")}
"""
    result = run(init, prog1=loader, disk=disk)
    nochild, noproc = (fs.L[n] for n in ("E_NOCHILD", "E_NOPROC"))
    assert result.code_of(0) == nochild + 10000 * noproc


def test_an_image_larger_than_an_address_space_is_refused():
    most = fs.L["EXEC_LOW"] + fs.L["LEAF_HALF"] * fs.PAGE
    head = fs.split_word(fs.L["EXEC_MAGIC"]) + fs.split_word(most + 1)
    disk, first = disk_with(huge=head + [0] * 30)
    assert run(start_from(first["huge"]), disk=disk).code_of(0) == fs.L["E_2BIG"]
    # The largest word there is: rounding it up to pages would wrap.
    head = fs.split_word(fs.L["EXEC_MAGIC"]) + fs.split_word((3**27 - 1) // 2)
    disk, first = disk_with(vast=head + [0] * 30)
    assert run(start_from(first["vast"]), disk=disk).code_of(0) == fs.L["E_2BIG"]
    head = fs.split_word(fs.L["EXEC_MAGIC"]) + fs.split_word(-1)
    disk, first = disk_with(neg=head + [0] * 30)
    assert run(start_from(first["neg"]), disk=disk).code_of(0) == E_NOPROG


def test_a_large_program_gives_its_pages_back():
    # Start BIG, wait for it, and count the free pages before and after:
    # its image's pages above its own go back too.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    free = """
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    {reg}, SI_FREE(t0)
"""
    reads = "".join(read_into(k, b) for k, b in enumerate(every["big"]))
    body = f"""
{reads}
{free.format(reg="s2")}
        li    a0, SYS_SPAWNW
        li    a1, 0
        li    a2, FOR_SELF
        li    a3, 0
        li    a4, 0
        li    a5, KEEP_ID
        sys
        mv    s1, a0
        {wait_for("s1")}
{free.format(reg="s3")}
        sub   a0, s3, s2
        {exit_with("a0")}
info:   .words SYSINFO / 3
"""
    assert run(body, disk=disk).code_of(0) == 0


def test_text_is_not_a_program():
    disk, first = disk_with(notes="li a0, SYS_EXIT\n")
    assert run(start_from(first["notes"]), disk=disk).code_of(0) == E_NOPROG


def test_any_window_will_do_but_only_for_a_caller_held():
    disk, first = disk_with(greet=program_file(GREET))
    assert run(start_from(first["greet"], window=8), disk=disk).code_of(0) == 42
    # A parent other than the caller must be a process whose call it holds:
    # init holds nobody's.
    result = run(start_from(first["greet"], parent="0"), disk=disk)
    assert result.code_of(0) == -2  # E_NOPROC


def test_there_is_nothing_to_start_without_a_window():
    program = f"""
        li    a0, SYS_SPAWNW
        li    a1, 0
        li    a2, FOR_SELF
        sys
        {exit_with("a0")}
"""
    assert run(program).code_of(0) == E_NOPROG


# --- tools/fs.py: program files -------------------------------------------------


def test_a_program_file_is_the_magic_word_the_size_and_the_image(tmp_path):
    dti = tmp_path / "greet.dti"
    dti.write_bytes(GREET)
    image = tmp_path / "disk.img"
    assert fs.main(["new", str(image), "6", str(dti)]) == 0
    made = Filesystem.load(image)
    trytes = made.read_trytes("bin/greet")  # named after the file, less .dti
    assert fs.join_word(trytes[:3]) == fs.L["EXEC_MAGIC"]
    assert fs.join_word(trytes[3:6]) == len(trytes) - fs.L["EXEC_HEAD"]
    assert trytes[0] < 0  # which no text file's first tryte is
    assert "hello from the disk" in "".join(chr(t) for t in trytes if t > 0)
    with pytest.raises(FsError, match="a program, not text"):
        made.read("bin/greet")


def test_a_program_must_run_from_v_user_and_fit_its_address_space():
    with pytest.raises(FsError, match="V_USER"):
        program_file(program(".org V_USER - 9840\n        .word 1"))
    with pytest.raises(FsError, match="USER_TOP"):
        program_file(program(".org USER_TOP + 1\n        .word 1"))
    # Past nine windows' worth, as many blocks as it takes.
    file = program_file(program(f".zero {10 * fs.PAGE}"))
    assert len(file) == 10 * fs.PAGE + fs.L["EXEC_HEAD"]  # eleven blocks


def test_a_programs_start_is_laid_out_as_the_kernel_says():
    # Below USER_SP: a 0, the environment (init's, empty: its one 0), a
    # 0, the two strings, then argv on a word's address, and sp below it
    # on a multiple of SP_ALIGN. It says the first of them that is not so.
    body = """
        li    t0, 2
        li    a3, 1
        bne   a0, t0, 9f
        li    t0, USER_SP - 2          # the environment
        li    a3, 2
        bne   a2, t0, 9f
        li    t0, USER_SP - 18         # argv: 3 words, the last a 0
        li    a3, 3
        bne   a1, t0, 9f
        li    t0, USER_SP - SP_ALIGN
        li    a3, 4
        bne   sp, t0, 9f
        lw    t1, 0(a1)
        li    t0, USER_SP - 8          # "ab"
        li    a3, 5
        bne   t1, t0, 9f
        lw    t1, 3(a1)
        li    t0, USER_SP - 5          # "c"
        li    a3, 6
        bne   t1, t0, 9f
        lw    t1, 6(a1)
        li    a3, 7
        bnez  t1, 9f
        lt    t1, 0(a2)
        li    a3, 8
        bnez  t1, 9f
        li    a3, 0
9:      mv    a1, a3
        li    a0, SYS_EXIT
        sys
"""
    disk, first = disk_with(prog=program_file(program(body)))
    init = start_from(first["prog"], args="args", n="5").replace(
        "li    a3, args", "la    a3, args"
    )
    data = 'args:   .string "ab"\n        .string "c"\n'
    assert run(init + data, disk=disk).code_of(0) == 0


@pytest.mark.parametrize("short", [0, 1])
@pytest.mark.parametrize("big", [False, True])
def test_a_spawn_needs_memory_for_its_image_and_its_stack(big, short):
    # Init leaves free just the pages the program takes, or one less: its
    # four, its image's above those, and one of stack for the pointers to
    # 3,000 empty strings. With one less nothing starts and none is gone.
    disk, _, every = disk_blocks(8, prog=program_file(BIG if big else GREET))
    reads = "".join(read_into(k, b) for k, b in enumerate(every["prog"]))
    free = """
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    a0, SI_FREE(t0)"""
    leave = fs.L["PAGES_PER_PROCESS"] + (3 if big else 0) + 1 - short
    init = f"""
{reads}
        li    a0, SYS_BRK
        li    a1, BRK_QUERY
        sys
        mv    s5, a0                   # the empty strings, on a page of 0s
        {free}
        addi  a0, a0, -{leave}
        li    t0, PAGE
        mul   a0, a0, t0
        add   a1, a0, s5
        li    a0, SYS_BRK
        sys
        li    a0, SYS_SPAWNW
        li    a1, 0
        li    a2, FOR_SELF
        mv    a3, s5
        li    a4, 3000
        li    a5, KEEP_ID
        sys
        mv    s1, a0
        bltz  s1, 1f
        {wait_for("s1")}
        mv    s1, a1
1:      {free}
        li    t0, 1000
        mul   a0, a0, t0
        add   a0, a0, s1
        {exit_with("a0")}
info:   .words SYSINFO / 3
"""
    code = fs.L["E_NOMEM"] if short else 123 if big else 42
    assert run(init, disk=disk).code_of(0) == 1000 * leave + code


def test_a_program_is_not_shown_what_its_pages_held():
    # Program 1 leaves 40s on 12 pages and ends; then a file program whose
    # image ends early on its second page adds up what is past that, and
    # what is on its own page below its stack.
    words = "V_USER + 9843 + 300"
    body = f"""
        li    s1, 0
        li    t0, {words}
        li    t1, (PAGE - 300) / 3
        call  sum
        li    t0, V_USER - 9840
        li    t1, 2000
        call  sum
        mv    a1, s1
        li    a0, SYS_EXIT
        sys
sum:    lw    t2, 0(t0)
        beqz  t2, 1f
        addi  s1, s1, 1
1:      addi  t0, t0, 3
        addi  t1, t1, -1
        bnez  t1, sum
        ret
        .org  {words} - 30
        .word 1
"""
    disk, _, every = disk_blocks(8, prog=program_file(program(body)))
    dirty = f"""
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + 12 * PAGE
        sys
        li    t0, V_USER + 9843
        li    t1, 12 * PAGE / 3
        li    t2, 40 * (1 + PAGE + PAGE * PAGE)  # each tryte 40
1:      sw    t2, 0(t0)
        addi  t0, t0, 3
        addi  t1, t1, -1
        bnez  t1, 1b
        {exit_with("zero")}
"""
    reads = "".join(read_into(k, b) for k, b in enumerate(every["prog"]))
    init = f"""
{reads}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        li    t0, FOR_SELF
{spawnw_from_window_0("t0")}
        mv    s1, a0
        {wait_for("s1")}
        mv    a0, a1
        {exit_with("a0")}
"""
    assert run(init, prog1=dirty, disk=disk).code_of(0) == 0


def test_proc_counts_a_file_programs_image():
    # Three pages past its own, which is one of its four: all of them
    # from the start, though the child still waits for the last block.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    init = f"""
{read_into(0, every["big"][0])}
        li    t0, FOR_SELF
{spawnw_from_window_0("t0")}
        mv    s1, a0
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    s2, PI_PAGES(t0)
        {exit_with("s2")}
pinfo:  .words PROCINFO / 3
"""
    assert run(init, disk=disk).code_of(0) == fs.L["PAGES_PER_PROCESS"] + 3


@pytest.mark.parametrize("uid", ["KEEP_ID", "0"])
def test_a_thread_starts_a_program_as_its_process(uid):
    # The process is user 5. Its thread reads the program into the
    # process's windows, starts it and hands over the rest, and its first
    # thread waits for the child. It may not name a user: its process is
    # not root, whatever its own record says.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    first, second, third = every["big"]
    init = f"""
        li    a0, SYS_SETUID
        li    a1, 5
        li    a2, 5
        li    a3, 5
        sys
        {thread("worker")}
        mv    s2, a0
        {join("s2")}
        mv    s1, a1
        bltz  s1, 1f
        {wait_for("s1")}
        mv    s1, a1
1:      {exit_with("s1")}
worker:
{read_into(0, first)}
{read_into(1, second)}
        li    a0, SYS_SPAWNW
        li    a1, 0
        li    a2, FOR_SELF
        li    a3, 0
        li    a4, 0
        li    a5, {uid}
        sys
        mv    s1, a0
        bltz  s1, 1f
{read_into(1, third)}
{loadw("s1", 1)}
        beqz  a0, 1f
        mv    s1, a0
1:      mv    a1, s1
        li    a0, SYS_TEXIT
        sys
"""
    want = 123 if uid == "KEEP_ID" else fs.L["E_PERM"]
    assert run(init, disk=disk).code_of(0) == want


@pytest.mark.parametrize("window", [-2, 9, -(10**12), 10**12])
@pytest.mark.parametrize("call", ["SYS_SPAWNW", "SYS_LOADW"])
def test_a_window_may_be_any_number_and_most_are_none(call, window):
    # Of a child still loading for loadw, whose window is its second word.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    init = f"""
{read_into(0, every["big"][0])}
        li    t0, FOR_SELF
{spawnw_from_window_0("t0")}
        mv    s1, a0
        li    a0, {call}
        li    a1, {window}
        li    a2, FOR_SELF
        li    a3, 0
        li    a4, 0
        li    a5, KEEP_ID
        {f"mv a2, a1{chr(10)}        mv a1, s1" if call == "SYS_LOADW" else ""}
        sys
        {exit_with("a0")}
"""
    want = E_NOPROG if call == "SYS_SPAWNW" else fs.L["E_INVAL"]
    assert run(init, disk=disk).code_of(0) == want


# A program that ends with its name's first six letters, 'a' as 1, in base 27.
SAYS_NAME = """
        li    a0, SYS_PROC
        li    a1, 2                    # itself: init is 0, the disk server 1
        la    a2, pinfo
        sys
        la    t0, pinfo
        li    a1, 0
        li    t1, 6
1:      lt    t2, PI_NAME(t0)
        li    t3, 27
        mul   a1, a1, t3
        addi  t2, t2, -96              # 'a' is 1
        add   a1, a1, t2
        addi  t0, t0, 1
        addi  t1, t1, -1
        bnez  t1, 1b
        li    a0, SYS_EXIT
        sys
        .align 3
pinfo:  .words PROCINFO / 3
"""
ABCDEF = sum(k * 27 ** (6 - k) for k in range(1, 7))


def test_a_name_across_a_page_is_whole():
    # argv[0], "abcdef", starts three trytes below the child's own
    # page: with an empty environment the arguments start at USER_SP - 3 less
    # their length, and that page's first tryte is V_USER - 9841.
    disk, first = disk_with(prog=program_file(program(SAYS_NAME)))
    init = f"""
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + PAGE
        sys
        li    s4, V_USER + 9842
        li    t2, 'a'
        li    t3, 6
1:      st    t2, 0(s4)
        addi  t2, t2, 1
        addi  s4, s4, 1
        addi  t3, t3, -1
        bnez  t3, 1b
        {start_from(first["prog"], args="V_USER + 9842", n="9841")}
"""
    assert run(init, disk=disk).code_of(0) == ABCDEF


def test_a_name_is_the_end_of_a_path_as_long_as_one_may_be():
    path = "x" * (fs.L["PATH_MAX"] - 7) + "/abcdef"
    disk, first = disk_with(prog=program_file(program(SAYS_NAME)))
    start = start_from(first["prog"], args="args", n=str(len(path) + 1))
    init = start.replace("li    a3, args", "la    a3, args")
    data = f'args:   .string "{path}"\n'
    assert run(init + data, disk=disk).code_of(0) == ABCDEF


@pytest.mark.parametrize("uid, code", [("KEEP_ID", 505), ("9", 905)])
def test_a_program_started_for_a_thread_is_its_processs_child(uid, code):
    # A thread of init, user 5, has its call served with a spawnw for it, as the
    # file server serves one: the child is init's, as user 5, or as another if
    # the server, root, says so (a setuid program).
    disk, _, every = disk_blocks(8, who=program_file(WHO))
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_SETUID
        li    a1, 5
        li    a2, 5
        li    a3, 5
        sys
        {thread("worker", "mv a3, s1")}
        mv    s2, a0
        {join("s2")}
        mv    s1, a1
        bltz  s1, 1f
        {wait_for("s1")}
        mv    s1, a1
1:      {exit_with("s1")}
worker: mv    a1, a0
        li    a0, SYS_CALL
        li    a2, 0
        sys
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
"""
    loader = f"""
{read_into(0, every["who"][0])}
        li    a0, SYS_RECEIVE
        sys
        mv    s1, a0                   # the calling thread
{spawnw_from_window_0("s1").replace("KEEP_ID", uid)}
        mv    a2, a0
        li    a0, SYS_REPLY
        mv    a1, s1
        sys
        {exit_with("zero")}
"""
    assert run(init, prog1=loader, disk=disk).code_of(0) == code


def test_a_program_started_as_another_user_keeps_its_groups():
    # spawnw names a user alone.
    groups = program(
        WHO_TEXT.replace("CR_EUID", "CR_EGID").replace("CR_RUID", "CR_RGID")
    )
    disk, first = disk_with(prog=program_file(groups))
    init = f"""
        li    a0, SYS_SETGID
        li    a1, 7
        li    a2, 8
        li    a3, 8
        sys
        {start_from(first["prog"], run_as="5")}
"""
    assert run(init, disk=disk).code_of(0) == 807


@pytest.mark.parametrize("pid", [str(-(10**12)), str(10**12)])
def test_loadw_of_no_process(pid):
    init = f"""
        li    s1, {pid}
{loadw("s1", 0)}
        {exit_with("a0")}
"""
    assert (
        run(init, disk=disk_with(prog=program_file(GREET))[0]).code_of(0)
        == fs.L["E_NOPROC"]
    )


@pytest.mark.parametrize("abandon", [False, True])
def test_a_program_loads_on_as_another_process_ends_until_it_is_given_up(abandon):
    # Program 1 ends while init has a program half loaded: init hands over
    # the rest, or gives it up, and then the kernel knows it no more.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    first, second, third = every["big"]
    rest = f"""
{read_into(0, second)}
{read_into(1, third)}
{loadw("s1", 0)}
        {wait_for("s1")}
        {exit_with("a1")}"""
    give_up = f"""
{loadw("s1", "LOADW_ABANDON")}
        li    a1, 1                    # it was there to give up
        bnez  a0, 1f
        li    s2, 1000                 # it ends killed on a hart of its
2:      li    a0, SYS_YIELD            # own, which proc, without K (C4a),
        sys                            # may see before it has: so ask
        li    a0, SYS_PROC             # until it is gone, a while at most
        mv    a1, s1
        la    a2, pinfo
        sys
        mv    a1, a0
        bnez  a0, 1f
        addi  s2, s2, -1
        bnez  s2, 2b
1:      {exit_with("a1")}"""
    init = f"""
{read_into(0, first)}
        li    t0, FOR_SELF
{spawnw_from_window_0("t0")}
        mv    s1, a0
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s2, a0
        {wait_for("s2")}
        {give_up if abandon else rest}
pinfo:  .words PROCINFO / 3
"""
    result = run(init, prog1=exit_with("zero"), disk=disk)
    assert result.code_of(0) == (fs.L["E_NOPROC"] if abandon else 123), result.console


@pytest.mark.parametrize(
    "size, above",
    [
        ("EXEC_LOW", 0),
        ("EXEC_LOW + 1", 1),
        ("EXEC_LOW + PAGE", 1),
        ("EXEC_LOW + PAGE + 1", 2),
        ("EXEC_LOW + LEAF_HALF * PAGE", None),
    ],
)
def test_an_image_gets_the_pages_its_size_takes(size, above):
    # Its first block alone, a loop, so it is there to ask about whether it
    # still loads or runs already: the pages it has. The largest there may be
    # is refused only for want of memory.
    n = eval(size, {}, fs.L)
    head = fs.split_word(fs.L["EXEC_MAGIC"]) + fs.split_word(n)
    loop = program_file(program("1:      j     1b\n"))[fs.L["EXEC_HEAD"] :]
    disk, _, every = disk_blocks(8, prog=head + loop)
    init = f"""
{read_into(0, every["prog"][0])}
        li    t0, FOR_SELF
{spawnw_from_window_0("t0")}
        mv    a1, a0
        bltz  a0, 1f
        li    a0, SYS_PROC
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    a0, PI_PAGES(t0)
1:      {exit_with("a0")}
pinfo:  .words PROCINFO / 3
"""
    want = fs.L["E_NOMEM"] if above is None else fs.L["PAGES_PER_PROCESS"] + above
    assert run(init, disk=disk).code_of(0) == want


ARGS_HELD = 4_000_000  # ticks, env_hold's: spawn's window after the measure
ARGS_LEN = 7000  # trytes: argv words for each would run past the own page

# Exits with argv[0]'s first tryte times 10000, its argc times 1000 and
# the argv words before the 0 word, up to 50.
ARGC_AND_ARGV = """
        lw    t1, 0(a1)
        lt    t5, 0(t1)
        li    t0, 0
        li    t2, 50
1:      lw    t1, 0(a1)
        beqz  t1, 2f
        addi  t0, t0, 1
        addi  a1, a1, 3
        blt   t0, t2, 1b
2:      li    t1, 1000
        mul   a1, a0, t1
        add   a1, a1, t0
        li    t1, 10000
        mul   t5, t5, t1
        add   a1, a1, t5
        li    a0, SYS_EXIT
        sys
"""


@pytest.mark.parametrize(
    "block, zap, lead",
    [
        (f'.string "{"A" * (ARGS_LEN - 1)}"', "zero", 0),  # one string, made many
        (f".zero {ARGS_LEN}", "t4", ord("X")),  # many empty ones, made one
    ],
    ids=["more ends", "fewer ends"],
)
@pytest.mark.parametrize("harts", [2, 3])
def test_a_childs_arguments_are_as_many_as_measured_though_the_parent_rewrites_them(
    harts, block, zap, lead
):
    # spawnw counts the caller's arguments, then spawn copies them to the
    # child and finds the strings in its copy for argv. A thread of the
    # parent writes over them between the two (env_hold): 0s, each a string
    # end, over one string, or Xs over the ends of many. The child gets argv
    # from its copy, as many strings as it finds there but no more than were
    # counted, and argc to match: one either way, with one argv word and the
    # 0 word, and no argv word past the space the count gave them, over its
    # strings, environment and image. init prints the clock before and after
    # the spawn, when the thread began, and what the child said.
    disk, first = disk_with(child=program_file(program(ARGC_AND_ARGV)))
    init = f"""
        .gp   USER_GP
{OPEN_DISK}
        {thread("zapper")}
        mv    s2, a0
{read_into(0, first["child"])}
        csrr  s7, time
        la    t0, go
        sw    s7, 0(t0)
        li    a0, SYS_SPAWNW
        li    a1, 0
        li    a2, FOR_SELF
        la    a3, args
        li    a4, {ARGS_LEN}
        li    a5, KEEP_ID
        sys
        csrr  s6, time
        bltz  a0, 9f
        mv    s1, a0
        {wait_for("s1")}
        mv    s3, a1
        {join("s2")}
        mv    a0, s7
        call  putn
        mv    a0, s6
        call  putn
        la    t0, began
        lw    a0, 0(t0)
        call  putn
        mv    a0, s3
        call  putn
        li    a0, 0
9:      {exit_with("a0")}
zapper: la    t0, go
1:      lw    t1, 0(t0)
        beqz  t1, 1b
        li    t0, {ARGS_HELD // 4}
        add   t0, t0, t1
2:      csrr  t1, time
        blt   t1, t0, 2b
        la    t2, began
        sw    t1, 0(t2)
        la    t2, args
        li    t3, {ARGS_LEN - 1}
        li    t4, 'X'
3:      st    {zap}, 0(t2)
        addi  t2, t2, 1
        addi  t3, t3, -1
        bnez  t3, 3b
        li    a1, 0
        li    a0, SYS_TEXIT
        sys
        .align 1
go:     .word 0
began:  .word 0
args:   {block}
{PUTN}
"""
    kernel = kernel_with("data.s", "env_hold: .word 0", f"env_hold: .word {ARGS_HELD}")
    image = build(init, disk_server=True, kernel=str(kernel))
    ram = build_ram_pages(image, False)
    result = run_image(image, ram, 400_000_000, harts, disk=disk)
    assert result.code_of(0) == 0, result.console[-600:]
    before, spawned, began, said_ = said(result)
    assert spawned - before >= ARGS_HELD, result.console  # spawn was held
    assert before + ARGS_HELD // 4 <= began < spawned, result.console  # in it
    # The thread's writes were in the copy (argv[0] starts with one), argc
    # is 1 and there is one argv word.
    assert said_ == lead * 10000 + 1 * 1000 + 1, result.console
