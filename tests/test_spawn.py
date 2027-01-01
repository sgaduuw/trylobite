"""Process creation, the page allocator and reclaimed memory."""

import pytest

from tests.kernel import (
    DONE,
    EXIT,
    TABLE_PAGES,
    _assemble,
    build,
    exit_with,
    join,
    kernel_with,
    run,
    run_image,
    thread,
    wait_for,
)
from tests.test_files import PUTN, said
from tools import fs

NPROC = fs.L["NPROC"]
P_FREE = fs.L["P_PROG0"] + 3 + TABLE_PAGES  # three programs, then the tables
PAGES_PER_PROCESS = fs.L["PAGES_PER_PROCESS"]

WAIT = "li a0, SYS_RECV\n        sys\n        " + DONE  # holds its pages


def spawn(program: int, into: str = "a0") -> str:
    move = "" if into == "a0" else f"\n        mv    {into}, a0"
    return f"li    a0, SYS_SPAWN\n        li    a1, {program}\n        sys{move}"


def test_spawn_returns_process_numbers():
    init = f"""
        {spawn(1, "s0")}
        {spawn(2, "s1")}
        li    t0, 3
        mul   a1, s0, t0
        add   a1, a1, s1          # 3 * first + second
        {EXIT}
    """
    assert run(init).code_of(0) == 3 * 1 + 2


def test_spawning_a_missing_program_fails():
    init = f"""
        {spawn(3, "s0")}
        {spawn(-1, "s1")}
        add   a1, s0, s1
        {EXIT}
    """
    assert run(init).code_of(0) == -4


def test_each_spawn_runs_its_own_copy_of_the_program():
    # The program counts in its own memory; spawned twice, both copies
    # start from the image, so both count to 1.
    counter = f"""
        la    t0, count
        lw    t1, 0(t0)
        addi  t1, t1, 1
        sw    t1, 0(t0)
        {exit_with("t1")}
count:  .word 0
    """
    result = run(f"{spawn(1)}\n        {spawn(1)}\n        {DONE}", counter)
    assert [c for p, c in result.exits() if p in (1, 2)] == [1, 1]


def test_spawn_fails_when_memory_runs_out():
    # Seven free pages, one for the log: room for init, not a child.
    init = f"""
        {spawn(1)}
        {spawn(1)}
        mv    a1, a0
        {EXIT}
    """
    result = run(init, WAIT, ram_pages=P_FREE + 7)
    assert result.code_of(0) == -3


def test_spawn_fails_when_the_table_is_full():
    # Room in memory for one process more than there are slots: init and
    # NPROC - 1 children fill the table, and the next spawn finds no slot.
    init = f"""
        li    s1, NPROC - 1
1:      {spawn(1)}
        addi  s1, s1, -1
        bnez  s1, 1b
        {spawn(1)}
        mv    a1, a0
        {EXIT}
    """
    pages = P_FREE + PAGES_PER_PROCESS * (NPROC + 1)
    result = run(init, WAIT, ram_pages=pages, max_steps=100_000_000)
    assert result.code_of(0) == -1


def test_exited_processes_give_their_memory_back():
    # Memory for init and one child only, yet init starts four children in
    # turn: each spawn succeeds only once the previous child's pages return.
    init = f"""
        li    s0, 0
1:      {spawn(1)}
        bgez  a0, 2f
        li    a0, SYS_YIELD          # no memory yet: let the child finish
        sys
        j     1b
2:      addi  s0, s0, 1
        li    t0, 4
        blt   s0, t0, 1b
        {DONE}
    """
    pages = P_FREE + 2 * PAGES_PER_PROCESS  # init, one child and the log
    result = run(init, DONE, ram_pages=pages, max_steps=3_000_000)
    assert result.exit_code == 0
    assert sum(1 for p, _ in result.exits() if p != 0) == 4  # every child exited


