"""/dev in the file server (#297): init takes the devices descriptor,
grants a device's server its name, and the server registers it; fsd
answers the names in /dev from what was registered, never from the
disk, and passes an open of a device to its server."""

from tests.kernel import EXIT, exit_with, wait_for
from tests.test_files import PUTN, L, disk, open_, report, run, said, string

DEV_INO = 3**15  # fsd's first device's inode number

# A device's server: registers its grant (DEV_FD) with mode 0o666 and
# size 1,234, and tells init (process 0) how that went; then gives each
# passed open its handle 5 and answers a write with its length and a read
# with 0, the end.
DEVICE = """
        .gp   USER_GP
        li    a0, SYS_IOCALL
        li    a1, DEV_FD
        li    a2, IO_MKDEV
        li    a3, 438
        li    a4, 1234
        sys
        mv    a2, a0
        li    a0, SYS_SEND
        li    a1, 0
        sys
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0
        li    t0, PASSED
        bne   a1, t0, 2f
        li    a0, SYS_GIVE
        mv    a1, s1
        li    a2, 5
        sys
        mv    a2, a0
        j     9f
2:      li    t0, IO_WRITE
        bne   a1, t0, 3f
        mv    a2, a4
        j     9f
3:      li    a2, 0
9:      li    a0, SYS_REPLY
        mv    a1, s1
        sys
        j     1b
"""


def fs(op: str, *args: str) -> str:
    regs = "".join(
        f"\n        {'la' if a.isidentifier() else 'li'}    a{3 + i}, {a}"
        for i, a in enumerate(args)
    )
    return f"""
        CALL_FS
        li    a2, {op}{regs}
        sys"""


def iocall(fd: str, op: str, x: str = "0") -> str:
    load = "mv" if fd.startswith("s") else "li"
    xload = "la" if x.isidentifier() else "li"
    return f"""
        li    a0, SYS_IOCALL
        {load}    a1, {fd}
        li    a2, {op}
        {xload}    a3, {x}
        sys"""


def asm(*lines: str) -> str:
    """Instructions, a line each."""
    return "".join(f"\n        {line}" for line in lines)


def free_blocks() -> str:
    return (
        fs("FS_STATFS", "statbuf")
        + "\n        la    t0, statbuf\n        lw    a0, SF_BFREE(t0)"
    )


def test_a_registered_device_is_opened_through_its_server():
    program = report(
        fs("FS_DEVICES") + "\n        mv    s1, a0",
        fs("FS_DEVICES"),  # once only
        iocall("s1", "IO_GRANT", "tst") + "\n        mv    s2, a0",
        asm("li    a0, SYS_DUP2", "mv    a1, s2", "li    a2, DEV_FD", "sys"),
        asm("li    a0, SYS_CLOSE", "mv    a1, s2", "sys"),
        open_("dtst"),  # granted, not registered: nothing there
        asm("li    a0, SYS_SPAWN", "li    a1, 1", "sys", "mv    s3, a0"),
        asm("li    a0, SYS_RECV", "sys", "mv    a0, a1"),  # it registered
        open_("dtst", "O_WRONLY + O_CREAT") + "\n        mv    s4, a0",
        asm("li    a0, SYS_WRITE", "mv    a1, s4", "la    a2, buf")
        + asm("li    a3, 7", "sys"),
        asm("li    a0, SYS_READ", "mv    a1, s4", "la    a2, buf")
        + asm("li    a3, 7", "sys"),
        fs("FS_STAT", "dtst", "statbuf"),
        asm("la    t0, statbuf", "lw    a0, ST_TYPE(t0)"),
        asm("la    t0, statbuf", "lw    a0, ST_MODE(t0)"),
        asm("la    t0, statbuf", "lw    a0, ST_INO(t0)"),
        asm("la    t0, statbuf", "lw    a0, ST_SIZE(t0)"),
        open_("dev") + "\n        mv    s5, a0",
        iocall("s5", "IO_READDIR", "buf"),
        iocall("s5", "IO_READDIR", "buf"),
        iocall("s5", "IO_READDIR", "buf"),
        asm("lt    a0, buf"),
        iocall("s5", "IO_READDIR", "buf"),
        free_blocks() + "\n        mv    s6, a0",
        open_("dnope", "O_WRONLY + O_CREAT"),
        free_blocks() + "\n        sub   a0, a0, s6",
        fs("FS_MKDIR", "dnope", "511"),
        fs("FS_RMDIR", "dev"),
        fs("FS_UNLINK", "dtst"),
        fs("FS_RENAME", "dtst", "moved"),
        asm("li    a4, -1") + iocall("DEV_FD", "IO_MKDEV", "438"),  # a size below 0
        asm("li    a4, 0") + iocall("DEV_FD", "IO_MKDEV", "438"),  # init holds it too
        iocall("DEV_FD", "IO_GRANT", "dnope"),  # a grant grants nothing
        asm("li    a0, SYS_KILL", "mv    a1, s3", "li    a2, FOR_SELF")
        + asm("li    a3, SIGKILL", "sys"),
        asm(wait_for("s3")),
        open_("dtst"),  # its server is gone, and its name with it
        data=string("tst", "tst")
        + string("dtst", "/dev/tst")
        + string("dnope", "/dev/nope")
        + string("dev", "/dev")
        + string("moved", "moved"),
    )
    got = said(run(program, DEVICE, disk=disk(), max_steps=60_000_000))
    devices, again, grant, dev_fd, closed, before = got[:6]
    assert devices >= 0 and again == L["E_PERM"], got
    assert grant >= 0 and dev_fd == L["DEV_FD"] and closed == 0, got
    assert before == L["E_NOENT"], got
    _pid, registered, fd, wrote, read_, stat = got[6:12]
    assert registered == 0 and fd >= 0, got
    assert (wrote, read_, stat) == (7, 0, 0), got
    assert got[12:16] == [L["T_DEV"], 0o666, DEV_INO, 1234], got
    _dir_fd, _dot, dotdot, dev_ino, first, end = got[16:22]
    assert (dotdot, dev_ino, first, end) == (L["ROOT_INO"], DEV_INO, ord("t"), 0), got
    _free, nope, spent = got[22:25]
    assert (nope, spent) == (L["E_NOENT"], 0), got
    assert got[25:29] == [L["E_PERM"], L["E_BUSY"], L["E_PERM"], L["E_PERM"]], got
    assert got[29:32] == [L["E_INVAL"], L["E_BUSY"], L["E_INVAL"]], got
    assert got[32] == 0 and got[34] == L["E_NOENT"], got
    assert len(got) == 35, got


def test_only_init_takes_the_devices_descriptor():
    child = f"""
        .gp   USER_GP
        CALL_FS
        li    a2, FS_DEVICES
        sys
        {exit_with("a0")}
"""
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        mv    a0, a1
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
"""
    assert said(run(init, child, disk=disk())) == [L["E_PERM"]]
