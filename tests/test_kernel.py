"""Boot, isolation, preemption, faults and messages."""

import re
import tempfile
from pathlib import Path

import pytest

from tests.kernel import (
    _WORK,
    BREAKPOINT,
    CHECKED,
    DONE,
    EXIT,
    GETPID_LOOP,
    LOAD_PAGE_FAULT,
    PUTC_LOOP,
    REGISTERS,
    ROOT,
    SPAWN_BOTH,
    _assemble,
    assemble_file,
    build,
    detrytus,
    exit_with,
    kernel_with,
    run,
    run_image,
    send_to_2,
    start,
)
from tools import room


def test_demo_boots_spawns_passes_messages_and_powers_off():
    result = run_image(assemble_file(ROOT / "demo.s"))
    assert result.exit_code == 0
    lines = result.console.splitlines()
    assert result.after_boot.startswith("init: starting pong and ping\n")
    sent = [ln for ln in lines if ln.startswith("ping: sending")]
    got = [ln for ln in lines if ln.startswith("pong: got")]
    assert sent == [f"ping: sending {n}" for n in (1, 2, 3)]
    assert got == [f"pong: got {n}" for n in (1, 2, 3)]  # in order, none lost
    assert sorted(result.exits()) == [(0, 0), (1, 0), (2, 0)]
    assert result.ticks() > 0  # pong's spin was preempted
    assert lines[-1].startswith("trylobite: all processes exited")


def test_the_timer_preempts_a_process_that_never_yields():
    # Program 1 spins forever without a system call. Program 2 can only
    # run if the timer takes the processor away from it.
    result = run(SPAWN_BOTH, "1: j 1b", DONE, max_steps=400_000)
    assert result.exit_code is None  # the spinner keeps the machine alive
    assert result.code_of(2) == 0


@pytest.mark.parametrize("harts", [1, 3])
def test_the_timer_preempts_a_process_that_keeps_making_system_calls(harts):
    # One child per hart, each asking for its pid forever. Init yields
    # to them and can only run again, and exit, if a child's slice ends
    # though it keeps entering the kernel: a slice starts when a thread
    # is dispatched, not each time a call returns.
    init = f"""{"".join(start(1) for _ in range(harts))}
        li    a0, SYS_YIELD
        sys
        {DONE}"""
    result = run(init, GETPID_LOOP, harts=harts, max_steps=600_000)
    assert result.exit_code is None  # the children keep the machine alive
    assert result.code_of(0) == 0


def test_processes_share_virtual_addresses_but_not_memory():
    # Both use virtual address V_USER + 3000; program 1 writes 42 there and
    # exits, then program 2 reads the same address.
    writer = f"""
        li    t0, V_USER + 3000
        li    t1, 42
        sw    t1, 0(t0)
        lw    t2, 0(t0)
        {exit_with("t2")}
    """
    reader = f"""
        li    a0, SYS_YIELD
        sys
        li    t0, V_USER + 3000
        lw    t2, 0(t0)
        {exit_with("t2")}
    """
    result = run(SPAWN_BOTH, writer, reader)
    assert (result.code_of(1), result.code_of(2)) == (42, 0)


def test_a_faulting_process_is_ended_and_the_others_carry_on():
    poke = "li t0, V_CONSOLE\n        lw t1, 0(t0)\n        " + DONE
    result = run(SPAWN_BOTH, poke, DONE)
    assert result.exit_code == 0
    m = re.search(
        r"process 1 faulted, cause (-?\d+) at address (-?\d+)", result.console
    )
    assert m, result.console
    assert int(m.group(1)) == LOAD_PAGE_FAULT  # a kernel page, from ring -1
    assert int(m.group(2)) == -4 * 19683
    assert result.code_of(2) == 0


def test_every_exception_reaches_the_kernel_not_the_firmware():
    result = run(SPAWN_BOTH, "brk", DONE)
    assert result.exit_code == 0  # the firmware would power off with cause 5
    assert f"cause {BREAKPOINT} " in result.console


def test_waiting_forever_is_reported_as_deadlock():
    recv = "li a0, SYS_RECV\n        sys\n        " + DONE
    result = run(SPAWN_BOTH, recv, recv)
    assert result.exit_code == 1
    assert "deadlock" in result.console


def test_a_call_taken_and_never_answered_is_a_deadlock():
    # The server sleeps in receive, which waits for nothing by itself, so
    # only its caller, whose call it took, says that something is stuck.
    call = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    a1, a0
        li    a0, SYS_CALL
        sys
"""
    server = """
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""
    result = run(call + DONE, server)
    assert result.exit_code == 1, result.console
    assert "deadlock" in result.console


def test_a_call_nobody_takes_is_a_deadlock():
    # Init waits for the child, which calls init: a parent in wait is not
    # itself counted as stuck, the child in its call is.
    init = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    a1, a0
        li    a0, SYS_WAIT
        sys
"""
    child = """
        li    a0, SYS_CALL
        li    a1, 0
        sys