def test_a_reused_slot_does_not_see_its_old_tenants_translations():
    # Program 1 ("A") runs in slot 1 and exits. Init then spawns program 2
    # ("B") until one lands in slot 1 again, and so gets the same ASID.
    # Without a fence.vm the TLB would still map V_USER to A's freed page,
    # and that B would print A or crash. Init waits for each child, which
    # frees its slot: an ended child it never waited for would hold one.
    first = """
        la    a1, msg_a
        li    a0, SYS_PUTS
        sys
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
msg_a:  .string "A\\n"
    """
    second = """
        la    a1, msg_b
        li    a0, SYS_PUTS
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
msg_b:  .string "B\\n"
    """
    init = f"""
        {spawn(1, "s1")}
        li    a0, SYS_RECV           # A says it is done
        sys
        {wait_for("s1")}
1:      {spawn(2, "s1")}
        {wait_for("s1")}
        li    t0, 1
        bne   s1, t0, 1b
        {DONE}
    """
    result = run(init, first, second, max_steps=100_000_000)
    assert result.exit_code == 0
    assert result.console.count("A\n") == 1
    # Slots 2 to NPROC - 1, then slot 1 again (slot 0 is init's).
    assert result.console.count("B\n") == NPROC - 1
    assert [p for p, _ in result.exits()].count(1) == 2


def test_a_recycled_page_table_starts_empty():
    # Program 1 exits and frees its pages; program 2 is then built from
    # them and left blocked, so the machine halts with it alive. Its leaf
    # table must hold exactly one entry, the process's own page, whatever
    # the page held before: a stale entry could map memory it should never
    # see.
    first = (
        "li a0, SYS_SEND\n        li a1, 0\n        li a2, 1\n        sys\n        "
        + DONE
    )
    init = f"""
        {spawn(1)}
        li    a0, SYS_RECV
        sys
        li    a0, SYS_YIELD
        sys
        {spawn(2)}
        {DONE}
    """
    image = build(init, first, WAIT)
    result = run_image(image)
    assert result.exit_code == 1  # deadlock: program 2 waits forever
    k = image.symbols
    procs = result.procs()

    def record(slot: int, offset: int) -> int:
        return procs + slot * k["PCB_SIZE"] + offset

    pages = ("PCB_ROOTPG", "PCB_MIDPG", "PCB_LEAFPG", "PCB_USERPG")
    first_pages = set(result.words([record(1, k[p]) for p in pages]))
    (leaf,) = result.words([record(2, k["PCB_LEAFPG"])])
    assert leaf is not None
    assert leaf in first_pages  # precondition: the table really was recycled
    centre = leaf * k["PAGE"]
    entries = result.words([centre + 3 * i for i in range(-3280, 3281)])
    assert sum(1 for e in entries if e) == 1
    assert entries[3280] != 0  # index 0: the process's page


def test_a_program_copied_over_run_code_runs_its_own_code():
    # Program 1 runs from its page and exits; program 2's text is then
    # copied into that page. A hart that ran program 1 may still hold its
    # instructions, so it must fence.i before it runs program 2 (#278).
    # Under --strict-fence-i a hart keeps what it decoded until its own
    # fence.i, so at one hart, without the fence, program 2 runs program
    # 1's code and exits 1. (words() reruns the image in the debugger,
    # without the option: the pages a spawn takes do not depend on it.)
    first = (
        "li a0, SYS_SEND\n        li a1, 0\n        li a2, 1\n        sys\n        "
        "li a1, 1\n        " + EXIT
    )
    second = "li a1, 2\n        " + EXIT
    init = f"""
        {spawn(1)}
        li    a0, SYS_RECV
        sys
        li    a0, SYS_YIELD
        sys
        {spawn(2)}
        {DONE}
    """
    image = build(init, first, second)
    result = run_image(image, options=("--strict-fence-i", "--no-jit"))
    k = image.symbols
    procs = result.procs()
    (a, b) = result.words(
        [procs + slot * k["PCB_SIZE"] + k["PCB_USERPG"] for slot in (1, 2)]
    )
    assert a is not None and a == b  # precondition: the page really was reused
    assert result.code_of(1) == 1
    assert result.code_of(2) == 2


def test_a_build_may_add_up_to_nprog_max_programs():
    # Program n is loaded at page P_PROG0 + n: the last one, NPROG_MAX - 1,
    # starts and exits with its own number; one past it is no program.
    last = fs.L["NPROG_MAX"] - 1
    progs = "".join(
        f"""
        .section prog{n}, (P_PROG0 + {n}) * PAGE, V_USER
        li    a1, {n}
        {EXIT}
"""
        for n in range(1, last + 1)
    )
    image = _assemble(
        ["-"],
        stdin=f"""
        .equ  NPROG, {last + 1}
        .include "include/kernel.s"
        .section prog0, P_PROG0 * PAGE, V_USER
        {spawn(last + 1)}
        mv    s0, a0                 # no such program
        {spawn(last, "s1")}
        {wait_for("s1")}
        add   a1, a1, s0
        {EXIT}
{progs}""",
    )
    pages = fs.L["P_PROG0"] + last + 1 + TABLE_PAGES + 3 * PAGES_PER_PROCESS
    result = run_image(image, ram_pages=pages)
    assert result.code_of(0) == last + fs.L["E_NOPROG"]


