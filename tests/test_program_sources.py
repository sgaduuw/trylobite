"""One rule says which file a program directory is built from
(tools/fs.py, program_sources): make and the tests both ask it, so a
directory with two main files is one program, the same one everywhere."""

import subprocess
import sys

import pytest

from tests import kernel
from tools import fs


def tree(home, *paths):
    for path in paths:
        (home / path).parent.mkdir(parents=True, exist_ok=True)
        (home / path).write_text("")
    return home


def names(home):
    return [str(p.relative_to(home)) for p in fs.program_sources(home)]


def test_tryst_is_built_before_the_rust_beside_it(tmp_path):
    tree(tmp_path, "a/main.rs", "a/main.tst", "b/main.rs", "c/main.s", "c/main.tc")
    assert names(tmp_path) == ["a/main.tst", "b/main.rs", "c/main.tc"]


def test_a_directory_without_a_main_file_is_no_program(tmp_path):
    tree(tmp_path, "a/other.rs", "b/main.txt", "c/main.rs", "main.rs", "d/e/main.rs")
    assert names(tmp_path) == ["c/main.rs"]


def test_programs_come_by_path_as_text(tmp_path):
    tree(tmp_path, "b/main.tst", "ssh-keygen/main.rs", "ssh/main.rs", "a/main.s")
    assert names(tmp_path) == [
        "a/main.s",
        "b/main.tst",
        "ssh-keygen/main.rs",
        "ssh/main.rs",
    ]


def test_make_and_the_tests_build_the_same_programs():
    said = subprocess.run(
        [sys.executable, "tools/fs.py", "programs", "bin", "sbin"],
        cwd=kernel.ROOT,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.split()
    assert said == [str(p.relative_to(kernel.ROOT)) for p in kernel.bin_sources()]
    assert len(said) > 60
    makefile = (kernel.ROOT / "Makefile").read_text()
    assert "PROGRAMS := $(shell tools/fs.py programs bin)\n" in makefile
    assert "SYSTEM := $(shell tools/fs.py programs sbin)\n" in makefile


@pytest.mark.parametrize("name", ["shell.s", "docs/kernel.md", "docs/filesystem.md"])
def test_no_command_we_document_puts_the_rust_beside_a_tryst_program(name):
    text = (kernel.ROOT / name).read_text()
    assert "bin/*/main.rs" not in text
    assert "tools/fs.py programs bin" in text