"""
    result = run(init + DONE, child + DONE)
    assert result.exit_code == 1, result.console
    assert "deadlock" in result.console


def test_a_stopped_process_nobody_will_continue_is_a_deadlock():
    # Its parent then sleeps in receive, which waits for nothing by itself.
    init = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    a1, a0
        li    a0, SYS_KILL
        li    a2, FOR_SELF
        li    a3, SIGSTOP
        sys
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""
    result = run(init, "1:      j     1b")
    assert result.exit_code == 1, result.console
    assert "deadlock" in result.console


def test_a_message_reaches_a_process_already_waiting():
    sender = f"""
        li    a0, SYS_YIELD          # let the receiver block first
        sys
        {send_to_2(77)}
        {exit_with("a0")}
    """
    receiver = f"li a0, SYS_RECV\n        sys\n        {exit_with('a1')}"
    result = run(SPAWN_BOTH, sender, receiver)
    assert (result.code_of(1), result.code_of(2)) == (0, 77)


# recv's status is in a0 and the word in a1, as wait's: a word can be any
# value, E_INTR's too. The receiver exits with a0 * 100,000 + a1.
RECV_AND_EXIT = """
        li    a0, SYS_RECV
        sys
        li    t0, 100000
        mul   a0, a0, t0
        add   a1, a0, a1
        li    a0, SYS_EXIT
        sys"""


def until_state(pid: int, info: str, test: str) -> str:
    """Yield until process pid's state passes `test` (a branch on t0 that
    leaves the loop), or it is gone; info is a PROCINFO buffer's label."""
    return f"""
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        li    a1, {pid}
        la    a2, {info}
        sys
        bnez  a0, 2f                   # gone
        lw    t0, {info} + PI_STATE
        {test}
        j     1b
2:"""


@pytest.mark.parametrize("path", ["waiting", "mailbox"])
def test_recv_gives_any_word_in_a1_and_its_status_in_a0(path):
    # A sent -28, E_INTR's value, is a word like any other: recv returns
    # 0 in a0 and -28 in a1, whether the receiver waits in recv when it
    # comes (send hands it over) or takes it from its mailbox later.
    if path == "waiting":
        sender = f"""
        .gp   USER_GP
        {until_state(2, "s_info", "li t1, ST_RECV\n        beq t0, t1, 2f")}
        {send_to_2("E_INTR")}
        {exit_with("a0")}
        .align 1
s_info: .words PROCINFO / 3"""
        receiver = RECV_AND_EXIT
    else:
        sender = f"""
        {send_to_2("E_INTR")}
        {exit_with("a0")}"""
        receiver = f"""
        .gp   USER_GP
        {until_state(1, "r_info", "li t1, ST_ZOMBIE\n        beq t0, t1, 2f")}
        {RECV_AND_EXIT}
        .align 1
r_info: .words PROCINFO / 3"""
    result = run(SPAWN_BOTH, sender, receiver)
    assert (result.code_of(1), result.code_of(2)) == (0, -28), result.console


def test_a_full_mailbox_is_reported():
    sender = f"""
        {send_to_2(1)}
        li    a0, SYS_SEND
        li    a1, 2
        li    a2, 2
        sys                      # the first is still unread
        {exit_with("a0")}
    """
    receiver = "1: li a0, SYS_YIELD\n        sys\n        j 1b"
    assert run(SPAWN_BOTH, sender, receiver, max_steps=400_000).code_of(1) == -1


def test_system_call_errors():
    bad_pid = "li a0, SYS_SEND\n        li a1, 5\n        sys\n        " + exit_with(
        "a0"
    )
    unknown = "li a0, 99\n        sys\n        " + exit_with("a0")
    result = run(SPAWN_BOTH, bad_pid, unknown)
    assert (result.code_of(1), result.code_of(2)) == (-2, -1)


def test_getpid():
    getpid = "li a0, SYS_GETPID\n        sys\n        " + exit_with("a0")
    result = run(SPAWN_BOTH, getpid, getpid)
    assert (result.code_of(1), result.code_of(2)) == (1, 2)


def test_puts_prints_whole_strings_and_refuses_kernel_addresses():
    hello = """
        la    a1, msg
        li    a0, SYS_PUTS
        sys
        mv    a1, a0
        li    a0, SYS_EXIT
        sys
msg:    .string "hello from user space\\n"
    """
    snoop = f"""
        li    a1, V_CONSOLE + 3      # not in this process's page
        li    a0, SYS_PUTS
        sys
        {exit_with("a0")}
    """
    result = run(SPAWN_BOTH, hello, snoop)
    assert "hello from user space\n" in result.console
    assert (result.code_of(1), result.code_of(2)) == (0, -2)


def test_layout_matches_the_register_numbering():
    # The process record stores register r at 3 * (r + 13); the kernel's
    # named offsets must agree with detrytus's register numbers.
    symbols = build(DONE).symbols
    for name, register in (("PCB_A0", "a0"), ("PCB_A1", "a1"), ("PCB_A2", "a2")):
        assert symbols[name] == 3 * (REGISTERS[register] + 13)
    assert symbols["PCB_PC"] == 3 * 27  # the first slot after the registers
    assert symbols["PCB_SIZE"] % 3 == 0


def test_labels_are_the_addresses_code_runs_at():
    image = build(DONE)
    k = image.symbols
    # The kernel loads into physical page P_KCODE but runs KOFF lower.
    assert image.labels["kentry"] < 0
    assert image.labels["kentry"] == k["P_KCODE"] * k["PAGE"] - 9840 - k["KOFF"]
    load = image.labels["kentry"] + k["KOFF"]
    assert load in image.trytes  # the code itself sits at the load address
    assert image.labels["procs_at"] % 3 == 0  # .word: word-aligned