def test_a_program_image_may_take_several_pages():
    # Program 1 says its image takes three pages (IMAGE_PAGES): its code
    # starts in the first, jumps to the third and reads a word from the
    # second. Program 2 is loaded in the page after them, and the pages
    # after that are free: one page of RAM fewer and program 1 does not
    # fit.
    image = _assemble(
        ["-"],
        stdin=f"""
        .equ  NPROG, 3
        .include "include/kernel.s"
        .section prog0, P_PROG0 * PAGE, V_USER
        {spawn(1, "s0")}
        {wait_for("s0")}
        mv    s1, a1
        {spawn(2, "s0")}
        {wait_for("s0")}
        li    t0, 1000
        mul   a1, a1, t0
        add   a1, a1, s1
        {EXIT}
        .section prog1, (P_PROG0 + 1) * PAGE, V_USER
        .org  V_USER + IMAGE_PAGES
        .word 3
        .org  V_USER
        j     far
        .org  V_USER + PAGE
middle: .word 41
        .org  V_USER + 2 * PAGE
far:    la    t0, middle
        lw    a1, 0(t0)
        addi  a1, a1, 1
        {EXIT}
        .section prog2, (P_PROG0 + 4) * PAGE, V_USER
        li    a1, 7
        {EXIT}
""",
    )
    # Free from P_PROG0 + 5, past the process table's pages, to the last
    # page: init, the log's page, and program 1 with its two pages more.
    pages = fs.L["P_PROG0"] + 5 - 1 + TABLE_PAGES + 2 * PAGES_PER_PROCESS + 1 + 2
    assert run_image(image, ram_pages=pages).code_of(0) == 7 * 1000 + 42
    short = run_image(image, ram_pages=pages - 1)  # program 1 does not fit
    assert short.code_of(0) == 7 * 1000 + fs.L["E_NOMEM"]


@pytest.mark.parametrize("spoil", [False, True])
def test_a_spawn_reads_the_environment_again(spoil):
    # environ takes a block at the end of the process's memory, but a
    # program may write over its end later: the spawn then finds a tryte
    # that is not there, and starts nothing.
    init = f"""
        li    s3, V_USER + 9841 - 3    # "A", its 0, and the block's 0
        li    t1, 'A'
        st    t1, 0(s3)
        st    zero, 1(s3)
        st    zero, 2(s3)
        li    a0, SYS_ENVIRON
        mv    a1, s3
        sys
        bnez  a0, 9f
        li    t1, {"'B'" if spoil else "0"}
        st    t1, 2(s3)
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
9:      {exit_with("a0")}
"""
    result = run(init, exit_with("zero"))
    assert result.code_of(0) == (fs.L["E_FAULT"] if spoil else 1), result.console


def test_no_page_shows_what_its_last_owner_left():
    # Program 1 fills a heap, its block windows and stack pages with 40s
    # and ends. Init then takes pages of each kind, the ones just given
    # back, and adds up every word of them: 0.
    def fill(at: str, pages: int) -> str:
        return f"""
        li    t0, {at}
        li    t1, {pages} * PAGE / 3
        li    t2, 40 * (1 + PAGE + PAGE * PAGE)  # each tryte 40
1:      sw    t2, 0(t0)
        addi  t0, t0, 3
        addi  t1, t1, -1
        bnez  t1, 1b"""

    def look(at: str, pages: int) -> str:
        return f"""
        li    t0, {at}
        li    t1, {pages} * PAGE / 3
1:      lw    t2, 0(t0)
        beqz  t2, 2f
        addi  s1, s1, 1
2:      addi  t0, t0, 3
        addi  t1, t1, -1
        bnez  t1, 1b"""

    def windows(n: int) -> str:
        return "".join(
            f"""
        li    a0, SYS_WINDOW
        li    a1, {k}
        sys"""
            for k in range(n)
        )

    heap, window = "V_USER + 9843", "V_BLOCK - 9840"
    stack = "V_USER - 9840 - 3 * PAGE"
    dirty = f"""
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + 4 * PAGE
        sys
        {windows(3)}
        {fill(heap, 4)}
        {fill(window, 3)}
        {fill(stack, 3)}
        {exit_with("zero")}
"""
    init = f"""
        {spawn(1, "s1")}
        {wait_for("s1")}
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + 2 * PAGE
        sys
        {windows(2)}
        li    s1, 0
        {look(heap, 2)}
        {look(window, 2)}
        {look(stack, 3)}
        {exit_with("s1")}
"""
    result = run(init, dirty)
    assert result.code_of(1) == 0, result.console
    assert result.code_of(0) == 0


