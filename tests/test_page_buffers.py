"""A system call's buffer of words may cross a page of the caller's (#256):
proc, info, hartinfo, getcred and setgroups write or read it, and spawnas
reads its record, whichever side of a page boundary each word is on. Each
buffer here starts on the stack's first page and ends on the process's
own: half its words below V_USER - 9841, the own page's first tryte, and
half above. An aligned word never crosses a page, as every page starts at
a tryte 2 above a multiple of 3, so the boundary falls between words."""

from tests.kernel import run
from tests.test_files import L, report, said
from tests.test_spawnw import WHOALL, disk_with, program_file, start_as
from tests.test_spawnw import run as run_with_disk_server

# The own page's first tryte, and the first word's address on it.
EDGE = L["V_USER"] - L["PAGE"] // 2
assert EDGE % 3 == 2


def across(size: int, below: int | None = None) -> int:
    """The address of a buffer of size trytes with `below` of its words
    (half by default) below EDGE: a word's address is its middle tryte,
    so the buffer's first tryte is one below it."""
    at = EDGE + 1 - 3 * (size // 6 if below is None else below)
    assert at % 3 == 0 and at - 1 < EDGE < at - 1 + size
    return at


def words(at: str, offsets: list[str]) -> list[str]:
    """Steps that print the word at each offset from at."""
    return [f"        li    t0, {at}\n        lw    a0, {off}(t0)" for off in offsets]


def call(number: str, *args: str) -> str:
    load = {True: "la", False: "li"}
    regs = "".join(
        f"\n        {load[a.isidentifier() and a.islower()]}    a{k}, {a}"
        for k, a in enumerate(args, 1)
    )
    return f"        li    a0, {number}{regs}\n        sys"


def same_both_ways(
    name: str,
    args: tuple[str, ...],
    size: str,
    offsets: list[str],
    below: int | None = None,
    first: str = "        li    a0, 0",
    data: str = "",
):
    """After `first`, the call into an ordinary buffer, then into one
    across EDGE, filled with 13s first: each says 0 and leaves the same
    words, so the kernel wrote each where the caller reads it."""
    at = across(L[size], below)
    fill = "".join(f"\n        sw    t1, {3 * k}(t0)" for k in range(L[size] // 3))
    program = report(
        first,
        call(name, *args, "plain"),
        *words("plain", offsets),
        f"        li    t0, {at}\n        li    t1, 13{fill}\n"
        + call(name, *args, str(at)),
        *words(str(at), offsets),
        data=f"        .align 1\nplain:  .words {size} / 3\n{data}",
    )
    got = said(run(program))[1:]
    half = len(got) // 2
    assert got[0] == 0 and got[:half] == got[half:], got


def test_proc_writes_across_a_page():
    # The name's nine trytes, PI_NAME on, are the three words from 12:
    # with five words below the edge, three trytes below it and six above.
    first = across(L["PROCINFO"], below=5) + L["PI_NAME"]
    assert first < EDGE <= first + L["PROC_NAME"] - 1  # the name crosses
    offsets = ["PI_STATE", "PI_PARENT", "12", "15", "18"]
    offsets += ["PI_SIGMASK", "PI_SIGIGN", "PI_SIGCATCH"]
    name = call("SYS_NAME", "long")
    long = '        .align 1\nlong:   .string "abcdefgh"\n'
    same_both_ways(
        "SYS_PROC", ("0",), "PROCINFO", offsets, first=name, data=long, below=5
    )


def test_info_writes_across_a_page():
    # The version's nine trytes, SI_RELEASE on, are the words from 21.
    offsets = ["SI_PAGES", "SI_NPROC", "SI_HARTS", "21", "24", "27", "SI_BOOTED"]
    same_both_ways("SYS_INFO", (), "SYSINFO", offsets)


def test_hartinfo_writes_across_a_page():
    # One word below the edge: when the hart started is above it.
    offsets = ["HI_STARTED", "HI_STARTEDH"]
    same_both_ways("SYS_HARTINFO", ("0",), "HARTINFO", offsets, below=1)


def test_setgroups_reads_and_getcred_writes_across_a_page():
    groups = across(9)  # three words, one below the edge
    cred = across(L["CRED"])  # its groups where setgroups' were

    def fill(values) -> str:
        return f"        li    t0, {groups}" + "".join(
            f"\n        li    t1, {v}\n        sw    t1, {3 * k}(t0)"
            for k, v in enumerate(values)
        )

    program = report(
        fill([5, 6, 7]) + "\n" + call("SYS_SETGROUPS", str(groups), "3"),
        # 13s where the groups were: only getcred puts them back.
        fill([13, 13, 13]) + "\n" + call("SYS_GETCRED", "FOR_SELF", str(cred)),
        *words(
            str(cred), ["CR_NGROUPS", "CR_GROUPS", "CR_GROUPS + 3", "CR_GROUPS + 6"]
        ),
    )
    assert cred + L["CR_GROUPS"] == groups
    assert said(run(program)) == [0, 0, 3, 5, 6, 7]


def test_spawnas_reads_its_record_across_a_page():
    at = across(L["RUNAS"])
    setup = f"""
        li    t0, {at}
        li    t1, 5
        sw    t1, RA_UID(t0)
        li    t1, 7
        sw    t1, RA_GID(t0)
        li    t1, 6
        sw    t1, RA_RUID(t0)
        li    t1, 8
        sw    t1, RA_RGID(t0)"""
    disk, first = disk_with(whoall=program_file(WHOALL))
    result = run_with_disk_server(
        start_as(first["whoall"], "KEEP_ID", "KEEP_ID", str(at), setup), disk=disk
    )
    # As test_spawnw's record at the page's top: every id from the record.
    assert result.code_of(0) == 57768, result.console