def test_the_kernel_alone_says_how_to_build_it():
    # include/kernel.s has no NPROG and no programs: assembled on its
    # own, the first error should point at a file to run instead.
    done = detrytus("asm", "include/kernel.s")
    assert done.returncode != 0
    assert "include/kernel.s is not run on its own" in done.stderr
    assert "such as demo.s or shell.s" in done.stderr


def test_the_coprocessors_page_is_no_processs():
    # Floats are the machine's own instructions (trynum::Float): nothing
    # maps the binary coprocessor (detrytus platform.md, page -15), so a
    # load from it is a page fault like any unmapped page's.
    poke = "li t0, -15 * 19683\n        lw t1, 0(t0)\n        " + DONE
    result = run(SPAWN_BOTH, poke, DONE)
    m = re.search(
        r"process 1 faulted, cause (-?\d+) at address (-?\d+)", result.console
    )
    assert m, result.console
    assert (int(m.group(1)), int(m.group(2))) == (LOAD_PAGE_FAULT, -15 * 19683)
    assert result.code_of(2) == 0


# Every register but r0, in the order the record keeps them (register r at
# 3 * (r + 13)): ktrap saves them all and resume restores them all.
SAVED = [
    *("sp", "ra", "tp", "gp", "s8", "s7", "s6", "s5", "s4", "s3", "s2", "s1", "s0"),
    *("a0", "a1", "a2", "a3", "a4", "a5", "t0", "t1", "t2", "t3", "t4", "t5", "t6"),
]


def keeper(seed: int) -> str:
    """A program that fills every register with a value of its own, makes
    a system call and checks them all but a0 (the call's result, so the
    scratch register here), fills them again, counts t6 down to 0 over a
    few slices and checks them all, t6 first (0 exactly: lost, it would
    come back as another value), then the rest with t6 as scratch. It
    exits 0, or k + 1 for the first check k that found a register changed."""
    values = {r: seed * 10_000 + 37 * i + 1 for i, r in enumerate(SAVED)}
    fill = "\n".join(f"        li    {r}, {v}" for r, v in values.items())
    fails: list[str] = []

    def check(r: str, v: int, scratch: str) -> str:
        k = len(fails)
        fails.append(f"8{k}:     li    a1, {k + 1}\n        {EXIT}")
        return f"        li    {scratch}, {v}\n        bne   {r}, {scratch}, 8{k}f"

    first = [check(r, v, "a0") for r, v in values.items() if r != "a0"]
    fails.append(f"8{len(fails)}:     li    a1, {len(fails) + 1}\n        {EXIT}")
    t6_done = f"        bnez  t6, 8{len(fails) - 1}f"
    second = [check(r, v, "t6") for r, v in values.items() if r != "t6"]
    return f"""
{fill}
        li    a0, SYS_YIELD
        sys
{chr(10).join(first)}
{fill}
        li    t6, 60000                # three steps a lap: some slices
1:      addi  t6, t6, -1
        blt   zero, t6, 1b
{t6_done}
{chr(10).join(second)}
        li    a1, 0
        {EXIT}
{chr(10).join(fails)}
"""


def test_every_register_survives_a_system_call_and_a_preemption():
    # Two such programs on one hart: each one's slices end in the other's,
    # whose values would show if any register were not saved and restored.
    result = run(SPAWN_BOTH, keeper(1), keeper(2), max_steps=2_000_000)
    assert result.ticks() > 2  # they were preempted, not just yielding
    assert result.code_of(1) == 0
    assert result.code_of(2) == 0


def _filler(trytes: int) -> str:
    """A program that exits 7, then has `trytes` zeros at V_USER + 9839, where
    .org V_USER + 9840 puts the word centred there (a word at a spans
    a - 1 to a + 1, and .org wants a multiple of 3). 3 trytes end it at
    V_USER + 9841, the last tryte of the page."""
    return f"""
        li    a1, 7
        {EXIT}
        .org  V_USER + 9840
        .zero {trytes}
"""


def test_a_test_program_that_outgrows_its_page_is_refused_at_assembly():
    # One tryte past the page's last: the build fails, rather than the tail
    # landing on the next image's IMAGE_PAGES word.
    for n in range(3):
        programs = [DONE, DONE, DONE]
        programs[n] = _filler(4)
        with pytest.raises(AssertionError, match=f"test program {n} outgrows"):
            build(*programs)


def test_a_test_program_that_fills_its_page_exactly_assembles_and_runs():
    result = run(_filler(3))
    assert result.exit_code == 0
    assert (0, 7) in result.exits()


def _grown(top: str, program: str, label: str) -> str:
    """top (shell.s or demo.s) with the program file's text in place of its
    .include, and 9,900 zeros before the label that ends it. The text's own
    includes, from beside it, are named from the repository's root."""
    text = (ROOT / program).read_text()
    beside = Path(program).parent
    text = re.sub(r'\.include "(?!/)', f'.include "{beside}/', text)
    marker = f"\n{label}:\n"
    assert marker in text, f"{program} has no {label}"
    text = text.replace(marker, f"\n        .zero 9900\n{label}:\n")
    source = (ROOT / top).read_text()
    include = f'.include "{program}"'
    assert include in source, f"{top} does not include {program}"
    return source.replace(include, text)