def test_a_thread_spawns_and_sets_the_environment_for_its_process():
    # The thread makes "Q" its environment and starts program 1, which
    # the first thread, its parent, waits for; and one it starts itself
    # then gets the same.
    init = f"""
        {thread("worker")}
        mv    s2, a0
        {join("s2")}
        mv    s1, a1
        {wait_for("s1")}
        mv    s2, a1
        {spawn(1, "s1")}
        {wait_for("s1")}
        li    t0, 1000
        mul   s2, s2, t0
        add   a1, a1, s2
        {EXIT}
worker: li    a0, SYS_ENVIRON
        la    a1, block
        sys
        {spawn(1)}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
block:  .string "Q"
        .zero 1
"""
    child = f"""
        lt    a1, 0(a2)                # its environment's first tryte
        {EXIT}
"""
    result = run(init, child)
    assert result.code_of(0) == ord("Q") * 1001, result.console


@pytest.mark.parametrize("more, code", [(0, 0), (1, fs.L["E_2BIG"])])
@pytest.mark.parametrize("at", [0, 100])
def test_the_longest_environment(at, more, code):
    # One string and the block's last 0, ENV_MAX trytes in all, or one more,
    # from a page's first tryte on or from within it.
    init = f"""
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + 4 * PAGE
        sys
        li    s1, V_USER + 9842 + {at}
        mv    t0, s1
        li    t1, V_USER + 9842 + {at} + ENV_MAX - 2 + {more}
        li    t2, 'x'
1:      st    t2, 0(t0)
        addi  t0, t0, 1
        blt   t0, t1, 1b
        li    a0, SYS_ENVIRON
        mv    a1, s1
        sys
        {exit_with("a0")}
"""
    assert run(init).code_of(0) == code


@pytest.mark.parametrize("at", ["-1", "0", "V_USER + 9842"])
def test_an_environment_that_is_not_the_callers_is_refused(at):
    # The last is the page after a one-page program's own.
    init = f"""
        li    a0, SYS_ENVIRON
        li    a1, {at}
        sys
        {exit_with("a0")}
"""
    assert run(init).code_of(0) == fs.L["E_FAULT"]


def test_the_windows_go_back_when_the_process_ends():
    # Program 1 takes all it may have, and ends: as many pages are free.
    free = """
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    a0, SI_FREE(t0)"""
    init = f"""
        {free}
        mv    s3, a0
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {free}
        sub   a0, s3, a0
        {exit_with("a0")}
info:   .words SYSINFO / 3
"""
    takes = "".join(
        f"""
        li    a0, SYS_WINDOW
        li    a1, {k}
        sys"""
        for k in range(fs.L["NWIN"])
    )
    assert run(init, takes + "\n" + exit_with("zero")).code_of(0) == 0


@pytest.mark.parametrize("window", ["-1", "NWIN", str(-(10**12)), str(10**12)])
def test_there_are_no_more_windows_than_there_are(window):
    init = f"""
        li    a0, SYS_WINDOW
        li    a1, {window}
        sys
        {exit_with("a0")}
"""
    assert run(init).code_of(0) == fs.L["E_INVAL"]


def test_a_window_one_has_stays_as_it_is():
    # Asked for again, it takes no other page.
    get = """
        li    a0, SYS_WINDOW
        li    a1, 0
        sys"""
    free = """
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    a0, SI_FREE(t0)"""
    init = f"""
        {get}
        {free}
        mv    s1, a0
        {get}
        mv    s2, a0
        {free}
        sub   a0, s1, a0
        add   a0, a0, s2
        {exit_with("a0")}
info:   .words SYSINFO / 3
"""
    assert run(init).code_of(0) == 0


