"""The kernel's Tryst section, tryst/kernel, as a build (tools/kernel.py,
the Makefile's kernel/kernel-tryst.s)."""

import re
import shutil

import pytest

from tests.kernel import ROOT, read_image, run_image
from tests.test_fsd_build import SHELL_NEEDS, assemble, make
from tools import build, kernel


@pytest.fixture
def harts() -> int:
    """Overrides tests/conftest.py's: a build has nothing to do with the
    machine's harts."""
    return 1


def test_a_panic_in_the_kernels_tryst_halts_and_says_why(tmp_path):
    source, image = tmp_path / "source", tmp_path / "image"
    shutil.copytree(ROOT / "tryst", source / "tryst")
    lib = source / kernel.TRYST
    text = lib.read_text()
    assert text.count("    sched::pick()\n") == 1
    lib.write_text(text.replace("    sched::pick()\n", '    panic("no pick today")\n'))
    for name in SHELL_NEEDS:
        shutil.copytree(
            ROOT / name, image / name, ignore=shutil.ignore_patterns("target")
        )
    shutil.copy(ROOT / "shell.s", image / "shell.s")
    layout = {"layout": kernel.LAYOUT}
    section = build.section(kernel.TRYST, "k$", layout, root=source)
    (image / "kernel" / "kernel-tryst.s").write_text(section)
    done = assemble(image)
    assert done.returncode == 0, done.stderr
    result = run_image(read_image(done.image))
    assert result.exit_code == 99, result.console
    assert result.console.endswith("trylobite: panic in the kernel: no pick today\n")


def test_the_shipped_section_has_no_debug_asserts_and_a_checks_build_has(tmp_path):
    def asserts(checks: bool) -> int:
        out = kernel.build_tryst(tmp_path / "kernel-tryst.s", checks=checks)
        text = out.read_text()
        assert text.startswith(build.CHECKS_LINE + "\n") is checks
        return len(re.findall(r"call  k\$tryst_panic\n", text))

    assert asserts(False) < asserts(True)


def test_make_builds_the_section_after_the_rust_and_with_checks_when_asked():
    plain = "tools/kernel.py --tryst -o kernel/kernel-tryst.s"
    for target in ("kernel", "disk.img", "benchmark", "fsbench"):
        ran = make("-B", target)
        assert plain in ran, target
        # The stack check reads the Rust part's code.
        assert ran.index("tools/kernel.py -o kernel/trykern.s") < ran.index(plain)
    checked = "tools/kernel.py --tryst --checks -o kernel/kernel-tryst.s"
    assert checked in make("-B", "kernel", "FSD_CHECKS=1")


@pytest.mark.parametrize(
    "built_with, asked, again",
    [(False, "", False), (False, "1", True), (True, "", True), (True, "1", False)],
)
def test_a_section_built_the_other_way_is_built_again(
    tmp_path, built_with, asked, again
):
    # Newer than all it is built from, so only the setting can remake it.
    section = tmp_path / "kernel-tryst.s"
    first = build.CHECKS_LINE + "\n" if built_with else ""
    section.write_text(first + "# Compiled by detrytus tryst\n")
    ran = make(f"KERNEL_TRYST={section}", f"FSD_CHECKS={asked}", str(section))
    assert ("tools/kernel.py --tryst" in ran) is again, ran