@pytest.mark.parametrize(
    "top, program, label, name",
    [
        ("shell.s", "servers/init/init.s", "init_end", "init"),
        ("shell.s", "examples/ping.s", "ping_end", "ping"),
        ("shell.s", "examples/pong.s", "pong_end", "pong"),
        ("shell.s", "examples/pingpong.s", "pingpong_end", "pingpong"),
        ("demo.s", "examples/ping.s", "ping_end", "ping"),
        ("demo.s", "examples/pong.s", "pong_end", "pong"),
        ("demo.s", "examples/demo-init.s", "dinit_end", "demo init"),
    ],
)
def test_a_rom_program_that_outgrows_its_page_fails_to_assemble(
    top, program, label, name
):
    with pytest.raises(AssertionError, match=f"{name}'s image outgrew its page"):
        _assemble(["-"], stdin=_grown(top, program, label))


def kernel_padded(pad: int, end: str = "kcode_end") -> Path:
    """include/kernel.s with `pad` trytes of nothing before the label
    `end`: at the end of the kernel's code (kcode_end) or of its data
    (kdata_end). A copy in the run's work directory, its includes
    naming the repository's files."""
    work = Path(tempfile.mkdtemp(dir=_WORK))
    text = (ROOT / "include" / "kernel.s").read_text()
    assert text.count(f"{end}:") == 1, "include/kernel.s has changed"
    text = re.sub(
        r'\.include "([^"]+)"',
        lambda m: f'.include "{(ROOT / "include" / m.group(1)).resolve()}"',
        text,
    )
    text = text.replace(f"{end}:", f"        .zero {pad}\n{end}:")
    padded = work / "kernel.s"
    padded.write_text(text)
    return padded


def test_kernel_code_that_outgrows_its_pages_says_so():
    # The kernel's code may grow to the tryte before the firmware: a pad
    # of exactly what is left builds, one tryte more fails naming
    # NKCODE, not with the "assembled twice" its code would give landing
    # on the firmware.
    image = build(DONE)
    k = image.symbols
    free = k["FW_BOOT"] - 1 - k["KOFF"] - image.labels["kcode_end"]
    assert free >= 0
    build(DONE, kernel=str(kernel_padded(free)))
    with pytest.raises(AssertionError, match="raise NKCODE"):
        build(DONE, kernel=str(kernel_padded(free + 1)))


def test_kernel_data_that_outgrows_its_page_says_so():
    # The kernel's data may grow to the end of its page (kdata_top): a
    # pad of exactly what is left builds, one tryte more fails naming the
    # process table, and so does a pad of a page, which would otherwise
    # land on the kernel's code and say only "assembled twice".
    image = build(DONE)
    k = image.symbols
    free = k["kdata_top"] - image.labels["kdata_end"]
    assert free >= 0
    build(DONE, kernel=str(kernel_padded(free, "kdata_end")))
    for pad in (free + 1, k["PAGE"]):
        with pytest.raises(AssertionError, match="shrink the process table"):
            build(DONE, kernel=str(kernel_padded(pad, "kdata_end")))


def test_make_kernel_reports_the_room_the_asserts_allow():
    # tools/room.py, which make kernel runs: the code it calls spare is
    # what a pad can take before include/kernel.s's assert, so a pad of
    # all of it leaves none, and the data's likewise.
    image = build(DONE)
    k = image.symbols
    free = k["FW_BOOT"] - 1 - k["KOFF"] - image.labels["kcode_end"]
    data = k["kdata_top"] - image.labels["kdata_end"]
    report = room.room(image.path.read_bytes())
    assert report.endswith(f" {free:,} spare; data: {data:,} spare")
    full = build(DONE, kernel=str(kernel_padded(free)))
    assert " 0 spare; data: " in room.room(full.path.read_bytes())
    full = build(DONE, kernel=str(kernel_padded(data, "kdata_end")))
    assert room.room(full.path.read_bytes()).endswith("; data: 0 spare")


RUST = '.include "../kernel/trykern.s"'


def kernel_rust_at_the_top(pad: int) -> Path:
    """include/kernel.s with `pad` trytes of nothing before the Rust part,
    so that its code ends where the kernel's last code page does."""
    work = Path(tempfile.mkdtemp(dir=_WORK))
    text = (ROOT / "include" / "kernel.s").read_text()
    assert text.count(RUST) == 1, "include/kernel.s has changed"
    text = text.replace(
        RUST,
        f"        .section kernel\n        .zero {pad}\n"
        f"        .section kdata\n        {RUST}",
    )
    text = re.sub(
        r'\.include "([^"]+)"',
        lambda m: f'.include "{(ROOT / "include" / m.group(1)).resolve()}"',
        text,
    )
    padded = work / "kernel.s"
    padded.write_text(text)
    return padded