# Grow the heap until s0 pages are free.
LEAVE = """
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    a1, SI_FREE(t0)
        sub   a1, a1, s0
        li    t0, PAGE
        mul   a1, a1, t0
        li    t0, V_USER + 9842        # the heap's start
        add   a1, a1, t0
        li    a0, SYS_BRK
        sys"""


@pytest.mark.parametrize(
    "what, free, ends",
    [
        ("heap", 2, "0"),
        ("heap", 1, "E_NOMEM"),
        ("stack", 2, "0"),
        ("stack", 1, "E_NOMEM"),
        ("window", 1, "0"),
        ("window", 0, "E_NOMEM"),
    ],
)
def test_the_last_free_page_may_be_had_and_no_more(what, free, ends):
    # Of the free pages it takes them all, or one more than there are. A
    # stack that cannot grow is a fault.
    take = free if ends == "0" else free + 1
    if what == "heap":
        ask = f"""
        mv    a1, a0                   # the break now
        li    t0, {take} * PAGE
        add   a1, a1, t0
        li    a0, SYS_BRK
        sys
        bltz  a0, 1f
        li    a0, 0
1:"""
    elif what == "window":
        ask = """
        li    a0, SYS_WINDOW
        li    a1, 0
        sys"""
    else:
        ask = f"""
        li    t0, V_USER - {take} * PAGE
        st    zero, 0(t0)
        li    a0, 0"""
    child = f"""
        li    s0, {free}
        {LEAVE}
        {ask}
        {exit_with("a0")}
info:   .words SYSINFO / 3
"""
    init = f"""
        {spawn(1, "s1")}
        {wait_for("s1")}
        li    t0, 1000
        mul   a0, a0, t0
        add   a1, a1, a0
        {exit_with("a1")}
"""
    fault = 1000 * fs.L["WAIT_FAULTED"] + fs.L["CAUSE_STORE_PAGE"]
    want = 0 if ends == "0" else fault if what == "stack" else fs.L[ends]
    assert run(init, child).code_of(0) == want


def test_an_image_page_is_copied_to_its_last_tryte():
    # The last word of a page, whose three trytes are each 40.
    child = f"""
        la    t1, last
        lw    a1, 0(t1)
        li    t0, 40 * (1 + PAGE + PAGE * PAGE)
        sub   a1, a1, t0
        {EXIT}
        .org  V_USER + 9840
last:   .word 40 * (1 + PAGE + PAGE * PAGE)
"""
    init = f"""
        {spawn(1, "s1")}
        {wait_for("s1")}
        {exit_with("a1")}
"""
    result = run(init, child)
    assert result.code_of(1) == 0, result.console


def test_every_slot_is_used_and_the_last_free_one_is_found():
    # Children that wait fill the table, all slots but init's, each the next
    # number, until none is free. Then the last one ends: the search, which
    # starts after it, goes all the way round to it.
    init = f"""
        li    s2, 0
1:      {spawn(1)}
        bltz  a0, 2f
        addi  s2, s2, 1
        mv    s1, a0
        j     1b
2:      mv    s3, a0
        li    a0, SYS_SEND
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        {spawn(1)}
        sub   a0, a0, s1               # the same number again
        li    t0, 100
        mul   a0, a0, t0
        sub   a0, a0, s3
        li    t0, 1000
        mul   a0, a0, t0
        add   a0, a0, s2
        {exit_with("a0")}
"""
    child = f"""
        li    a0, SYS_RECV
        sys
        {exit_with("zero")}
"""
    n = fs.L["NPROC"]
    result = run(init, child, ram_pages=6 * n, max_steps=100_000_000)
    assert result.code_of(0) == -1000 * fs.L["E_NOSLOT"] + n - 1


def test_a_child_nobody_waited_for_keeps_its_slot():
    # Its number comes round only when its parent has heard how it ended.
    init = f"""
        {spawn(1, "s1")}
        li    s2, NPROC + 10
1:      {spawn(2, "s3")}
        bltz  s3, 2f
        beq   s3, s1, 2f               # its slot, given to another
        {wait_for("s3")}
        addi  s2, s2, -1
        bnez  s2, 1b
        {wait_for("s1")}
        {exit_with("a1")}
2:      li    a1, -1
        {exit_with("a1")}
"""
    result = run(
        init,
        "        li    a1, 77\n" + EXIT,
        exit_with("zero"),
        max_steps=100_000_000,
    )
    assert result.code_of(0) == 77


