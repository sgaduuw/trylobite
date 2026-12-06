"""The program cache (tools/fs.built): a program built before is reused
only while nothing it is built from has changed. tools/fs.py put (and so
`make`) and the tests share it."""

import pytest

from tools import fs

SOURCE = """\
        .include "{layout}"
        .section disk, V_USER, V_USER
        .gp   USER_GP
        li    a0, SYS_EXIT
        li    a1, {code}
        sys
"""


def source_text(code: int) -> str:
    return SOURCE.format(layout=fs.LAYOUT, code=code)


@pytest.fixture
def tree(tmp_path, monkeypatch):
    """A repository in miniature, with a cache of its own: bin/tiny/main.s,
    a lib/ and a rust-toolchain.toml to change."""
    root = tmp_path / "repo"
    (root / "bin" / "tiny").mkdir(parents=True)
    (root / "lib").mkdir()
    (root / "bin" / "tiny" / "main.s").write_text(source_text(1))
    (root / "lib" / "part.s").write_text("; a part\n")
    (root / "rust-toolchain.toml").write_text("one\n")
    monkeypatch.setattr(fs, "ROOT", root)
    monkeypatch.setattr(fs, "CACHE", tmp_path / "cache")
    return root


def forbid_assembling(monkeypatch):
    def refuse(source):
        raise AssertionError(f"assembled {source} though it was built before")

    monkeypatch.setattr(fs, "assemble", refuse)


def test_a_program_built_before_is_not_built_again(tree, monkeypatch):
    first = fs.built(tree / "bin" / "tiny" / "main.s")
    forbid_assembling(monkeypatch)
    assert fs.built(tree / "bin" / "tiny" / "main.s") == first


@pytest.mark.parametrize(
    "change",
    [
        lambda root: (root / "bin" / "tiny" / "main.s").write_text(source_text(2)),
        lambda root: (root / "bin" / "tiny" / "part.s").write_text("; a part\n"),
        lambda root: (root / "lib" / "part.s").write_text("; another part\n"),
        lambda root: (root / "lib" / "new.s").write_text("; a new part\n"),
        lambda root: (root / "rust-toolchain.toml").write_text("two\n"),
    ],
    ids=[
        "its source",
        "a file of its directory",
        "a library",
        "a new library file",
        "the toolchain",
    ],
)
def test_a_changed_input_builds_the_program_again(tree, monkeypatch, change):
    source = tree / "bin" / "tiny" / "main.s"
    stale = fs.built(source)
    change(tree)
    built = []
    real = fs.assemble
    monkeypatch.setattr(fs, "assemble", lambda s: built.append(s) or real(s))
    fresh = fs.built(source)
    assert built == [source]
    if source.read_text() != source_text(1):
        assert fresh != stale  # the new source's program, not the old one's


def test_a_different_detrytus_builds_the_program_again(tree, monkeypatch):
    source = tree / "bin" / "tiny" / "main.s"
    fs.built(source)
    monkeypatch.setattr(fs, "_detrytus_digest", lambda: b"another detrytus")
    built = []
    real = fs.assemble
    monkeypatch.setattr(fs, "assemble", lambda s: built.append(s) or real(s))
    fs.built(source)
    assert built == [source]


def test_put_of_a_program_of_bin_uses_the_cache(tree, monkeypatch):
    """The disk `make` builds holds the same program, from the cache."""
    source = tree / "bin" / "tiny" / "main.s"
    uncached = fs.Filesystem.new(20)
    fs.put(uncached, source)
    forbid_assembling(monkeypatch)  # the cache has it now, if put kept it
    cached = fs.Filesystem.new(20)
    fs.put(cached, source)
    assert cached.read_trytes("bin/tiny") == uncached.read_trytes("bin/tiny")


def test_put_of_a_program_elsewhere_is_built_each_time(tree, monkeypatch):
    """Only bin/ and sbin/ are what the key covers: any other file may
    include things it does not."""
    other = tree.parent / "other.s"
    other.write_text(source_text(3))
    built = []
    real = fs.assemble
    monkeypatch.setattr(fs, "assemble", lambda s: built.append(s) or real(s))
    for _ in range(2):
        fs.put(fs.Filesystem.new(20), other)
    assert built == [other, other]


def test_a_source_changed_while_it_builds_is_not_kept_under_its_old_key(
    tree, monkeypatch
):
    """An edit that lands during a build is the program of neither
    source: it must not come back when the edit is undone."""
    source = tree / "bin" / "tiny" / "main.s"
    real = fs.assemble

    def edited_meanwhile(path):
        path.write_text(source_text(2))
        return real(path)

    monkeypatch.setattr(fs, "assemble", edited_meanwhile)
    fs.built(source)
    monkeypatch.setattr(fs, "assemble", real)
    source.write_text(source_text(1))
    assert fs.built(source) == fs.program_file(real(source))
