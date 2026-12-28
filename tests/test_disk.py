"""The disk server (tryst/diskd, servers/diskd/diskd.s) and what the
kernel gives a driver (tryst/kernel/devices.tst): a disk call
moves one block between the disk and a page-sized buffer of the caller's,
usually a block window, which
SYS_WINDOW makes. The server drives the block device: its registers are
mapped into it, and its interrupts come to it as notices."""

import pytest

from tests.kernel import (
    CHECKED,
    EXIT,
    OPEN_DISK,
    disk_io,
    exit_with,
    new_disk,
    wait_for,
)
from tests.kernel import run as run_kernel
from tests.test_files import L, report, said
from tests.test_spawnw import disk_with, program, start_from
from tools.fs import program_file

MESSAGE = "kept on a ternary disk\n"


def run(init: str, *args, **kwargs):
    """A run with the disk server, process 1, started first, and init
    holding its descriptor as DISK_FD, which the children it spawns
    inherit."""
    return run_kernel(OPEN_DISK + init, *args, disk_server=True, **kwargs)


disk_call = disk_io


WINDOW = "li a0, SYS_WINDOW\n        li a1, 0\n        sys"

# Read block 3, copy MESSAGE into it, write it back.
WRITE = f"""
        {WINDOW}
        {disk_call("IO_READ", 3)}
        bnez  a0, 9f
        li    s1, V_BLOCK - 9841       # the window's first tryte
        la    t1, msg
1:      lt    t0, 0(t1)
        st    t0, 0(s1)
        addi  t1, t1, 1
        addi  s1, s1, 1
        bnez  t0, 1b
        {disk_call("IO_WRITE", 3)}
9:      {exit_with("a0")}
msg:    .string "{MESSAGE.strip()}\\n"
"""

# Read block 3 and print it from the window.
READ = f"""
        {WINDOW}
        {disk_call("IO_READ", 3)}
        bnez  a0, 9f
        li    a0, SYS_PUTS
        li    a1, V_BLOCK - 9841
        sys
9:      {exit_with("a0")}
"""


def test_a_block_written_in_one_run_is_read_in_the_next():
    # init waits for the server, which waits for the disk's interrupt:
    # not a deadlock, since the disk is armed.
    disk = (new_disk(), 4)
    first = run(WRITE, disk=disk)
    assert first.code_of(0) == 0, first.console
    second = run(READ, disk=disk)
    assert second.code_of(0) == 0
    assert MESSAGE in second.console
    assert disk[0].stat().st_size == 4 * 39366  # the block landed in place


def test_a_block_never_written_reads_as_zeros():
    result = run(
        f"""
        {WINDOW}
        li    t0, V_BLOCK              # something to overwrite
        li    t1, 5
        sw    t1, 9840(t0)
        {disk_call("IO_READ", 2)}
        li    t0, V_BLOCK
        lw    a1, 9840(t0)
        add   a1, a1, a0
        {EXIT}
""",
        disk=(new_disk(), 4),
    )
    assert result.code_of(0) == 0


def test_a_disk_call_says_what_is_wrong_with_it():
    program = report(
        WINDOW,
        disk_call("IO_READ", 4),  # past the end
        disk_call("IO_WRITE", -1),
        disk_call("IO_READ", 3),
        disk_call("IO_LSEEK", 3),  # no such operation
        disk_call("IO_LSEEK", -1),  # said before the block is
        disk_call("IO_READ", 3, "V_BLOCK + PAGE"),  # no window there
        disk_call("IO_WRITE", 3, "V_BLOCK + 9"),  # runs off the window
    )
    assert said(run(program, disk=(new_disk(), 4))) == [
        0,
        L["E_NOBLOCK"],
        L["E_NOBLOCK"],
        0,
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_FAULT"],
        L["E_FAULT"],
    ]
    no_disk = report(WINDOW, disk_call("IO_READ", 0))
    assert said(run(no_disk)) == [0, L["E_NOBLOCK"]]


def test_puts_reaches_the_window_only_once_there_is_one():
    program = report(
        "li a0, SYS_PUTS\n        li a1, V_BLOCK\n        sys",
        WINDOW,
        "li a0, SYS_PUTS\n        li a1, V_BLOCK\n        sys",  # an empty string
        "li a0, SYS_WINDOW\n        li a1, NWIN\n        sys",
    )
    assert said(run_kernel(program)) == [L["E_RANGE"], 0, 0, L["E_INVAL"]]