def test_a_refused_environment_leaves_the_one_there_was():
    init = f"""
        li    a0, SYS_ENVIRON
        li    a1, -1
        sys
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        {exit_with("a0")}
"""
    child = f"        {exit_with('zero')}"
    assert run(init, child).code_of(0) == 1


ENV_HOLD = "env_hold: .word 0"
ENV_HELD = 4_000_000  # ticks


def old_and_new(prefix: str = "") -> str:
    """The two environments of the test below, each a string and the block's
    0, labelled apart in each program (build assembles them together)."""
    return f"""
{prefix}old: .string "AAAA"
        .zero 1
{prefix}new: .string "BBBBBBBB"
        .zero 1
"""


# Exits with 1 if its environment is the old block, tryte for tryte, 2 if the
# new one, and 0 if neither: not a scan for the end, which may run on past
# a block cut short.
WHICH_ENV = f"""
        la    a0, c_old
        li    a1, 6
        call  same
        li    s1, 1
        bnez  a0, 9f
        la    a0, c_new
        li    a1, 10
        call  same
        li    s1, 2
        bnez  a0, 9f
        li    s1, 0
9:      {exit_with("s1")}
same:   mv    t0, a2
1:      lt    t1, 0(a0)
        lt    t2, 0(t0)
        bne   t1, t2, 2f
        addi  a0, a0, 1
        addi  t0, t0, 1
        addi  a1, a1, -1
        bnez  a1, 1b
        li    a0, 1
        ret
2:      li    a0, 0
        ret
{old_and_new("c_")}
"""


def held_spawn(harts: int, change: str) -> int:
    """Which environment (WHICH_ENV) a child got when init's thread did
    `change` as spawn was held between its measure of init's environment
    and its copy (env_hold), the old block being init's. init prints the
    clock before and after the spawn, when the thread began, and which the
    child got; the hold and the thread's place in it are checked."""
    init = f"""
        .gp   USER_GP
        li    a0, SYS_ENVIRON
        la    a1, old
        sys
        {thread("changer")}
        mv    s2, a0
        csrr  s7, time
        {spawn(1, "s1")}
        csrr  s6, time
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
        li    a1, 0
        {EXIT}
changer: csrr t0, time
        li    t1, {ENV_HELD // 4}
        add   t0, t0, t1
1:      csrr  t1, time
        blt   t1, t0, 1b
        la    t2, began
        sw    t1, 0(t2)
        {change}
        li    a1, 0
        li    a0, SYS_TEXIT
        sys
        .align 1
began:  .word 0
{old_and_new()}
{PUTN}
"""
    kernel = kernel_with("data.s", ENV_HOLD, f"env_hold: .word {ENV_HELD}")
    image = build(init, WHICH_ENV, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=400_000_000)
    assert result.exit_code == 0, result.console[-400:]
    before, spawned, began, seen = said(result)
    assert spawned - before >= ENV_HELD, result.console  # spawn was held
    assert before + ENV_HELD // 4 <= began < spawned, result.console  # in it
    return seen


@pytest.mark.parametrize("harts", [2, 3])
def test_an_environment_changed_as_a_child_is_spawned_is_the_old_or_the_new(harts):
    # A thread of the parent makes a longer block its environment between
    # spawn's measure and its copy: the child gets one or the other, whole,
    # not the old one's length of the new, a block with no end (C4c2). The
    # old, as the store waits for spawn's PROC; the new would mean the window
    # came before the measure.
    change = "li    a0, SYS_ENVIRON\n        la    a1, new\n        sys"
    assert held_spawn(harts, change) == 1


@pytest.mark.parametrize("harts", [2, 3])
def test_a_childs_environment_ends_though_the_parent_rewrites_it_as_it_is_copied(
    harts,
):
    # A thread of the parent writes over its block's two 0s between spawn's
    # measure and its copy, as its own memory is its own to write: the child's
    # block still ends where it was measured to, with the two 0s, so it is
    # the old block. Above it is the child's image (USER_SP), no 0.
    change = """la    t2, old
        li    t3, 'X'
        st    t3, 4(t2)
        st    t3, 5(t2)"""
    assert held_spawn(harts, change) == 1
