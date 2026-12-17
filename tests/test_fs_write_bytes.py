"""Filesystem.write_bytes puts what write_trytes puts."""

from __future__ import annotations

import pytest

from tools import fs


@pytest.mark.parametrize(
    "size",
    [
        0,
        1,
        fs.L["INLINE_MAX"] - 1,
        fs.L["INLINE_MAX"],
        fs.L["INLINE_MAX"] + 1,
        fs.PAGE - 1,
        fs.PAGE,
        fs.PAGE + 1,
        2 * fs.PAGE + 7,
    ],
)
def test_write_bytes_is_write_trytes_of_the_same_bytes(size):
    data = bytes((i * 7 + 3) % 256 for i in range(size))
    a, b = fs.Filesystem.new(243), fs.Filesystem.new(243)
    a.write_trytes("/f", list(data))
    b.write_bytes("/f", data)
    assert b.read_trytes("/f") == list(data)
    assert a.stat("/f").blocks == b.stat("/f").blocks
    assert a.image.read_bytes() == b.image.read_bytes()


def test_write_bytes_makes_a_setuid_program_setuid_as_write_trytes_does():
    a, b = fs.Filesystem.new(243), fs.Filesystem.new(243)
    for image in (a, b):
        image.mkdir("bin")
    a.write_trytes("bin/su", [1, 2, 3])
    b.write_bytes("bin/su", bytes([1, 2, 3]))
    assert b.stat("bin/su").mode == a.stat("bin/su").mode
    assert b.stat("bin/su").mode & fs.L["MODE_SETUID"]
