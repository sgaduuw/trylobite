"""Process creation, the page allocator and reclaimed memory."""

from tests.kernel import (
    DONE,
    EXIT,
    TABLE_PAGES,
    _assemble,
    build,
    exit_with,
    run,
    run_image,
    wait_for,
)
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