# Each writer puts its own number in the middle of its own block.
def writer(block: int, value: int) -> str:
    return f"""
        {WINDOW}
        li    t0, V_BLOCK
        li    t1, {value}
        sw    t1, 0(t0)
        {disk_call("IO_WRITE", block)}
        {exit_with("a0")}
"""


def test_two_processes_using_the_disk_at_once_each_get_their_block():
    # The second asks while the first's command is in flight, so the
    # server keeps its call until the disk is free; then init reads both
    # blocks back.
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s2, a0
        {wait_for("s1")}
        {wait_for("s2")}
        {WINDOW}
        {disk_call("IO_READ", 1)}
        li    t0, V_BLOCK
        lw    s3, 0(t0)
        {disk_call("IO_READ", 2)}
        li    t0, V_BLOCK
        lw    s4, 0(t0)
        li    t0, 100
        mul   s3, s3, t0
        add   a1, s3, s4
        {EXIT}
"""
    result = run(init, writer(1, 11), writer(2, 22), disk=(new_disk(), 4))
    assert (result.code_of(2), result.code_of(3)) == (0, 0)
    assert result.code_of(0) == 1122


def test_several_processes_waiting_for_the_disk_are_all_served():
    # Four copies of one program each write their own number to the
    # block of that number. Calls that come while one is in flight wait
    # in the server together, which counts them (queue.tst) and starts
    # each in turn; then init reads every block back and counts the
    # ones that hold their writer's number, 10 more for each writer that
    # did not end with 0.
    child = f"""
        li    a0, SYS_GETPID
        sys
        mv    s0, a0
        {WINDOW}
        li    t0, V_BLOCK
        sw    s0, 0(t0)
        {disk_call("IO_WRITE", "s0")}
        {exit_with("a0")}
"""
    spawns = "".join(
        f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s{k}, a0"""
        for k in range(1, 5)
    )
    checks = "".join(
        f"""
        {wait_for(f"s{k}")}
        li    t0, 10
        mul   a1, a1, t0
        add   s5, s5, a1
        {disk_call("IO_READ", f"s{k}")}
        li    t0, V_BLOCK
        lw    t0, 0(t0)
        bne   t0, s{k}, 1f
        addi  s5, s5, 1
1:"""
        for k in range(1, 5)
    )
    init = f"""
        {spawns}
        li    s5, 0
        {WINDOW}
        {checks}
        {exit_with("s5")}
"""
    result = run(init, child, disk=(new_disk(), 9))
    assert result.code_of(0) == 4, result.console


def disk_steps(rounds: int) -> int:
    """Steps of a run, at one hart, in which init reads block 1 `rounds`
    times: a lone client, whose every call finds the disk idle."""
    init = f"""
        {WINDOW}
        li    s3, {rounds}
2:      {disk_call("IO_READ", 1)}
        bnez  a0, 9f
        addi  s3, s3, -1
        bnez  s3, 2b
9:      {exit_with("a0")}
"""
    result = run(init, harts=1, disk=(new_disk(), 4))
    assert result.code_of(0) == 0, result.console
    return result.steps


# Steps a lone client's disk call may take. Measured 2026-12-05: 10,313
# with the server looking through all NPROC entries of dk_ops after each
# call and again to start it, 7,648 with dk_queued sparing the first
# look, 4,980 with a call that finds the disk idle and no other waiting
# started at once. The bound sits about halfway between the last two.
# 3,500 in Tryst (2026-12-23), where the assembly server took 3,452.
# Measured 2026-12-28 with the records' locks at every state change (#234,
# B4c-2b-1; detrytus 2828e87): 4,680, and 6,603 with checks (FSD_CHECKS); with
# diskd looking through every entry, its count unread, 8,088 and 10,011. The
# bound sits about halfway between the second and the third. Measured
# 2026-12-28 with every write to a record asserting its lock in checked
# builds (#234, B4c-3): 4,650 and 11,308, and 8,058 and 14,716 with diskd
# looking through every entry: a bound for each build, between its two.
STEPS_PER_DISK_CALL = 13_000 if CHECKED else 7_300


@pytest.mark.parametrize("harts", [1], indirect=True)
def test_a_lone_clients_disk_call_looks_through_no_waiting_calls():
    per_call = (disk_steps(60) - disk_steps(20)) / 40
    assert per_call < STEPS_PER_DISK_CALL, per_call


