"""bin/asm, the assembler that runs here: the library is detrytus'
(tryst/asm there, which its own tests hold to `detrytus asm`), so these
hold what is this program's, the files it reads and the one it writes, to
what `detrytus asm` and tools/fs.py make of the same files."""

import os
import re
import shutil
import subprocess
import sys

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools import fs

L = fs.L

# A program that says a line and exits with 7.
PROGRAM = """\
        .include "../lib/layout.s"
        .section program, V_USER, V_USER
        .gp   USER_GP
_start: la    a0, line
        li    a1, line_end - line
        call  say
        li    a0, SYS_EXIT
        li    a1, 7
        sys

        .include "say.s"

line:   .ascii "assembled here\\n"
line_end:
"""
SAY = """\
# say(a0 = text, a1 = its length): write it to standard output.
say:    mv    a2, a0
        mv    a3, a1
        li    a0, SYS_WRITE
        li    a1, 1
        sys
        ret
"""


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def disk(files: dict[str, str], blocks: int = 300):
    """A disk of bin/ with files, and the directories they are in."""
    path, blocks = bin_disk(blocks)
    made = fs.Filesystem.load(path)
    for name, text in files.items():
        directory = name.rpartition("/")[0]
        if directory and directory not in {n for n, _ in made.listdir("/")}:
            made.mkdir(directory)
        # As a program here writes it: a tryte for each character.
        made.write_trytes(name, [(ord(c) + 9841) % 19683 - 9841 for c in text])
        made.chmod(name, L["MODE_FILE"])
    made.save(path)
    return path, blocks


