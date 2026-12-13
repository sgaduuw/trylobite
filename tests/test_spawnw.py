"""spawnw: start a program from a file. The caller reads the file's blocks
into consecutive block windows, from the disk server, and the kernel
copies the image after EXEC_MAGIC and its size into a fresh page at
V_USER, and the pages above it as far as it reaches (include/layout.s);
what the windows do not hold comes after, by loadw.
tools/fs.py makes the program files, from images assembled to run at
V_USER."""

import pytest

from tests.kernel import OPEN_DISK, _assemble, disk_io, exit_with, new_disk, wait_for
from tests.kernel import run as run_kernel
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
WHO = program("""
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
""")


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
        {exit_with("a0")}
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
    assert result.code_of(0) == fs.L["WAIT_KILLED"]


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