def test_the_kernel_runs_with_its_code_at_the_top_of_its_pages():
    # Today's code fills about half of the NKCODE pages, so the leaf
    # table's last code entries map nothing that runs. Pushed up against
    # the firmware, the Rust part runs from those pages: a wrong physical
    # page or a missing X bit there faults or runs garbage.
    image = build(DONE)
    k = image.symbols
    free = k["FW_BOOT"] - 1 - k["KOFF"] - image.labels["kcode_end"]
    # Less a margin: across the pad, calls between the assembly and the
    # Rust part take their longer forms, so the code grows as it moves.
    top = build(SPAWN_BOTH, kernel=str(kernel_rust_at_the_top(free - 2187)))
    last_page = (k["FW_BOOT"] - k["KOFF"] + 9841) // k["PAGE"]
    assert (top.labels["kcode_end"] + 9841) // k["PAGE"] == last_page
    result = run_image(top)
    assert result.exit_code == 0, result.console
    assert sorted(p for p, _ in result.exits()) == [0, 1, 2]


BOOT_PAGES = "        call  k$page_init              # the free pages (pages.tst)"


@pytest.mark.parametrize(
    "extra, says",
    [
        ("call  klock_take", "took a lock out of order"),
        (
            "call  klock_give\n        call  klock_give",
            "gave a lock it does not hold",
        ),
    ],
)
def test_misusing_the_kernel_lock_panics(extra, says):
    # The lock word says which hart holds it (kernel/lock.s), so boot taking
    # it a second time, or giving it when it is free, is a panic that says
    # which, not a hart sleeping forever or two harts in the kernel.
    kernel = kernel_with("entry.s", BOOT_PAGES, f"        {extra}\n{BOOT_PAGES}")
    r = run_image(build(DONE, kernel=str(kernel)), max_steps=2_000_000)
    assert r.exit_code == 99, r.console
    assert f"trylobite: panic, a hart {says}\n" in r.console, r.console
    assert "starting init" not in r.console, r.console


def lock_calls(op: str, locks: list[tuple[str, str]]) -> str:
    """Assembly that runs ltake or lgive on each (lock word, rank) in turn."""
    return "".join(
        f"        la    t0, {word}\n        li    t1, {rank}\n        call  {op}\n"
        for word, rank in locks
    )


@pytest.mark.parametrize(
    "first, second",
    [
        (("con_lk", "LOCK_C"), ("pages_lk", "LOCK_PAGES")),  # C is the last
        (("pages_lk", "LOCK_PAGES"), ("clock_lk", "LOCK_PAGES")),  # one rank, twice
        (("clock_lk", "LOCK_CLOCK"), ("clock_lk", "LOCK_CLOCK")),  # the same
        (("names_lk", "LOCK_NAMES"), ("proc_lk", "LOCK_PROC")),  # PROC first
        (("dev_lk", "LOCK_DEV"), ("names_lk", "LOCK_NAMES")),  # NAMES first
        (("sched_lk", "LOCK_SCHED"), ("dev_lk", "LOCK_DEV")),  # DEV before SCHED
        # A D is a word in a record, which boot has not made: a free word
        # stands in, at D's rank.
        (("sched_lk", "LOCK_D"), ("dev_lk", "LOCK_DEV")),  # DEV before D
        (("sched_lk", "LOCK_F"), ("dev_lk", "LOCK_D")),  # D before F
    ],
)
@pytest.mark.skipif(not CHECKED, reason="the order check is in builds with checks")
def test_a_lock_taken_out_of_order_panics(first, second):
    # Boot holds K, the first lock. A hart may take a lock only while it
    # holds none of the same rank or a later one (kernel/lock.s): the
    # design's only check against deadlock, so out of order is a panic,
    # not a hart that may one day wait forever.
    # Both given back at once: a take that got through would leave boot to
    # run on, not to panic later where it takes one of them again.
    takes = lock_calls("ltake", [first, second]) + lock_calls("lgive", [second, first])
    kernel = kernel_with("entry.s", BOOT_PAGES, f"{takes}{BOOT_PAGES}")
    r = run_image(build(DONE, kernel=str(kernel)), max_steps=2_000_000)
    assert r.exit_code == 99, r.console
    assert "trylobite: panic, a hart took a lock out of order\n" in r.console, r.console
    assert "starting init" not in r.console, r.console


def test_locks_taken_in_order_may_be_given_in_any():
    # PROC, NAMES, DEV, D, F, PAGES, C is in order (D and F on free words, as above);
    # giving them first to last must leave the hart holding only the later
    # ones each time, and nothing at the end, or boot's own PAGES
    # (pages.tst) would panic.
    locks = [("proc_lk", "LOCK_PROC"), ("names_lk", "LOCK_NAMES")]
    locks += [("dev_lk", "LOCK_DEV"), ("sched_lk", "LOCK_D")]
    locks += [("clock_lk", "LOCK_F"), ("pages_lk", "LOCK_PAGES"), ("con_lk", "LOCK_C")]
    steps = lock_calls("ltake", locks) + lock_calls("lgive", locks)
    kernel = kernel_with("entry.s", BOOT_PAGES, f"{steps}{BOOT_PAGES}")
    r = run_image(build(DONE, kernel=str(kernel)), max_steps=20_000_000)
    assert r.exit_code == 0, r.console
    assert "trylobite: starting init\n" in r.console, r.console


PROC_SIGNALS = r"PCB_SIG(?:PEND|MASK|CATCH|IGN|ENTRY)\b"


