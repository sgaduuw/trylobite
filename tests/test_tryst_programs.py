"""Programs written in Tryst: tools/fs.py builds one from its .tst file,
lib/tryst-start.s and tryst/trystd, and the guest runs it as any other."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools import fs

ARGS = ROOT / "tests" / "tstargs.tst"
PANIC = ROOT / "tests" / "tstpanic.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, on) -> str:
    """What the shell printed between booting and its exit, without the
    kernel's lines."""
    result = run_image(shell, input=typed, disk=on, max_steps=25_000_000)
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_a_program_gets_its_arguments_and_its_result_is_the_exit_code(shell):
    on = bin_disk(programs=(ARGS,))
    assert said(shell, "tstargs\ntstargs a bb c\n", on) == (
        "$ tstargs\nsh: exit 1\n$ tstargs a bb c\nsh: exit 4\n$ \n"
    )


def test_a_panic_is_said_on_standard_error_and_ends_the_program(shell):
    on = bin_disk(programs=(PANIC,))
    code = fs.L["RUST_PANIC"]
    assert said(shell, "tstpanic > out\ncat out\n", on) == (
        f"$ tstpanic > out\nindex out of bounds\nsh: exit {code}\n$ cat out\n$ \n"
    )


def test_a_program_is_built_again_when_trystd_changes(monkeypatch):
    before = fs.build_key(ARGS)
    library = ROOT / "tryst" / "trystd" / "lib.tst"
    real = type(library).read_bytes

    def changed(path):
        return real(path) + (b"\n" if path == library else b"")

    monkeypatch.setattr(type(library), "read_bytes", changed)
    assert fs.build_key(ARGS) != before


def test_a_program_that_does_not_compile_says_where(tmp_path):
    source = tmp_path / "bad.tst"
    source.write_text("pub fn run(argc: Word, argv: Word) -> Word {\n    nope\n}\n")
    with pytest.raises(fs.FsError, match=r"bad\.tst:2: .*nope"):
        fs.assemble(source)
