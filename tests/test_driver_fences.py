"""The fences between a driver's RAM and its device's registers (#279).

No run shows one missing: rounds mode orders everything, and parallel
mode more for devices than the ISA promises (detrytus docs/platform.md,
Fences). So these read the code: a driver has one function that gives a
command and one that reads a status, each with its fence, and gives no
command and reads no status any other way."""

import re

import pytest

from tools.server import ROOT

# The servers that drive a device whose commands use RAM, and the prefix of
# their assembly's labels.
DRIVERS = {"diskd": "dk", "netd": "nt"}
FENCED = {
    "command": ["fence rw, o", "sw a1, 0(a0)", "ret"],
    "status": ["lw a0, 0(a0)", "fence i, rw", "ret"],
}


def code(path) -> str:
    """A Tryst source without its comments and its `use`s."""
    text = re.sub(r"//.*", "", path.read_text())
    return re.sub(r"^use .*;$", "", text, flags=re.M)


@pytest.mark.parametrize("function", FENCED)
@pytest.mark.parametrize("name", DRIVERS)
def test_the_access_and_its_fence_are_one_function(name, function):
    label = f"{DRIVERS[name]}_{function}"
    assembly = (ROOT / "servers" / name / f"{name}.s").read_text()
    m = re.search(rf"^{label}:\n(.*?^ +ret)$", assembly, re.M | re.S)
    assert m, f"servers/{name}/{name}.s has no {label}"
    lines = [" ".join(line.split("#")[0].split()) for line in m[1].splitlines()]
    assert lines == FENCED[function]
    # And sys.tst's function is a call to it, and nothing else.
    tryst = code(ROOT / "tryst" / name / "sys.tst")
    m = re.search(rf"^pub fn {function}\(.*?\{{\n(.*?)^\}}", tryst, re.M | re.S)
    assert m, f"tryst/{name}/sys.tst has no {function}"
    assert re.fullmatch(rf"\s*unsafe \{{ {label}\([^;]*;? \}}\s*", m[1]), m[1]


@pytest.mark.parametrize("name", DRIVERS)
def test_a_driver_uses_them_for_every_command_and_status(name):
    text = code(ROOT / "tryst" / name / "lib.tst")
    accesses = re.findall(r"sys::(command|status|register|set_register)\((\w+)", text)
    assert {way for way, _ in accesses} >= FENCED.keys()
    for way, register in accesses:
        assert re.match("(DISK|NET)_", register), register  # by its name
        kind = register.rsplit("_", 1)[1].lower()
        assert (way in FENCED or kind in FENCED) == (way == kind), (way, register)