def test_only_signal_tst_writes_the_signal_fields_proc_owns():
    # Its writers assert PROC (signal.tst); a write from another module
    # would have no such assert, so none may appear (design 3.3).
    kernel = Path(__file__).parent.parent / "tryst" / "kernel"
    writes = {}
    for path in sorted(kernel.glob("*.tst")):
        text = re.sub(r"//.*", "", path.read_text())
        n = len(re.findall(rf"\.set\(\s*{PROC_SIGNALS}", text))
        if n:
            writes[path.name] = n
    assert list(writes) == ["signal.tst"]
    assert writes["signal.tst"] >= 7  # all of them seen, not a broken pattern


# Each pattern, and how many times sched.tst has it at least: each is seen,
# so none is a pattern that no longer matches. The ring's and the list's
# addresses count whatever is done with them, as a store may go through a copy.
SCHED_WRITES = {
    r"\.set\(\s*PCB_QUEUED\b": 3,
    r"\.set\(\s*PCB_LISTED\b": 3,
    r"kdata::set_nrun\(": 3,
    r"kdata::set_run_head\(": 1,
    r"kdata::set_nsleep\(": 4,
    r"kdata::set_sleepers\(": 3,
    r"kdata::set_next_wake\(": 2,
    r"kdata::run_at\(\)": 3,
    r"kdata::sleep_at\(\)": 4,
}


def test_only_sched_tst_writes_the_run_queue_and_sleepers_list():
    # SCHED's (design 3.3): sched.tst writes them under its take, or in a
    # function that asserts it. Only the Tryst is read: kernel/*.s writes
    # none of them today, by a grep, not this test.
    kernel = Path(__file__).parent.parent / "tryst" / "kernel"
    seen = {}
    for path in sorted(kernel.glob("*.tst")):
        text = re.sub(r"//.*", "", path.read_text())
        for pattern in SCHED_WRITES:
            n = len(re.findall(pattern, text))
            if n:
                seen[path.name, pattern] = n
    assert {name for name, _ in seen} == {"sched.tst"}
    for pattern, least in SCHED_WRITES.items():
        assert seen.get(("sched.tst", pattern), 0) >= least, pattern
    # Nor round kdata's accessors, straight to the words: only kdata.tst
    # names them.
    raw = r"globals::(?:nrun|run_head|nsleep|sleepers|next_wakeh?|run_at|sleep_at)\b"
    named = {
        path.name
        for path in kernel.glob("*.tst")
        if re.search(raw, re.sub(r"//.*", "", path.read_text()))
    }
    assert named == {"kdata.tst"}


def asm(*lines: str) -> str:
    """Kernel assembly, one instruction a line, indented as the kernel's."""
    return "".join(f"        {line}\n" for line in lines)


def p_calls(op: str, words: list[str]) -> str:
    """Assembly that runs ptake or pgive on each lock word in turn."""
    return "".join(asm(f"la    t0, {w}", f"call  {op}") for w in words)


def p_try(word: str, says: str) -> str:
    """Assembly that runs ptry on a lock word, and panics unless a0 is `says`
    (1 or 0) with lock_not_ours, a message no order check gives."""
    branch = "beqz" if says == "1" else "bnez"
    return asm(f"la    a0, {word}", "call  ptry", f"{branch}  a0, lock_not_ours")


def boots_with(steps: str, max_steps: int = 20_000_000):
    """The run of a kernel whose boot runs `steps` before its free pages."""
    kernel = kernel_with("entry.s", BOOT_PAGES, f"{steps}{BOOT_PAGES}")
    return run_image(build(DONE, kernel=str(kernel)), max_steps=max_steps)


# Five words free while boot runs, in rising address order (kernel/data.s):
# Ps for these tests, as ptake takes any word (kernel/lock.s).
FIVE = ["copy_hold", "sched_lk", "pages_lk", "clock_lk", "con_lk"]
# Another hart's mark (kernel/lock.s): the word as hart tp + 1 holding it.
HELD_ELSEWHERE = asm(
    "addi  t1, tp, HART_MAX + 2", "la    t0, pages_lk", "sw    t1, 0(t0)"
)


@pytest.mark.parametrize(
    "steps",
    [
        # Lowest first, four at most, then a later rank (design section 6).
        p_calls("ptake", FIVE[:4])
        + lock_calls("ltake", [("con_lk", "LOCK_C")])
        + lock_calls("lgive", [("con_lk", "LOCK_C")])
        + p_calls("pgive", FIVE[:4]),
        # A try does not wait, so it may go below the last taken.
        p_calls("ptake", ["clock_lk"])
        + p_try("pages_lk", "1")
        + p_calls("pgive", ["pages_lk", "clock_lk"]),
        # Holding none, a take or a try may go anywhere, below one given.
        p_calls("ptake", ["con_lk"])
        + p_calls("pgive", ["con_lk"])
        + p_calls("ptake", ["pages_lk"])
        + p_calls("pgive", ["pages_lk"])
        + p_calls("ptake", ["con_lk"])
        + p_calls("pgive", ["con_lk"])
        + p_try("pages_lk", "1")
        + p_calls("ptake", ["clock_lk"])
        + p_calls("pgive", ["clock_lk", "pages_lk"]),
        # Held by another hart: a try says so and leaves it.
        HELD_ELSEWHERE
        + p_try("pages_lk", "0")
        + asm("la    t0, pages_lk", "sw    zero, 0(t0)"),
    ],
    ids=["rising", "try-below", "none-held", "try-held"],
)
def test_ps_may_be_held_together_lowest_first(steps):
    # A path that needs several records' locks takes them lowest number
    # first; receive tries one out of order, as a try never waits.
    r = boots_with(steps)
    assert r.exit_code == 0, r.console
    assert "trylobite: starting init\n" in r.console, r.console


