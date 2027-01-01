"""The file server's calls that set what a file is, not what it holds
(tryst/fsd/lib.tst): utimes, chmod and chown, with the words at the edges
of what each takes."""

import pytest

from tests.test_files import disk, report, run, said, string
from tests.test_files_write import after
from tools import fs

L = fs.L
WORD_MAX = (3**27 - 1) // 2
NANOS = 999_999_999


def attribute(op: str, *words: int | str) -> str:
    """The call op on the file f."""
    loads = "\n".join(f"        li    a{4 + i}, {w}" for i, w in enumerate(words))
    return f"""
        CALL_FS
        li    a2, {op}
        la    a3, f
{loads}
        sys"""


F = string("f", "/f")


def utimes(*times: int | str) -> str:
    """utimes(f, times): the seconds and nanoseconds of its access time,
    then of its modification time."""
    stores = "\n".join(
        f"        li    t0, {w}\n        sw    t0, buf + 1 + {3 * i}"
        for i, w in enumerate(times)
    )
    return stores + attribute("FS_UTIMES", "buf + 1")


@pytest.mark.parametrize("secs", [-1, 2**31, -(2**31) - 1, 2**32, WORD_MAX, -WORD_MAX])
def test_a_time_is_kept_whole(secs):
    on = disk(f="x")
    program = report(utimes(secs, NANOS, -secs, 1), data=F)
    assert said(run(program, disk=on)) == [0]
    node = after(on).stat("f")
    assert (node.atime.secs, node.atime.nanos) == (secs, NANOS)
    assert (node.mtime.secs, node.mtime.nanos) == (-secs, 1)


def test_nanoseconds_that_are_none_change_neither_time():
    on = disk(f="x")
    was = after(on).stat("f")
    program = report(
        utimes(5, 6, 7, NANOS + 1),
        utimes(5, -3, 7, 8),
        utimes(5, "UTIME_OMIT", 7, "UTIME_OMIT"),
        data=F,
    )
    assert said(run(program, disk=on)) == [L["E_INVAL"], L["E_INVAL"], 0]
    node = after(on).stat("f")
    assert (node.atime, node.mtime) == (was.atime, was.mtime)


def test_a_mode_or_an_owner_that_is_none_is_refused():
    on = disk(f="x")
    was = after(on).stat("f")
    over = L["MODE_MAX"] + 1
    program = report(
        attribute("FS_CHMOD", over),
        attribute("FS_CHMOD", 2**32 + 0o600),
        attribute("FS_CHMOD", -1),
        attribute("FS_CHOWN", -2, 7),
        attribute("FS_CHOWN", 7, -2),
        data=F,
    )
    assert said(run(program, disk=on)) == [L["E_INVAL"]] * 5
    node = after(on).stat("f")
    assert (node.mode, node.uid, node.gid) == (was.mode, was.uid, was.gid)


def test_an_owner_past_32_bits_is_kept_whole_and_keep_id_keeps_one():
    on = disk(f="x")
    program = report(
        attribute("FS_CHOWN", 2**32, 2**32 + 1),
        attribute("FS_CHOWN", "KEEP_ID", 7),
        data=F,
    )
    assert said(run(program, disk=on)) == [0, 0]
    node = after(on).stat("f")
    assert (node.uid, node.gid) == (2**32, 7)
