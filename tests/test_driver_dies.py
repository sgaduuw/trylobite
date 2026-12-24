"""A driver ends with its device still holding what it gave it. The
network server nearly always has a receive buffer given, and the device
would write the next frame there whoever has the page by then; so the
kernel resets a driver's device before it frees the driver's pages."""

from tests.kernel import (
    OPEN_DISK,
    OPEN_NET,
    disk_io,
    exit_with,
    new_disk,
    start,
    wait_for,
)
from tests.kernel import run as run_kernel
from tests.test_disk import WINDOW, drive
from tests.test_files import report, said
from tests.test_net import BUFFER, FRAME, FRAME_LEN, RECEIVE, SEND, net_call, run

HEAP = "V_USER + 9842"
PAGES = 40  # enough to reach the pages the server had

KILL_DRIVER = f"""
        li    a0, SYS_KILL
        li    a1, 1                    # the driver
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        li    s4, 1
        {wait_for("s4")}"""

# Take PAGES pages, zeroed, wait, and exit with twice how many of their
# words are not 0 any more, and s6.
TAKE_AND_LOOK = f"""
        li    a0, SYS_BRK
        li    a1, {HEAP} + {PAGES} * PAGE
        sys
        bltz  a0, 9f
        li    s4, 40000
8:      addi  s4, s4, -1
        bnez  s4, 8b
        li    a0, 0
        li    t0, {HEAP} + 1           # a word's address is its middle
        li    t1, {PAGES} * PAGE / 3
7:      lw    t2, 0(t0)
        beqz  t2, 6f
        addi  a0, a0, 1
6:      addi  t0, t0, 3
        addi  t1, t1, -1
        bnez  t1, 7b
        add   a0, a0, a0
        add   a0, a0, s6
9:      {exit_with("a0")}"""


def spin(count: int) -> str:
    return f"""
        li    s4, {count}
5:      addi  s4, s4, -1
        bnez  s4, 5b"""


def test_a_frame_for_a_dead_network_server_lands_in_nobodys_page():
    # The child sends a page of ones, which takes 19,783 rounds to leave
    # and then comes back, to the window the server gave the device. Only a
    # kill shortly before that shows a fault, so this kills at many moments,
    # closer together than that, on both sides of the frame's leaving.
    child = f"""
        li    a0, SYS_BRK
        li    a1, {HEAP} + PAGE
        sys
        li    t0, {HEAP}
        li    t1, PAGE
        li    t2, 1
1:      st    t2, 0(t0)
        addi  t0, t0, 1
        addi  t1, t1, -1
        bnez  t1, 1b
        li    s1, {HEAP}
        li    s2, FRAME_MAX
        {net_call("NT_SEND", "s1", "s2")}
        beqz  a0, 2f
        li    a0, 1                    # the server ended first
2:      {exit_with("a0")}
"""
    ended_first = []
    for moment in range(31000, 62000, 3000):
        init = f"""
        {start(1)}
        mv    s5, a0
        {spin(moment)}
        {KILL_DRIVER}
        {wait_for("s5")}
        mv    s6, a1
        {TAKE_AND_LOOK}
"""
        result = run(init, child, ram_pages=120)
        wrong, first = divmod(result.code_of(0), 2)
        assert wrong == 0, (moment, result.console)
        ended_first.append(first)
    # Early kills came before the send was done and late ones after it.
    assert ended_first == sorted(ended_first, reverse=True)
    assert set(ended_first) == {0, 1}


def test_a_network_server_started_again_gets_the_frames():
    # The first ends with its window still the device's; the frame that
    # comes then is the next one's to give, whole.
    init = f"""
        {KILL_DRIVER}
        {start(3)}
        {OPEN_NET}
        {SEND}
        {RECEIVE}
        mv    s3, a0
        la    t0, buf + 14
        lt    t0, 0(t0)
        li    t1, 1000
        mul   s3, s3, t1
        add   a0, s3, t0
        {exit_with("a0")}
{FRAME}
{BUFFER}
"""
    result = run(init)
    assert result.code_of(0) == 1000 * FRAME_LEN + ord("h"), result.console


def test_the_next_driver_finds_the_disk_as_at_reset():
    # No run was found in which a dying disk server's command did harm, so
    # this looks at the device instead: the server left the last command's
    # block, count and list in its registers, and no command waits.
    def register(name):
        return f"li t0, V_DEVICE + PAGE * (SRC_DISK - 1)\n        lw a0, {name}(t0)"

    init = OPEN_DISK + report(
        WINDOW,
        disk_io("IO_READ", 3),
        KILL_DRIVER + "\n        li    a0, 0",
        drive(),
        register("DISK_BLOCKS"),
        register("DISK_BLOCK"),
        register("DISK_COUNT"),
        register("DISK_LIST"),
        register("DISK_STATUS"),
    )
    result = run_kernel(init, disk=(new_disk(), 4), disk_server=True)
    assert said(result) == [0, 0, 0, 0, 4, 0, 1, 0, 0], result.console