@pytest.mark.parametrize(
    "steps",
    [
        p_calls("ptake", ["clock_lk", "pages_lk"])
        + p_calls("pgive", ["pages_lk", "clock_lk"]),
        p_calls("ptake", FIVE) + p_calls("pgive", FIVE),
        lock_calls("ltake", [("sched_lk", "LOCK_SCHED")])
        + p_calls("ptake", ["pages_lk"])
        + p_calls("pgive", ["pages_lk"])
        + lock_calls("lgive", [("sched_lk", "LOCK_SCHED")]),
        p_calls("ptake", FIVE[:4]) + p_try("con_lk", "1") + p_calls("pgive", FIVE),
        # A try counts as taken: after it, a take must go above it.
        p_calls("ptake", ["sched_lk"])
        + p_try("clock_lk", "1")
        + p_calls("ptake", ["pages_lk"])
        + p_calls("pgive", ["pages_lk", "clock_lk", "sched_lk"]),
        # A try below the last taken leaves that one the highest held.
        p_calls("ptake", ["con_lk"])
        + p_try("pages_lk", "1")
        + p_calls("ptake", ["clock_lk"])
        + p_calls("pgive", ["clock_lk", "pages_lk", "con_lk"]),
        # A try counts toward the four.
        p_calls("ptake", FIVE[:3])
        + p_try("clock_lk", "1")
        + p_calls("ptake", ["con_lk"])
        + p_calls("pgive", FIVE),
        # A try that finds the lock held changes nothing it counts.
        p_calls("ptake", ["con_lk"])
        + HELD_ELSEWHERE
        + p_try("pages_lk", "0")
        + asm("la    t0, pages_lk", "sw    zero, 0(t0)")
        + p_calls("ptake", ["clock_lk"])
        + p_calls("pgive", ["clock_lk", "con_lk"]),
    ],
    ids=[
        "falling",
        "five",
        "after-a-later-rank",
        "five-by-try",
        "below-a-try",
        "between-after-a-try-below",
        "five-try-fourth",
        "below-after-a-failed-try",
    ],
)
@pytest.mark.skipif(not CHECKED, reason="the order check is in builds with checks")
def test_a_p_taken_out_of_order_panics(steps):
    # Each gives back what it took, so a take that got through leaves boot
    # to run on, not to panic later where it takes the same word itself.
    r = boots_with(steps, max_steps=2_000_000)
    assert r.exit_code == 99, r.console
    assert "trylobite: panic, a hart took a lock out of order\n" in r.console, r.console
    assert "starting init" not in r.console, r.console


@pytest.mark.parametrize(
    "steps",
    [
        p_calls("ptake", ["pages_lk", "pages_lk"]),
        p_calls("ptake", ["pages_lk"]) + p_try("pages_lk", "1"),
    ],
    ids=["take", "try"],
)
def test_a_p_taken_twice_panics_in_any_build(steps):
    # Its own already: a take would wait forever, and a try would say it
    # holds it twice.
    r = boots_with(steps, max_steps=2_000_000)
    assert r.exit_code == 99, r.console
    assert "trylobite: panic, a hart took a lock out of order\n" in r.console, r.console


@pytest.mark.parametrize(
    "steps",
    [
        p_calls("ptake", ["pages_lk"]),
        lock_calls("ltake", [("sched_lk", "LOCK_SCHED")]),
    ],
    ids=["a-p", "sched"],
)
@pytest.mark.skipif(not CHECKED, reason="the check is in builds with checks")
def test_k_given_while_another_lock_is_held_panics(steps):
    # A hart gives K to run a process or to idle (kernel/lock.s,
    # klock_give): a lock it kept would be held by a hart in neither, and
    # the next to take it would wait for ever, so a build with checks
    # panics at the give, where the leak is.
    r = boots_with(steps + asm("call  klock_give"), max_steps=2_000_000)
    assert r.exit_code == 99, r.console
    assert (
        "trylobite: panic, a hart gave the kernel lock while it held another\n"
        in r.console
    ), r.console


READ_OWN = asm("li    a0, HART_MAX", "call  seq_begin")
# The windows take this hart's entry in the hart tables in t5 (kernel/lock.s).
ENTRY = asm("addi  t5, tp, HART_MAX", "shi   t5, t5, 1")
WINDOW_MISUSES = {
    "nested": ENTRY + asm("call  hopen", "call  hopen"),
    "closed unopened": ENTRY + asm("call  hclose"),
    "read from inside": ENTRY + asm("call  hopen") + READ_OWN,
}


@pytest.mark.parametrize("steps", WINDOW_MISUSES.values(), ids=WINDOW_MISUSES.keys())
@pytest.mark.skipif(not CHECKED, reason="the window checks are in builds with checks")
def test_a_counters_window_misused_panics(steps):
    # H[h] is a sequence count (kernel/lock.s): a window opened twice, closed
    # unopened, or read by its own hart from inside, where it would spin
    # forever, is a kernel bug, and a build with checks says so.
    kernel = kernel_with("entry.s", BOOT_PAGES, f"{steps}{BOOT_PAGES}")
    r = run_image(build(DONE, kernel=str(kernel)), max_steps=2_000_000)
    assert r.exit_code == 99, r.console
    assert "trylobite: panic, a hart misused a counters window\n" in r.console, (
        r.console
    )


