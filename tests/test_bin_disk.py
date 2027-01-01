"""bin_disk's disk is what building it file by file makes (the reference
below is that construction), however it is made."""

from pathlib import Path

import pytest

from tests import kernel
from tools.fs import Filesystem


def tree(made: Filesystem, path: str = "/") -> dict:
    """Every path under path with what a program can see of it: type,
    mode, owner and contents (not times, which are the host's clock)."""
    found = {}
    for name, node in made.listdir(path):
        full = f"{path.rstrip('/')}/{name}"
        found[full] = (node.is_dir, node.mode, node.uid, node.gid)
        if node.is_dir:
            found.update(tree(made, full))
        else:
            found[full] += (tuple(made.read_trytes(full)),)
    return found


def reference(blocks: int, programs: tuple[Path, ...], texts: dict[str, str]):
    """The disk as bin_disk made it before it kept a template."""
    made = Filesystem.new(blocks)
    made.mkdir("bin")
    made.mkdir("sbin")
    for source in kernel.bin_sources():
        made.write_trytes(kernel.disk_path(source), kernel.built(source))
    for source in programs:
        made.write_trytes(f"bin/{source.stem}", kernel.built(source))
    for name, text in texts.items():
        made.write(name, text)
    return made


@pytest.mark.parametrize(
    ("blocks", "programs", "texts"),
    [
        (150, (), {}),
        (300, (), {"notes": "hello\n", "log": "a\nb\n"}),
        (150, (kernel.ROOT / "tests" / "tstargs.tst",), {"notes": "x\n"}),
    ],
    ids=["default", "bigger with texts", "with a test program"],
)
def test_bin_disk_holds_what_building_it_file_by_file_makes(blocks, programs, texts):
    path, count = kernel.bin_disk(blocks, programs, **texts)
    assert count == blocks
    got = Filesystem.load(path)
    want = reference(blocks, programs, texts)
    assert tree(got) == tree(want)
    assert got.free_blocks() == want.free_blocks()
    got.check()


def test_a_disk_is_not_changed_by_the_one_before_it():
    kernel.bin_disk(150, (), notes="the first\n")
    path, _ = kernel.bin_disk(150)
    assert "/notes" not in tree(Filesystem.load(path))
    other, _ = kernel.bin_disk(150, (kernel.ROOT / "tests" / "tstargs.tst",))
    plain, _ = kernel.bin_disk(150)
    assert "/bin/tstargs" in tree(Filesystem.load(other))
    assert "/bin/tstargs" not in tree(Filesystem.load(plain))


def test_a_test_disks_passwords_are_hashed_with_few_rounds():
    # Every login in the emulator pays the hash's own rounds, so disks made
    # for tests keep them few; one that asks for more gets them.
    path, _ = kernel.bin_disk(150, passwords={"ada": "secret"}, users=True)
    shadow = Filesystem(path.read_bytes()).read("etc/shadow")
    ada = next(x for x in shadow.splitlines() if x.startswith("ada:"))
    assert ada.split("$")[2] == str(kernel.TEST_PASSWORD_ROUNDS)
    path, _ = kernel.bin_disk(
        150, passwords={"ada": "secret"}, password_rounds=1000, users=True
    )
    shadow = Filesystem(path.read_bytes()).read("etc/shadow")
    assert "$pbkdf2-sha256$1000$" in shadow