def said(shell, typed: str, on, **machine) -> str:
    result = run_image(
        shell, input=typed, disk=on, **{"max_steps": 200_000_000} | machine
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def on_host(tmp_path, files: dict[str, str], name: str, cwd: str = "."):
    """`detrytus asm` of the same files: the image, or what it says, with
    the paths as they are from the root of the disk."""
    root = tmp_path.resolve()
    for path, text in files.items():
        (root / path).parent.mkdir(exist_ok=True)
        (root / path).write_text(text)
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    out = root / "out.dti"
    command = [binary, "asm", name, "-o", str(out)]
    done = subprocess.run(command, cwd=root / cwd, capture_output=True, text=True)
    if done.returncode:
        said = done.stderr.replace(str(root), "")
        return "asm: " + said.removeprefix("detrytus: ")
    return out.read_bytes()


def left(on) -> list[str]:
    """The names at the disk's root, less what every disk has."""
    names = {n for n, _ in fs.Filesystem.load(on[0]).listdir("/")}
    return sorted(names - {"bin", "dev", "sbin"})


def test_a_program_is_assembled_and_run(shell, tmp_path):
    files = {
        "src/prog.s": PROGRAM,
        "src/say.s": SAY,
        "lib/layout.s": fs.LAYOUT.read_text(),
    }
    on = disk(files)
    typed = "cd src\nasm prog.s -o ../prog\n../prog\nasm -o /again ../src/./prog.s\n"
    assert said(shell, typed, on) == (
        "$ cd src\n$ asm prog.s -o ../prog\n$ ../prog\nassembled here\n"
        "sh: exit 7\n$ asm -o /again ../src/./prog.s\n$ \n"
    )
    made = fs.Filesystem.load(on[0])
    want = fs.program_file(on_host(tmp_path, files, "prog.s", "src"))
    assert made.read_trytes("prog") == want
    assert made.read_trytes("again") == want
    assert left(on) == ["again", "lib", "prog", "src"]


WRONG = {
    "unknown.s": "start:  li a0, 1\n        frob a0, 1 ; \u00e9\n",
    "value.s": "        .word 1 +\n",
    # Past a tryte's largest number, and the last character a tryte can be.
    "wide.s": "; \u2699 \u4ce2\n        frob \u2672\u2699, '\u4ce2\n",
    "within.s": '        .include "sub/inner.s"\n',
    "sub/inner.s": '        .include "../sub/./leaf.s"\n',
    "sub/leaf.s": "        add a0\n",
    "round.s": '        .include "sub/../round.s"\n',
}


def test_what_is_wrong_is_said_as_the_host_says_it(shell, tmp_path):
    on = disk(WRONG | {"out": "before\n"})
    names = ["unknown.s", "value.s", "wide.s", "within.s", "round.s"]
    typed = "".join(f"asm {n} -o out 2>> err\n" for n in names)
    assert said(shell, typed, on).count("sh: exit 1\n") == len(names)
    made = fs.Filesystem.load(on[0])
    got = "".join(chr(t % 19683) for t in made.read_trytes("err"))
    assert got == "".join(on_host(tmp_path, WRONG, n) for n in names)
    assert made.read("out") == "before\n"


def test_files_that_cannot_be_read_or_written_are_said(shell):
    files = {"a.s": PLAIN, "b.s": '        .include "none.s"\n', "d/x": ""}
    files["root.s"] = '        .include "/"\n'
    # The second half of \u26a1 in Tryst's text is a '/', which ends no name.
    files["odd.s"] = '        .include "x\u26a1y/../root.s"\n'
    on = disk(files)
    lines = {
        "asm none -o out": "asm: none: no such file or directory",
        "asm d -o out": "asm: d: is a directory",
        "asm b.s -o out": "asm: b.s:1: cannot include /none.s: "
        "no such file or directory\n"
        '    .include "none.s"',
        "asm root.s -o out": "asm: root.s:1: cannot include /: is a directory\n"
        '    .include "/"',
        "asm odd.s -o out": "asm: /root.s:1: cannot include /: is a directory\n"
        '    .include "/"',
        "asm a.s -o none/out": "asm: none/out: no such file or directory",
        "asm a.s -o d": "asm: d: is a directory",
        "asm a.s": "asm: no -o OUT, the program to write",
        "asm a.s -o": "usage: asm FILE -o OUT",
        "asm -o out": "usage: asm FILE -o OUT",
        "asm a.s b.s -o out": "usage: asm FILE -o OUT",
        "asm a.s -o out -o out": "usage: asm FILE -o OUT",
        "asm -c a.s -o out": "usage: asm FILE -o OUT",
    }
    want = "".join(f"$ {k}\n{v}\nsh: exit 1\n" for k, v in lines.items())
    assert said(shell, "".join(f"{k}\n" for k in lines), on) == want + "$ \n"
    assert left(on) == ["a.s", "b.s", "d", "odd.s", "root.s"]


PLAIN = f"        .section p, {L['V_USER']}, {L['V_USER']}\n        sys\n"


V_USER, TOP = L["V_USER"], L["USER_TOP"]
# Sections, each where it starts and what is in it. A section starts at a
# multiple of 3, its first tryte at the one before.
RANGES = {
    "gap": [(V_USER, ".word 1"), (V_USER + 90, ".tryte 5")],
    "late": [(V_USER + 30, ".word 1")],
    "none": [],
    "top": [(V_USER, ".word 1"), (TOP - 2, ".tryte 1, 2, 3")],
    "over": [(V_USER, ".word 1"), (TOP - 2, ".tryte 1, 2, 3, 4")],
    "under": [(V_USER - 3, ".tryte 1, 2, 3"), (V_USER, ".tryte 4")],
    "end": [(V_USER, ".word 1"), (fs.WORD_MAX - 1, ".tryte 1, 2")],
}


def test_only_what_runs_from_v_user_is_a_program(shell, tmp_path):
    files = {
        f"{n}.s": "".join(
            f" .section s{i}, {a}, {a}\n{t}\n" for i, (a, t) in enumerate(places)
        )
        for n, places in RANGES.items()
    }
    on = disk(files)
    typed = "".join(f"asm {n}.s -o {n} 2> {n}.err\n" for n in RANGES)
    said(shell, typed, on)
    made = fs.Filesystem.load(on[0])
    refused = []
    for name in RANGES:
        image = on_host(tmp_path, files, f"{name}.s")
        try:
            want = fs.program_file(image)
        except fs.FsError as e:
            assert made.read(f"{name}.err") == f"asm: {name}.s: {e}\n"
            assert name not in left(on)
            refused.append(name)
        else:
            if name == "top":  # a program, of more than the machine's memory
                assert made.read("top.err") == "asm: top.s: out of memory\n"
                assert name not in left(on)
                continue
            assert made.read_trytes(name) == want, name
    assert refused == ["over", "under", "end"]


def test_includes_are_found_in_a_directory_too_deep_for_a_path(shell):
    # Its path is longer than PATH_MAX, so nothing gives it. One file of the
    # name is beside the source and another at the root.
    name = "d" * L["NAME_MAX"]
    down = f"mkdir {name}\ncd {name}\n" * 5
    on = disk({"a.s": '        .include "b.s"\n', "b.s": "        frob\n", "c": PLAIN})
    typed = f"{down}cp /a.s a.s\ncp /c b.s\nasm a.s -o /out\n"
    assert "exit 1" not in said(shell, typed, on)
    size = len(fs.Filesystem.load(on[0]).read_trytes("out"))
    assert size == L["EXEC_HEAD"] + 3


def test_what_is_written_first_goes_beside_the_program(shell):
    on = disk({"a.s": PLAIN})
    # Nothing can be made in /dev.
    assert said(shell, "cd dev\nasm /a.s -o /out\n", on) == (
        "$ cd dev\n$ asm /a.s -o /out\n$ \n"
    )


def test_a_long_source_is_read_into_room_of_its_size(shell):
    # Where it grew instead, this took between 370 and 390 pages (2027-01-01).
    on = disk({"a.s": PLAIN + "#" * 1_500_000})
    assert said(shell, "asm a.s -o out\n", on, ram_pages=340) == (
        "$ asm a.s -o out\n$ \n"
    )


def test_a_full_disk_leaves_the_program_as_it_was(shell):
    # 54 blocks of program, and never that many free.
    big = PLAIN + "        .zero 1062882\n"
    on = disk({"a.s": PLAIN, "b.s": big}, blocks=150)
    typed = "asm a.s -o out\ncp out was\nasm b.s -o out\n"
    assert said(shell, typed, on, ram_pages=400) == (
        "$ asm a.s -o out\n$ cp out was\n"
        "$ asm b.s -o out\nasm: out: no space left\nsh: exit 1\n$ \n"
    )
    made = fs.Filesystem.load(on[0])
    assert made.read_trytes("out") == made.read_trytes("was")
    assert left(on) == ["a.s", "b.s", "out", "was"]


def test_what_a_killed_one_left_is_not_in_the_way(shell):
    """Process ids begin again at each boot, so the next asm may have its name."""
    on = disk({"a.s": PLAIN})
    pid = int(said(shell, "echo $$\n", on).split("\n")[1]) + 1
    on = disk({"a.s": PLAIN, f".asm.{pid}": "half a program\n"})
    assert said(shell, "asm a.s -o out\n", on) == "$ asm a.s -o out\n$ \n"
    made = fs.Filesystem.load(on[0])
    # A new file: the one there was not one to run.
    assert made.inode(made.lookup("out")).mode == L["MODE_PROGRAM"]
    assert left(on) == ["a.s", "out"]


def test_includes_where_a_joined_path_is_too_long(shell):
    # The current directory has a path, and /b.s after it is one too many.
    name = "d" * L["NAME_MAX"]
    last = "e" * (L["PATH_MAX"] - 3 * (L["NAME_MAX"] + 1) - 4)
    down = f"mkdir {name}\ncd {name}\n" * 3 + f"mkdir {last}\ncd {last}\n"
    on = disk({"a.s": '        .include "b.s"\n', "c": PLAIN})
    typed = f"{down}cp /a.s a.s\ncp /c b.s\nasm a.s -o /out\n"
    assert "exit 1" not in said(shell, typed, on)


def source_tool(cache, git: str):
    """tools/detrytus-source with that cache, and a git that is this script."""
    (cache / "path").mkdir(parents=True)
    (cache / "path" / "git").write_text(f"#!/bin/sh\n{git}\n")
    (cache / "path" / "git").chmod(0o755)
    return subprocess.run(
        [sys.executable, ROOT / "tools" / "detrytus-source"],
        # As from a git hook, which has GIT_DIR set.
        env={
            "PATH": str(cache / "path"),
            "TRYLOBITE_CACHE": str(cache),
            "GIT_DIR": str(cache / "theirs"),
        },
        capture_output=True,
        text=True,
    )


def test_source_that_cannot_be_fetched_is_not_kept(tmp_path):
    rev = (ROOT / "detrytus.rev").read_text().strip()
    done = source_tool(
        tmp_path, 'case "$*" in *fetch*) echo no network >&2; exit 1;; esac'
    )
    assert done.returncode == 1
    assert done.stderr == f"no network\nno source of detrytus {rev}\n"
    assert [p.name for p in tmp_path.iterdir()] == ["path"]


def test_source_is_fetched_apart_from_the_callers_repository(tmp_path):
    done = source_tool(tmp_path, 'echo "dir: $GIT_DIR" >&2; exit 1')
    assert done.stderr.startswith("dir: \n")


def test_source_there_already_is_not_fetched_again(tmp_path):
    rev = (ROOT / "detrytus.rev").read_text().strip()
    (tmp_path / f"detrytus-{rev}").mkdir()
    done = source_tool(tmp_path, "exit 1")
    assert (done.returncode, done.stdout) == (0, f"{tmp_path}/detrytus-{rev}\n")
