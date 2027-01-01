"""The devices of /dev (#297): nulld, zerod and randomd, each a program
of sbin/ that /etc/init starts with its name's grant (`device NAME
PATH`), reached by an open through the file server, from the shell, Tryst,
Trice and assembly."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem, L

DEVICES = (
    "device null /sbin/nulld\ndevice zero /sbin/zerod\ndevice random /sbin/randomd\n"
)
PROGRAMS = tuple(ROOT / "tests" / n for n in ("tdev.tc", "adev.s", "tstdev.tst"))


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
        "tdev\nadev\ntstdev drawn /dev/random\nexit\n",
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
    assert "00000" in lines and "4" in lines, console  # tdev
    i = lines.index("$ adev")
    assert lines[i + 1 : i + 3] == ["3", "0"], console
    # 64 drawn, and no four of them, what one call of the kernel gives, alike.
    assert answers(console, "tstdev drawn /dev/random") == [64, 0], console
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


def answers(console: str, command: str) -> list[int]:
    """The numbers tstdev said after `command` was typed."""
    said = console.split(f"$ {command}\n", 1)[1].split("$ ", 1)[0]
    return [int(line) for line in said.splitlines() if line.lstrip("-").isdigit()]


def test_a_device_answers_every_size_and_refuses_what_it_has_not(shell):
    console, _ = typed(
        shell,
        DEVICES,
        "tstdev /dev/null\ntstdev /dev/zero\ntstdev /dev/random\nexit\n",
    )
    fault, invalid = L["E_FAULT"], L["E_INVAL"]
    # Reads of 0, 1, 243, 244 and -1, one to nowhere, a seek; then writes.
    writes = [0, 5, 243, 244, invalid, 5, invalid]
    reads = [0, 1, 243, 243, 0, fault, invalid]
    assert answers(console, "tstdev /dev/null") == [0, 0, 0, 0, 0, 0, invalid, *writes]
    assert answers(console, "tstdev /dev/zero") == [*reads, *writes]
    assert answers(console, "tstdev /dev/random") == [*reads, *writes]


def test_a_device_is_given_only_to_whom_the_file_server_passes(shell):
    # Any process may call a device's server, or pass a call on to it. The
    # numbers of the processes are a first boot's: a second has the same.
    def boot(null: int, passer: int) -> str:
        typing = (
            f"tstdev ask {null} 0\ntstdev ask {null} 1\ntstdev pass {null} &\n"
            f"tstdev ask {passer} 0\nsleep 300ms\nexit\n"
        )
        return typed(shell, DEVICES, typing)[0]

    first = boot(0, 0)
    null = int(re.search(r"/sbin/nulld, process (\d+)", first)[1])
    passer = int(re.search(r"^\[1\] (\d+)$", first, re.M)[1])
    console = boot(null, passer)
    assert answers(console, f"tstdev ask {null} 0") == [L["E_INVAL"]]
    assert answers(console, f"tstdev ask {null} 1") == [L["E_BADF"]]
    # 0 from the passer, whose pass the kernel took, and the refusal.
    assert sorted(answers(console, f"tstdev ask {passer} 0")) == [L["E_PERM"], 0], (
        console
    )


def test_a_whole_read_of_zero_is_zeros(shell):
    console, _ = typed(shell, DEVICES, "tstdev zeros /dev/zero\nexit\n")
    assert answers(console, "tstdev zeros /dev/zero") == [243, 0], console
