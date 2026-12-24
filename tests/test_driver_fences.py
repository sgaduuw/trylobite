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
    """A Tryst or Rust source without its comments and its `use`s."""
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


def test_the_kernel_fences_a_device_reset():
    # Before the pages the device had are used again (kernel/sched.s).
    assembly = (ROOT / "kernel" / "sched.s").read_text()
    m = re.search(r"^device_reset:\n(.*?^ +ret)$", assembly, re.M | re.S)
    lines = [" ".join(line.split("#")[0].split()) for line in m[1].splitlines()]
    assert lines == [
        "sw zero, DEV_RESET(a0)",
        "lw t0, DEV_RESET(a0)",
        "fence i, rw",
        "ret",
    ]


def test_a_process_lets_go_of_its_devices_before_its_pages():
    # Too short a time between the two for a run to hit.
    rust = code(ROOT / "kernel" / "rust" / "trykern" / "src" / "mm.rs")
    m = re.search(r"fn rk_release\(.*?^\}", rust, re.M | re.S)
    calls = re.findall(r"tryst::drv_ended|free_space", m[0])
    assert calls == ["tryst::drv_ended", "free_space"]


@pytest.mark.parametrize("name", DRIVERS)
def test_a_driver_uses_them_for_every_command_and_status(name):
    modules = sorted((ROOT / "tryst" / name).glob("*.tst"))
    text = "".join(code(p) for p in modules if p.name != "sys.tst")
    for kind in FENCED:
        registers = rf"\b(?:DISK|NET)_(?:[A-Z]+_)?{kind.upper()}\b"
        named = re.findall(registers, text)
        assert named, f"{name} has no {kind}"
        # Named only as the argument of the function with the fence.
        assert len(re.findall(rf"\bsys::{kind}\(\s*{registers}", text)) == len(named)
    # And no register is reached but by its name.
    for register in re.findall(r"\b(?:set_)?register\(\s*([^,)]*)", text):
        assert re.fullmatch(r"(DISK|NET)_\w+", register.strip()), register