def test_a_client_killed_with_its_block_in_flight_leaves_the_server_usable():
    # The child asks for a block and is killed while the disk reads it;
    # the server finds nobody to copy it to, and init's read still works.
    child = f"""
        {WINDOW}
        {disk_call("IO_READ", 1)}
        {exit_with("a0")}
"""
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
1:      li    a0, SYS_YIELD            # until the server has taken the
        sys                            # child's call, and started the disk
        li    a0, SYS_PROC             # on it
        mv    a1, s1
        la    a2, info
        sys
        la    t0, info
        lw    t0, PI_STATE(t0)
        li    t1, ST_REPLY
        bne   t0, t1, 1b
        li    a0, SYS_KILL
        li    a3, SIGKILL
        mv    a1, s1
        li    a2, FOR_SELF
        sys
        {wait_for("s1")}
        mv    s3, a0
        {WINDOW}
        {disk_call("IO_READ", 1)}
        li    t0, 10
        mul   a1, s3, t0
        add   a1, a1, a0
        {EXIT}
        .align 1
info:   .words PROCINFO / 3
"""
    result = run(init, child, disk=(new_disk(), 4))
    assert result.code_of(0) == L["WAIT_KILLED"] * 10


# --- what a driver gets ----------------------------------------------------------


def drive(source: str = "SRC_DISK") -> str:
    return f"li a0, SYS_DRIVE\n        li a1, {source}\n        sys"


def test_a_driver_sees_the_device_and_its_own_physical_memory():
    program = report(
        "li a0, SYS_PHYS\n        li a1, V_USER\n        sys",  # not a driver yet
        "li a0, SYS_ARM\n        li a1, SRC_DISK\n        sys",
        drive("NSRC + 1"),  # no such source
        drive(0),
        drive(),
        drive(),  # its own again
        # The disk's BLOCKS register, mapped for it.
        "li t0, V_DEVICE + PAGE * (SRC_DISK - 1)\n        lw a0, DISK_BLOCKS(t0)",
        # Physical addresses run as virtual ones do within a page.
        "li a0, SYS_PHYS\n        li a1, V_USER + 1\n        sys\n        mv s1, a0\n"
        "        li a0, SYS_PHYS\n        li a1, V_USER\n        sys\n"
        "        sub a0, s1, a0",
        "li a0, SYS_PHYS\n        li a1, V_BLOCK\n        sys",  # no window
    )
    result = run_kernel(program, disk=(new_disk(), 7))
    assert said(result) == [
        L["E_PERM"],
        L["E_PERM"],
        L["E_INVAL"],
        L["E_INVAL"],
        0,
        0,
        7,
        1,
        L["E_FAULT"],
    ]


def test_a_device_armed_twice_is_armed_once_and_its_drivers_end_disarms_it():
    # irq_armed counts the armed sources: while it is not 0, a machine whose
    # processes all wait goes on waiting for an interrupt.
    def arm(source: int | str) -> str:
        return f"li a0, SYS_ARM\n        li a1, {source}\n        sys"

    program = report(
        arm(0),
        arm("NSRC + 1"),
        drive("SRC_DISK"),
        drive("SRC_NET"),  # driven, never armed
        arm("SRC_DISK"),
        arm("SRC_DISK"),
        # A child that ends and one that waits for ever, so that the machine
        # stops only if nothing is armed once init has ended.
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys",
    )
    waits = "li a0, SYS_RECV\n        sys"
    result = run_kernel(program, waits, max_steps=1_000_000)
    assert said(result) == [L["E_PERM"], L["E_PERM"], 0, 0, 0, 0, 1]
    assert result.exit_code is not None, "still waits for an interrupt"
    assert "deadlock" in result.console
    at = result.image.labels["irq_armed"] + result.image.symbols["KOFF"]
    assert result.words([at]) == [0]


def test_an_interrupts_notice_names_its_source():
    # The servers ignore which source it was, so a wrong one goes unseen. A
    # block past the disk's end fails, moves nothing, and interrupts.
    program = report(
        drive(),
        "li a0, SYS_ARM\n        li a1, SRC_DISK\n        sys",
        """
        li    s1, V_DEVICE + PAGE * (SRC_DISK - 1)
        li    t0, 1000
        sw    t0, DISK_BLOCK(s1)
        li    t0, 1
        sw    t0, DISK_COUNT(s1)
        li    t0, BLOCK_READ
        sw    t0, DISK_COMMAND(s1)
        li    a0, SYS_RECEIVE
        sys
        mv    s2, a1
        mv    s3, a2""",
        "mv    a0, s2",
        "mv    a0, s3",
    )
    want = [0, 0, L["FROM_KERNEL"], L["NOTE_IRQ"], L["SRC_DISK"]]
    assert said(run_kernel(program, disk=(new_disk(), 4))) == want


def test_the_kernel_writes_nothing_into_a_drivers_registers():
    # They are mapped into the driver, but no buffer of a call's may be there.
    registers = "V_DEVICE + PAGE * (SRC_DISK - 1)"
    program = report(
        drive(),
        f"li a0, SYS_INFO\n        li a1, {registers}\n        sys",
    )
    assert said(run_kernel(program)) == [0, L["E_FAULT"]]


def test_a_device_has_one_driver_until_it_ends():
    # The disk server drives the disk, so init cannot; once it is killed,
    # init can.
    program = report(
        "li a0, SYS_LOOKUP\n        la a1, name\n        li a2, LOOKUP_WAIT\n"
        "        sys\n        mv s1, a0",
        drive(),
        "li a0, SYS_KILL\n        li a3, SIGKILL\n        mv a1, s1\n"
        "        li a2, FOR_SELF\n        sys",
        wait_for("s1") + "\n        mv    a0, a1",
        drive(),
        data='name: .string "disk"\n',
    )
    assert said(run(program, disk=(new_disk(), 1))) == [
        1,
        L["E_BUSY"],
        0,
        L["SIGKILL"],  # what ended it, as wait says
        0,
    ]


def test_each_device_of_a_driver_is_free_again_once_it_ends():
    sources = "SRC_CONSOLE", "SRC_DISK", "SRC_NET"
    program = report(
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0",
        wait_for("s1") + "\n        mv    a0, a1",
        *map(drive, sources),
    )
    took = "".join(f"{drive(s)}\n        add s1, s1, a0\n" for s in sources)
    child = f"        li    s1, 0\n{took}{exit_with('s1')}"
    assert said(run_kernel(program, child)) == [1, 0, 0, 0, 0]


def test_a_program_file_cannot_drive_a_device():
    # A device moves memory without asking, so only programs in the
    # kernel's image may drive one.
    body = f"""
        {drive()}
        mv    a1, a0
        li    a0, SYS_EXIT
        sys
