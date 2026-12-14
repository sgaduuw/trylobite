"""The devices of /dev (#297): nulld, zerod and randomd, each a program
of sbin/ that /etc/init starts with its name's grant (`device NAME
PATH`), reached by an open through the file server, from the shell, Rust,
Trice and assembly."""

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem

DEVICES = (
    "device null /sbin/nulld\ndevice zero /sbin/zerod\ndevice random /sbin/randomd\n"
)
PROGRAMS = tuple(ROOT / "tests" / n for n in ("rdev.rs", "tdev.tc", "adev.s"))


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def typed(shell, etc_init: str, text: str):
    on = bin_disk(etc_init=etc_init, programs=PROGRAMS)
    result = run_image(shell, input=text, disk=on, max_steps=60_000_000)
    assert result.exit_code == 0, result.console
    console = "".join(
        line
        for line in result.console.splitlines(keepends=True)
        if not line.startswith("trylobite: process ")
    )
    return console, Filesystem.load(on[0])


def test_init_starts_the_devices_and_they_answer(shell):
    console, made = typed(
        shell,
        DEVICES,
        "hello > /dev/null\nls /dev\nls -l /dev/null\nstat /dev/zero\n"
        "rdev\ntdev\nadev\nexit\n",
    )
    lines = console.splitlines()
    for d in ("nulld", "zerod", "randomd"):
        assert f"init: started /sbin/{d}" in console, console
    # hello's line went nowhere: the next prompt follows its command.
    assert "$ hello > /dev/null\n$ ls /dev\n" in console, console
    assert "hello from" not in console
    i = lines.index("$ ls /dev")
    assert lines[i + 1 : i + 4] == ["0 null", "0 zero", "0 random"], console
    i = lines.index("$ ls -l /dev/null")
    assert lines[i + 1].startswith("crw-rw-rw- "), console
    assert lines[i + 1].endswith(" /dev/null"), console
    assert "character special file" in console, console
    assert "zero 100 100" in lines and "random 1 1" in lines, console
    assert "null 500 0" in lines, console
    assert "00000" in lines and "4" in lines, console  # tdev
    i = lines.index("$ adev")
    assert lines[i + 1 : i + 3] == ["3", "0"], console
    assert made.listdir("dev") == []  # nothing of them on the disk


def test_without_its_server_a_device_is_nothing_and_nothing_is_made(shell):
    # nulld run from the shell, as root but with no grant, cannot register.
    console, made = typed(shell, "", "/sbin/nulld\nhello > /dev/null\nexit\n")
    assert "$ /sbin/nulld\nnulld: " in console, console
    assert "hello from" not in console
    assert "/dev/null" in console.split("$ hello > /dev/null", 1)[1], console
    names = [n for n, _ in made.listdir("/")]
    assert "dev" in names  # init took the devices descriptor all the same
    assert made.listdir("dev") == []