@pytest.mark.parametrize(
    "name, past",
    [(n, f"{n}_f") for n in ["ltake", "lgive", "hopen", "hclose", "lfold"]]
    + [("ptake", "ltake_f"), ("pgive", "lgive_f"), ("klock_give", "klock_give_f")],
)
def test_a_checked_routines_name_is_the_entry_its_build_wants(name, past):
    # kernel/checks.s: with checks a call reaches the entry that checks,
    # without them the one past the checks, which is what makes them free
    # there. A swapped choice would be correct, only slower, so nothing
    # else would see it (the review of 9321de8).
    image = build(DONE)
    assert image.labels[f"{name}_c"] != image.labels[past], name  # it checks
    entry = f"{name}_c" if CHECKED else past
    assert image.symbols[name] == image.labels[entry], name


# The largest word less one: closed (low trit 0), two windows from the wrap.
NEAR_WRAP = (3**27 - 1) // 2 - 1
SEED_NEAR_WRAP = asm(
    f"li    t0, {NEAR_WRAP}",
    "addi  t2, tp, HART_MAX",
    "shi   t2, t2, 1",
    "la    t1, hart_seq",
    "add   t1, t1, t2",
    "sw    t0, 0(t1)",
)


@pytest.mark.skipif(not CHECKED, reason="the window checks are in builds with checks")
def test_a_counters_window_count_survives_the_words_wrap():
    # Every window changes the count, so it wraps in time: the class that
    # says closed or open has to be the same on both sides of the wrap, or
    # a reader waits forever on a closed window (the review of a98b1a4).
    steps = SEED_NEAR_WRAP
    kernel = kernel_with("entry.s", BOOT_PAGES, f"{steps}{BOOT_PAGES}")
    r = run_image(build(DONE, kernel=str(kernel)), max_steps=20_000_000)
    assert r.exit_code == 0, r.console
    assert "trylobite: starting init\n" in r.console, r.console


def test_a_reader_passes_a_closed_count_past_the_words_wrap():
    # A window from NEAR_WRAP wraps the count to 1 - M, closed and negative:
    # a reader that tested a sign, not the low trit, would spin forever.
    steps = SEED_NEAR_WRAP + ENTRY + asm("call  hopen", "call  hclose") + READ_OWN
    kernel = kernel_with("entry.s", BOOT_PAGES, f"{steps}{BOOT_PAGES}")
    r = run_image(build(DONE, kernel=str(kernel)), max_steps=20_000_000)
    assert r.exit_code == 0, r.console
    assert "trylobite: starting init\n" in r.console, r.console


def test_a_counters_window_opened_and_closed_lets_a_reader_through():
    # Boot's own hart opens and closes its window, then reads its count, as
    # hartinfo would from another hart: closed, the read does not wait.
    steps = ENTRY + asm("call  hopen", "call  hclose") + READ_OWN
    kernel = kernel_with("entry.s", BOOT_PAGES, f"{steps}{BOOT_PAGES}")
    r = run_image(build(DONE, kernel=str(kernel)), max_steps=20_000_000)
    assert r.exit_code == 0, r.console
    assert "trylobite: starting init\n" in r.console, r.console


@pytest.mark.parametrize("harts", [1], indirect=True)  # no other line between
def test_a_line_without_a_newline_is_in_the_log_once_its_call_returns():
    # Each hart gathers a line before C puts it on the console and in the
    # log (kernel/console.s): a prompt has no newline, so the end of the
    # call's pass has to put it out, or it waits for another line.
    logs = f"""
        li    a0, SYS_LOG
        li    a1, 0
        li    a2, 0
        li    a3, 999999999          # past the end: a1 says where it is
        sys
        mv    s1, a1
        la    a1, msg
        li    a0, SYS_PUTS
        sys
        la    a1, buf
        li    a2, 100
        mv    a3, s1
        li    a0, SYS_LOG
        sys
        {exit_with("a0")}
msg:    .string "prompt"
buf:    .zero 300
    """
    result = run(SPAWN_BOTH, logs)
    assert result.code_of(1) == len("prompt"), result.console
    assert "prompt" in result.console


def test_a_line_longer_than_a_harts_line_prints_whole():
    # A hart's line holds CON_LINE trytes; a longer one goes out as it
    # fills, in order and nothing lost.
    long = "x" * 3000
    puts = f"""
        la    a1, msg
        li    a0, SYS_PUTS
        sys
        {exit_with("a0")}
msg:    .string "{long}\\n"
    """
    result = run(SPAWN_BOTH, puts)
    assert result.code_of(1) == 0, result.console
    assert f"{long}\n" in result.console
    # And with another hart printing all the while: its lines go out under
    # C too, between this one's pieces unless it waits for K as puts does
    # (C4a, putc: docs/superpowers/specs, the lock split).
    result = run(SPAWN_BOTH, puts, PUTC_LOOP)
    assert result.code_of(1) == 0, result.console
    assert result.console.count("y\n") >= 1000, result.console  # it printed
    assert f"{long}\n" in result.console, result.console