"""
    disk, first = disk_with(d=program_file(program(body)))
    result = run_kernel(OPEN_DISK + start_from(first["d"]), disk=disk, disk_server=True)
    assert result.code_of(0) == L["E_PERM"]


# --- who may use the disk (#275) ---------------------------------------------


def plain_call(op: int, block: int) -> str:
    """A plain call (SYS_CALL) to the disk server, as protocol 1's
    DK_READ (0) and DK_WRITE (1) were, of block to or from window 0."""
    return f"""
        CALL_DISK
        li    a2, {op}
        li    a3, {block}
        li    a4, V_BLOCK
        sys"""


def test_a_process_not_given_the_disk_can_neither_read_nor_write_it():
    # Only the disk server's parent may open it (init, here program 0,
    # which does not), so an ordinary user's program that finds the
    # server by name is refused whatever it sends, and the disk is as it
    # was. Under protocol 1 the write landed and the read answered 0.
    path = new_disk()
    path.write_bytes(bytes(4 * 39366))
    before = path.read_bytes()
    child = report(
        WINDOW,
        "li a0, SYS_SETUID\n        li a1, 100\n        li a2, 100\n"
        "        li a3, 100\n        sys",
        "li t0, V_BLOCK\n        li t1, 7\n        sw t1, 0(t0)\n        li a0, 0",
        plain_call(1, 3),  # protocol 1's DK_WRITE
        plain_call(0, 3),  # protocol 1's DK_READ, DK_OPEN now: not its parent
        disk_io("IO_WRITE", 3, fd="NDESC - 1"),  # a descriptor it does not hold
    )
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {exit_with("a1")}
"""
    result = run_kernel(init, child, disk_server=True, disk=(path, 4))
    assert said(result) == [0, 0, 0, L["E_PERM"], L["E_PERM"], L["E_BADF"]], (
        result.console
    )
    assert path.read_bytes() == before


def test_only_the_disk_servers_parent_may_open_it():
    # Program 0, its parent, opens it; a root child of program 0 does
    # not inherit what program 0 opened after it started, and may not
    # open it itself.
    child = report(plain_call("DK_OPEN", 0), disk_io("IO_READ", 0))
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {OPEN_DISK}
        mv    s2, a0
        li    a0, SYS_WINDOW
        li    a1, 0
        sys
        {disk_io("IO_READ", 0)}
        li    t0, 10
        mul   a1, s2, t0
        add   a1, a1, a0
        {EXIT}
"""
    result = run_kernel(init, child, disk_server=True, disk=(new_disk(), 4))
    assert said(result)[:2] == [L["E_PERM"], L["E_BADF"]], result.console
    assert result.code_of(0) == L["DISK_FD"] * 10
