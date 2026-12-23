"""The fences between a driver's RAM and its device's registers (#279).

No run shows one missing: rounds mode orders everything, and parallel
mode more for devices than the ISA promises (detrytus docs/platform.md,
Fences). So these read the code: a driver has one function that gives a
command and one that reads a status, each with its fence, and gives no
command and reads no status any other way."""

import re

import pytest

from tools import server

ROOT = server.ROOT
# Every server that drives a device whose commands use RAM: one with a
# COMMAND or a STATUS register in its Tryst.
REGISTER = r"\b[A-Z]+_(?:[A-Z]+_)?(?:COMMAND|STATUS)\b"


def code(path) -> str:
    """A Tryst source without its comments and its `use`s."""
    text = re.sub(r"//.*", "", path.read_text())
    return re.sub(r"^use .*;$", "", text, flags=re.M)


def drivers() -> dict[str, str]:
    found = {}
    for root in sorted((ROOT / "tryst").iterdir()):
        text = "".join(code(p) for p in sorted(root.glob("*.tst")))
        if (ROOT / "servers" / root.name).is_dir() and re.search(REGISTER, text):
            found[root.name] = text
    return found


def body(name: str, function: str) -> list[str]:
    """The instructions of a function of servers/NAME/NAME.s, to its ret."""
    text = (ROOT / "servers" / name / f"{name}.s").read_text()
    m = re.search(rf"^\w+_{function}:\n(.*?^ +ret)$", text, re.M | re.S)
    assert m, f"servers/{name}/{name}.s has no {function}"
    return [" ".join(line.split("#")[0].split()) for line in m[1].splitlines()]


def test_the_drivers_are_the_disk_and_the_network_server():
    assert list(drivers()) == ["diskd", "netd"]


@pytest.mark.parametrize("name", ["diskd", "netd"])
def test_a_command_is_after_its_fence_and_a_status_before_its_own(name):
    assert body(name, "command") == ["fence rw, o", "sw a1, 0(a0)", "ret"]
    assert body(name, "status") == ["lw a0, 0(a0)", "fence i, rw", "ret"]


@pytest.mark.parametrize("name", ["diskd", "netd"])
def test_a_driver_reaches_those_registers_through_them_alone(name):
    text = drivers()[name]
    for register in set(re.findall(REGISTER, text)):
        way = "status" if register.endswith("STATUS") else "command"
        uses = len(re.findall(rf"\b{register}\b", text))
        assert uses == len(re.findall(rf"sys::{way}\({register}\b", text)), register
