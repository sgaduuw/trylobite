"""sort, diff, find and tar of bin/, run from the shell on a disk of
bin/. sort reads every line before it writes, so `sort -o f f` is safe;
diff's output is what Unix's diff says for the same files; tar's archives
are ustar, so Python's tarfile reads them and makes ones it takes."""

import io
import re
import tarfile

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem, L

FRUIT = "pear 3\napple 10\nfig 2\nApple 7\npear 3\nbanana -1\n"
TABLE = "b:2:x\na:10:y\nc:1:x\n"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


# 2023-11-14 22:13:20 UTC, a time for a file to keep.
WHEN = 1_700_000_000


def tree_disk(blocks: int = 150, **texts: str):
    """A disk of bin/ with a small tree, docs/ holding a.txt, b.md and
    sub/c.txt, beside the texts.

    150 blocks, bin_disk's default, whose system image the other tests
    build already. The file server keeps a reserve of min(27, blocks /
    27) free blocks that a write cannot take, and tar's extraction needs
    9 of the ordinary ones (main's measurement, 2026-12-02). With svcd and
    nologin in /sbin, and this tree, the disk starts with 38 free, 5 of
    them the reserve, 33 usable; 128 would leave 16 free, 12 usable
    (measured 2026-12-02)."""
    disk = bin_disk(blocks, **texts)
    fs = Filesystem.load(disk[0])
    fs.mkdir("docs")
    fs.write("docs/a.txt", "alpha\n")
    fs.write("docs/b.md", "# bee\n")
    fs.mkdir("docs/sub")
    fs.write("docs/sub/c.txt", "sea\n" * 300)  # over a record of 512
    fs.save(disk[0])
    return disk


def said(shell, typed: str, on=None, max_steps: int = 40_000_000) -> str:
    """What the shell printed between booting and its exit, without the
    kernel's lines."""
    result = run_image(
        shell,
        input=typed,
        disk=on or bin_disk(fruit=FRUIT, table=TABLE),
        max_steps=max_steps,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def output(shell, command: str, on=None) -> str:
    """What one command printed: the lines between it and the next prompt."""
    out = said(shell, command + "\n", on)
    _, _, rest = out.partition(f"$ {command}\n")
    return rest.removesuffix("$ \n")


# --- sort -----------------------------------------------------------------------


def test_sort_orders_by_code_point_and_keeps_every_line(shell):
    assert output(shell, "sort fruit") == (
        "Apple 7\napple 10\nbanana -1\nfig 2\npear 3\npear 3\n"
    )


def test_sort_options(shell):
    assert output(shell, "sort -r -u fruit") == (
        "pear 3\nfig 2\nbanana -1\napple 10\nApple 7\n"
    )
    # Folded, "apple 10" comes before "Apple 7": 1 before 7.
    assert output(shell, "sort -f fruit") == (
        "apple 10\nApple 7\nbanana -1\nfig 2\npear 3\npear 3\n"
    )
    # -k2 -n: by the second field's number; -1 first, 10 last.
    assert output(shell, "sort -n -k 2 fruit") == (
        "banana -1\nfig 2\npear 3\npear 3\nApple 7\napple 10\n"
    )
    assert output(shell, "sort -t: -k2,2n table") == "c:1:x\nb:2:x\na:10:y\n"
    # -u by a key keeps the first line of each key, in input order.
    assert output(shell, "sort -t : -u -k3 table") == "b:2:x\na:10:y\n"


def test_sort_is_a_filter_and_sorts_in_place(shell):
    on = bin_disk(fruit=FRUIT, table=TABLE)
    out = said(shell, "cat table | sort\nsort -o table table\ncat table\n", on)
    assert out == (
        "$ cat table | sort\na:10:y\nb:2:x\nc:1:x\n"
        "$ sort -o table table\n$ cat table\na:10:y\nb:2:x\nc:1:x\n$ \n"
    )


def test_sort_complains(shell):
    out = said(shell, "sort nothing\nsort -x\n")
    assert out == (
        "$ sort nothing\nsort: nothing: no such file or directory\nsh: exit 2\n"
        "$ sort -x\nusage: sort [-bfnru] [-t C] [-k N[,M]] [-o FILE] [FILE]...\n"
        "sh: exit 2\n$ \n"
    )


# --- diff -----------------------------------------------------------------------

OLD = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\n"
NEW = "a\nB\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\n"


def test_diff_says_nothing_for_the_same_file(shell):
    out = said(shell, "diff old old\n", bin_disk(old=OLD))
    assert out == "$ diff old old\n$ \n"


def test_diff_normal_output(shell):
    on = bin_disk(old="1\n2\n3\n4\n5\n", new="0\n1\n3\nthree\n5\n6\n")
    assert output(shell, "diff old new", on) == (
        "0a1\n> 0\n2d2\n< 2\n4c4\n< 4\n---\n> three\n5a6\n> 6\nsh: exit 1\n"
    )


def test_diff_unified_output(shell):
    on = bin_disk(old=OLD, new=NEW)
    # Two changes six lines apart or less share a hunk; these are nine
    # apart, so they are two.
    assert output(shell, "diff -u old new", on) == (
        "--- old\n+++ new\n"
        "@@ -1,5 +1,5 @@\n a\n-b\n+B\n c\n d\n e\n"
        "@@ -9,3 +9,4 @@\n i\n j\n k\n+l\nsh: exit 1\n"
    )


def test_diff_marks_a_last_line_without_newline(shell):
    on = bin_disk(old="x\ny", new="x\ny\n")
    assert output(shell, "diff old new", on) == (
        "2c2\n< y\n\\ No newline at end of file\n---\n> y\nsh: exit 1\n"
    )


def test_diff_reads_standard_input_and_complains(shell):
    on = bin_disk(old=OLD)
    out = said(shell, "cat old | diff - old\ndiff old\ndiff old gone\n", on)
    assert out == (
        "$ cat old | diff - old\n"
        "$ diff old\nusage: diff [-u] FILE1 FILE2\nsh: exit 2\n"
        "$ diff old gone\ndiff: gone: no such file or directory\nsh: exit 2\n$ \n"
    )


def lcs(a: list[str], b: list[str]) -> int:
    """The length of the longest common subsequence of two lists."""
    row = [0] * (len(b) + 1)
    for x in a:
        prev = 0
        for j, y in enumerate(b):
            prev, row[j + 1] = (
                row[j + 1],
                prev + 1 if x == y else max(row[j + 1], row[j]),
            )
    return row[-1]


def test_diff_finds_a_shortest_script_that_patches(shell):
    """A shuffled file against itself sorted: the lines taken away and
    put in are as few as the longest common subsequence allows, and
    applying the hunks gives the second file."""
    old = [f"{(i * 37) % 23}" for i in range(40)]
    new = sorted(old, key=int)
    on = bin_disk(old="\n".join(old) + "\n", new="\n".join(new) + "\n")
    out = output(shell, "diff old new", on)
    lines = out.splitlines()
    assert lines[-1] == "sh: exit 1"
    removed = [x[2:] for x in lines if x.startswith("< ")]
    added = [x[2:] for x in lines if x.startswith("> ")]
    assert len(removed) + len(added) == len(old) + len(new) - 2 * lcs(old, new)
    # Apply the script, from the last change back, as patch would.
    result = list(old)
    heads = [x for x in lines if re.fullmatch(r"[\d,]+[acd][\d,]+", x)]
    for head in reversed(heads):
        a, op, _ = re.fullmatch(r"([\d,]+)([acd])([\d,]+)", head).groups()
        a0, *a1 = map(int, a.split(","))
        a1 = a1[0] if a1 else a0
        body = lines[lines.index(head) + 1 :]
        put = [
            x[2:]
            for x in body[
                : next(
                    (
                        i
                        for i, x in enumerate(body)
                        if re.fullmatch(r"[\d,]+[acd][\d,]+|sh: .*", x)
                    ),
                    len(body),
                )
            ]
            if x.startswith("> ")
        ]
        if op == "a":
            result[a0:a0] = put
        else:
            result[a0 - 1 : a1] = put
    assert result == new


@pytest.mark.parametrize("gap", [6, 7])
def test_diff_joins_hunks_whose_context_touches(shell, gap):
    lines = [f"{i}\n" for i in range(30)]
    new = list(lines)
    new[8] = new[8 + gap + 1] = "new\n"
    on = bin_disk(old="".join(lines), new="".join(new))
    # `gap` lines alike are between the two changes: 2 * 3 of context.
    assert output(shell, "diff -u old new", on).count("@@ -") == gap - 5


def test_diff_with_an_empty_file(shell):
    on = bin_disk(empty="", two="x\ny")
    note = "\\ No newline at end of file\n"
    assert said(shell, "diff empty two\ndiff -u two empty\n", on) == (
        f"$ diff empty two\n0a1,2\n> x\n> y\n{note}sh: exit 1\n"
        f"$ diff -u two empty\n--- two\n+++ empty\n@@ -1,2 +0,0 @@\n-x\n-y\n{note}"
        "sh: exit 1\n$ \n"
    )


def test_diff_complains_of_both_files(shell):
    assert output(shell, "diff nope nada", bin_disk()) == (
        "diff: nope: no such file or directory\n"
        "diff: nada: no such file or directory\nsh: exit 2\n"
    )


def test_diff_tells_characters_past_a_byte_apart(shell):
    # \u01e9 is \u00e9 and 256: the same to a program that reads octets.
    on = bin_disk(old="\u00e9\n", new="\u01e9\n")
    assert output(shell, "diff old new", on) == (
        "1c1\n< \u00e9\n---\n> \u01e9\nsh: exit 1\n"
    )


def test_diff_fails_with_2_when_its_output_does(shell):
    # Descriptor 1 is a file open only to read. The same files need none.
    on = bin_disk(old="a\n", new="b\n")
    out = said(shell, "diff old new < old >&0\ndiff old old < old >&0\n", on)
    assert out == (
        "$ diff old new < old >&0\nsh: exit 2\n$ diff old old < old >&0\n$ \n"
    )


# --- find -----------------------------------------------------------------------


def test_find_walks_a_tree(shell):
    on = tree_disk(notes="n\n")
    assert output(shell, "find docs", on) == (
        "docs\ndocs/a.txt\ndocs/b.md\ndocs/sub\ndocs/sub/c.txt\n"
    )


def test_find_tests(shell):
    on = tree_disk(notes="n\n")
    out = said(
        shell,
        "find . -name '*.txt'\nfind docs -type d\nfind / -maxdepth 1 -type d\n"
        "find docs -name '[ab].*' -type f\nfind /bin -name 'f?nd'\n",
        on,
    )
    assert out == (
        "$ find . -name '*.txt'\n./docs/a.txt\n./docs/sub/c.txt\n"
        "$ find docs -type d\ndocs\ndocs/sub\n"
        "$ find / -maxdepth 1 -type d\n/\n/bin\n/dev\n/docs\n/sbin\n"
        "$ find docs -name '[ab].*' -type f\ndocs/a.txt\ndocs/b.md\n"
        "$ find /bin -name 'f?nd'\n/bin/find\n$ \n"
    )


def test_find_goes_deeper_than_its_descriptors(shell):
    """Ten directories deep, more than a program's nine descriptors."""
    disk = bin_disk()
    fs = Filesystem.load(disk[0])
    path = ""
    for i in range(10):
        path += f"d{i}/"
        fs.mkdir(path.rstrip("/"))
    fs.write(path + "end", "x\n")
    fs.save(disk[0])
    assert output(shell, "find d0 -name end", disk) == (
        "d0/d1/d2/d3/d4/d5/d6/d7/d8/d9/end\n"
    )


# Names for find's patterns, and what each pattern finds of them.
NAMES = ("a-b", "a[x", "aXbXb", "]z", "b.md")
PATTERNS = {
    "*b": ["a-b", "aXbXb"],
    "*X*b": ["aXbXb"],
    "*[X]b": ["aXbXb"],
    "**": list(NAMES),
    "a?b": ["a-b"],
    "a[x": ["a[x"],  # a [ with no ] is itself
    "a[a-]b": ["a-b"],  # a - at the end is one of the set
    "[!a]*": ["]z", "b.md"],
    "[^a]*": ["]z", "b.md"],
    "[]b]*": ["]z", "b.md"],  # a ] at the start is one of the set
    "[c-a]*": [],
    "a": [],
    "": [],
}


def test_find_patterns(shell):
    disk = bin_disk()
    fs = Filesystem.load(disk[0])
    fs.mkdir("d")
    for name in NAMES:
        fs.write(f"d/{name}", "")
    fs.save(disk[0])
    typed = "".join(f"find d -name '{p}' -type f\n" for p in PATTERNS)
    out = said(shell, typed, disk)
    found = [x.splitlines()[1:] for x in out.split("$ ")[1:-1]]
    want = [[f"d/{n}" for n in names] for names in PATTERNS.values()]
    assert [sorted(x) for x in found] == [sorted(x) for x in want]


def test_find_matches_characters_past_a_byte(shell):
    disk = bin_disk()
    fs = Filesystem.load(disk[0])
    fs.mkdir("d")
    for name in ("h\u20ac", "h\u00e9", "h\u01e9"):
        fs.write(f"d/{name}", "")
    fs.save(disk[0])
    out = said(shell, "find d -name 'h?'\nfind d -name '*\u00e9'\n", disk)
    first, second = out.split("$ ")[1:-1]
    assert len(first.splitlines()) == 4
    assert second.splitlines()[1:] == ["d/h\u00e9"]


def test_find_says_a_path_as_it_was_given(shell):
    typed = "find docs/ -name docs\nfind docs/sub/\nfind / -maxdepth 0 -name ''\n"
    assert said(shell, typed + "find ''\n", tree_disk()) == (
        "$ find docs/ -name docs\ndocs/\n"
        "$ find docs/sub/\ndocs/sub/\ndocs/sub/c.txt\n"
        "$ find / -maxdepth 0 -name ''\n/\n"
        "$ find ''\nfind: : no such file or directory\nsh: exit 1\n$ \n"
    )


@pytest.mark.parametrize(
    "args",
    [
        "-name",
        "-type",
        "-type x",
        "-type ''",
        "-maxdepth x",
        "-maxdepth 12345",
        "-name a b",
    ],
)
def test_find_refuses_what_it_does_not_know(shell, args):
    out = output(shell, f"find docs {args}", tree_disk())
    assert out.startswith("usage: find ") and out.endswith("sh: exit 2\n")


def test_find_goes_on_past_a_directory_it_may_not_read(shell):
    disk = tree_disk(programs=(ROOT / "tests" / "asuser.tst",))
    out = said(shell, "chmod 700 docs/sub\nasuser 7 7 /bin/find docs /bin/find\n", disk)
    assert out.endswith(
        "docs\ndocs/a.txt\ndocs/b.md\ndocs/sub\n"
        "find: docs/sub: permission denied\n/bin/find\nsh: exit 1\n$ \n"
    )


def test_find_stops_once_its_output_fails(shell):
    out = said(shell, "find numbers nope < numbers >&0\n", bin_disk(numbers="x\n"))
    assert out == "$ find numbers nope < numbers >&0\nsh: exit 1\n$ \n"
    # Nor does it walk on in silence: 20 walks of the disk take some 34
    # million steps.
    walks = "find" + " /" * 20 + " < numbers >&0\n"
    out = said(shell, walks, bin_disk(numbers="x\n"), max_steps=10_000_000)
    assert out.endswith("sh: exit 1\n$ \n")


def test_find_does_not_complain_after_its_output_failed(shell):
    # The directory's own path is not written yet when it cannot be read.
    disk = tree_disk(programs=(ROOT / "tests" / "asuser.tst",))
    typed = "chmod 700 docs/sub\nasuser 7 7 /bin/find docs/sub < docs/a.txt >&0\n"
    assert said(shell, typed, disk).endswith(">&0\nsh: exit 1\n$ \n")


def test_find_complains(shell):
    out = said(shell, "find nothing docs\nfind -size 3\n", tree_disk())
    assert out.startswith(
        "$ find nothing docs\nfind: nothing: no such file or directory\ndocs\n"
    )
    assert out.endswith(
        "sh: exit 1\n$ find -size 3\n"
        "usage: find [PATH]... [-name PATTERN] [-type f|d] [-maxdepth N]\n"
        "sh: exit 2\n$ \n"
    )


# --- tar ------------------------------------------------------------------------


def archive(fs: Filesystem, path: str) -> tarfile.TarFile:
    """The archive at path, its trytes as bytes, opened by Python."""
    trytes = fs.read_trytes(path)
    assert all(0 <= t < 256 for t in trytes)
    return tarfile.open(fileobj=io.BytesIO(bytes(trytes)))


def test_tar_makes_an_archive_any_tar_reads(shell):
    on = tree_disk(notes="some notes\n")
    out = said(shell, "tar cvf a.tar docs notes\n", on)
    assert out == (
        "$ tar cvf a.tar docs notes\n"
        "docs/\ndocs/a.txt\ndocs/b.md\ndocs/sub/\ndocs/sub/c.txt\nnotes\n$ \n"
    )
    fs = Filesystem.load(on[0])
    with archive(fs, "a.tar") as tar:
        assert tar.getnames() == [
            "docs",
            "docs/a.txt",
            "docs/b.md",
            "docs/sub",
            "docs/sub/c.txt",
            "notes",
        ]
        assert tar.getmember("docs/sub").isdir()
        assert tar.extractfile("docs/sub/c.txt").read() == b"sea\n" * 300
        assert tar.extractfile("notes").read() == b"some notes\n"
    assert len(fs.read_trytes("a.tar")) % 512 == 0


def test_tar_lists_and_extracts(shell):
    on = tree_disk(notes="some notes\n")
    fs = Filesystem.load(on[0])
    fs.chmod("docs/a.txt", 0o600)
    fs.chown("docs/a.txt", 5, 7)
    fs.utimes("docs/a.txt", WHEN, WHEN)
    fs.save(on[0])
    out = said(
        shell,
        "tar cf a.tar docs notes\ntar tvf a.tar\nmkdir out\ncd out\n"
        "tar xf ../a.tar\ncd ..\ndiff -u docs/sub/c.txt out/docs/sub/c.txt\n"
        "mkdir part\ncd part\ntar -x -v -f ../a.tar docs/sub\nfind .\n",
        on,
    )
    assert (
        "$ tar tvf a.tar\n"
        + (
            "d        0 docs/\n"
            "-        6 docs/a.txt\n"
            "-        6 docs/b.md\n"
            "d        0 docs/sub/\n"
            "-     1200 docs/sub/c.txt\n"
            "-       11 notes\n"
        )
        in out
    )
    assert "$ diff -u docs/sub/c.txt out/docs/sub/c.txt\n$ " in out
    assert out.endswith(
        "docs/sub/\ndocs/sub/c.txt\n"
        "$ find .\n.\n./docs\n./docs/sub\n./docs/sub/c.txt\n$ \n"
    )
    fs = Filesystem.load(on[0])
    assert fs.read("out/notes") == "some notes\n"
    assert fs.read("out/docs/b.md") == "# bee\n"
    # Each member keeps its mode, owner and time, and the mode and time
    # come back.
    with archive(fs, "a.tar") as tar:
        a = tar.getmember("docs/a.txt")
        assert (a.mode, a.uid, a.gid, a.mtime) == (0o600, 5, 7, WHEN)
    made = fs.stat("out/docs/a.txt")
    assert (made.mode, made.mtime.secs) == (0o600, WHEN)


def test_tar_writes_what_octal_cannot_hold_in_base_256(shell):
    """A uid, gid or time past its octal field (8**7 and 8**11) is written
    as GNU tar writes it, the first tryte 0x80 and the number after it,
    and what fits stays octal (#262)."""
    on = tree_disk()
    fs = Filesystem.load(on[0])
    fs.chown("docs/a.txt", 2**21, 2**32)
    fs.utimes("docs/a.txt", 2**34, 2**34)
    fs.save(on[0])
    said(shell, "tar cf a.tar docs\n", on)
    fs = Filesystem.load(on[0])
    with archive(fs, "a.tar") as tar:
        a = tar.getmember("docs/a.txt")
        assert (a.uid, a.gid, a.mtime) == (2**21, 2**32, 2**34)
        assert tar.getmember("docs/b.md").uid == 0
    trytes = fs.read_trytes("a.tar")
    header = trytes[512:1024]  # docs/a.txt's header; docs/'s is the first
    assert header[:10] == list(b"docs/a.txt")
    assert header[108] == 0x80 and header[116] == 0x80 and header[136] == 0x80
    assert bytes(header[100:107]) == b"0000644"  # a mode that fits, octal
    # docs/b.md's header, 1536 on (a.txt's data is 1024 to 1536): its gid fits
    assert bytes(trytes[1536 + 116 : 1536 + 124]) == b"0000000\0"


def test_tar_reads_base_256_numbers(shell):
    made = io.BytesIO()
    with tarfile.open(fileobj=made, mode="w", format=tarfile.GNU_FORMAT) as tar:
        info = tarfile.TarInfo("big")
        info.size = 3
        info.mtime = 2**34
        info.uid = 2**32
        tar.addfile(info, io.BytesIO(b"abc"))
    raw = bytearray(made.getvalue())
    raw[124:136] = b"\x80" + (3).to_bytes(11, "big")  # the size, in base 256
    raw[148:156] = b" " * 8
    raw[148:156] = b"%06o\0 " % sum(raw[:512])
    disk = with_archive(list(raw))
    out = said(shell, "tar tvf a.tar\ntar xf a.tar\n", disk)
    assert out == "$ tar tvf a.tar\n-        3 big\n$ tar xf a.tar\n$ \n"
    fs = Filesystem.load(disk[0])
    assert fs.read("big") == "abc"
    assert fs.stat("big").mtime.secs == 2**34


def test_tar_through_a_pipe_and_with_programs(shell):
    on = tree_disk()
    out = said(
        shell,
        "tar cf - docs/sub bin/hello | tar tf -\n"
        "tar cf p.tar bin/hello\nmkdir x\ncd x\ntar xf ../p.tar\n",
        on,
    )
    assert out.startswith(
        "$ tar cf - docs/sub bin/hello | tar tf -\n"
        "docs/sub/\ndocs/sub/c.txt\nbin/hello\n"
    )
    fs = Filesystem.load(on[0])
    assert fs.read_trytes("x/bin/hello") == fs.read_trytes("bin/hello")


def test_tar_refuses_a_base_256_size_past_a_word(shell):
    made = io.BytesIO()
    with tarfile.open(fileobj=made, mode="w", format=tarfile.GNU_FORMAT) as tar:
        tar.addfile(tarfile.TarInfo("x"))
    raw = bytearray(made.getvalue())
    raw[124:136] = b"\x80\x01" + bytes(10)  # 2**80, more than a word holds
    raw[148:156] = b" " * 8
    raw[148:156] = b"%06o\0 " % sum(raw[:512])
    disk = with_archive(list(raw))
    out = said(shell, "tar tf a.tar\n", disk)
    assert out == "$ tar tf a.tar\ntar: a.tar: not a tar archive\nsh: exit 2\n$ \n"


def test_tar_takes_an_archive_python_made(shell):
    disk = with_archive(
        ustar(("t/one", b"1\n"), ("t/deep/two", b"2" * 700), ("../escape", b"!"))
    )
    out = output(shell, "tar xf a.tar", disk)
    assert out == "tar: ../escape: member name contains '..'\nsh: exit 2\n"
    fs = Filesystem.load(disk[0])
    assert fs.read("t/one") == "1\n"
    assert fs.read("t/deep/two") == "2" * 700
    assert fs.lookup("escape") is None


def test_tar_leaves_out_the_archive_and_complains(shell):
    on = tree_disk()
    out = said(
        shell, "tar cf docs/in.tar docs\ntar tf docs/in.tar\ntar q\ntar xf gone\n", on
    )
    assert out == (
        "$ tar cf docs/in.tar docs\ntar: docs/in.tar: is the archive; not dumped\n"
        "$ tar tf docs/in.tar\n"
        "docs/\ndocs/a.txt\ndocs/b.md\ndocs/sub/\ndocs/sub/c.txt\n"
        "$ tar q\nusage: tar -c|-t|-x [-v] [-f ARCHIVE] [PATH]...\nsh: exit 2\n"
        "$ tar xf gone\ntar: gone: no such file or directory\nsh: exit 2\n$ \n"
    )


def ustar(*members, **fields) -> list[int]:
    """The trytes of an archive Python makes: (name, data) each, or a name
    alone for a directory, with the header's `fields` for all."""
    made = io.BytesIO()
    with tarfile.open(fileobj=made, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for member in members:
            name, data = (member, None) if isinstance(member, str) else member
            info = tarfile.TarInfo(name)
            info.type = tarfile.DIRTYPE if data is None else tarfile.REGTYPE
            info.size = len(data or b"")
            for field, value in fields.items():
                setattr(info, field, value)
            tar.addfile(info, io.BytesIO(data or b""))
    return list(made.getvalue())


def with_archive(trytes: list[int], **disk_of):
    disk = bin_disk(**disk_of)
    fs = Filesystem.load(disk[0])
    fs.write_trytes("a.tar", trytes)
    fs.save(disk[0])
    return disk


@pytest.mark.parametrize("size", [0, 1, 511, 512, 513, 6143, 6144, 6145, 13000])
def test_tar_keeps_a_file_of_any_size_whole(shell, size):
    # It moves 12 records, 6,144 trytes, at a time.
    text = "".join(chr(ord("a") + n % 26) for n in range(size))
    on = bin_disk(big=text)
    said(shell, "tar cf a.tar big\nmkdir x\ncd x\ntar xf ../a.tar\n", on)
    fs = Filesystem.load(on[0])
    with archive(fs, "a.tar") as tar:
        assert tar.extractfile("big").read() == text.encode()
    assert len(fs.read_trytes("a.tar")) == 512 * (1 + -(-size // 512) + 2)
    assert fs.read("x/big") == text


def test_tar_splits_a_long_name(shell):
    part = "n" * 27
    on = bin_disk()
    fs = Filesystem.load(on[0])
    path = ""
    for depth in range(5):
        path = f"{path}/{part}".lstrip("/")
        fs.mkdir(path)
        fs.write(f"{path}/f{depth}", f"{depth}\n")
    fs.save(on[0])
    typed = f"tar cf a.tar {part}\nmkdir x\ncd x\ntar xf ../a.tar\n"
    out = said(shell, typed, on)
    assert "tar:" not in out
    fs = Filesystem.load(on[0])
    with archive(fs, "a.tar") as tar:
        assert tar.extractfile(f"{path}/f4").read() == b"4\n"
    assert fs.read(f"x/{path}/f4") == "4\n"


@pytest.mark.parametrize(
    ("cut", "why", "kept"),
    [
        (300, "record", None),
        (512 + 100, "record", 100),
        (512 + 1024, "member", 1024),
        (512 + 3010, "record", 3000),  # in its padding
    ],
)
def test_tar_says_an_archive_is_cut_short(shell, cut, why, kept):
    # What there was of the member it ends in is taken out.
    on = with_archive(ustar(("f", b"x" * 3000))[:cut])
    out = output(shell, "tar xf a.tar", on)
    assert out == f"tar: a.tar: the archive ends inside a {why}\nsh: exit 2\n"
    fs = Filesystem.load(on[0])
    if kept is None:
        assert fs.lookup("f") is None
    else:
        assert fs.read("f") == "x" * kept


def test_tar_refuses_a_header_whose_checksum_is_wrong(shell):
    trytes = ustar(("one", b"1"), ("two", b"2"))
    trytes[1024] = ord("T")
    out = output(shell, "tar tf a.tar", with_archive(trytes))
    assert out == "one\ntar: a.tar: a header's checksum is wrong\nsh: exit 2\n"


def test_tar_takes_only_the_paths_asked_for(shell):
    # do and docs/a are the starts of names, not directories that hold them.
    members = ustar("docs", ("docs/a", b"a"), ("docs/ab", b"ab"), ("do", b"o"))
    on = with_archive(members)
    out = output(shell, "tar xvf a.tar docs/a/ do nothing", on)
    assert out == "docs/a\ndo\n"
    fs = Filesystem.load(on[0])
    assert fs.read("docs/a") == "a"
    assert fs.lookup("docs/ab") is None


def test_tar_does_one_thing_at_a_time(shell):
    on = with_archive(ustar(("f", b"f")))
    assert output(shell, "tar txf a.tar", on).startswith("usage: tar ")
    assert Filesystem.load(on[0]).lookup("f") is None


def test_tar_drops_a_leading_slash(shell):
    on = with_archive(ustar(("//x/y", b"y")))
    out = output(shell, "mkdir o; cd o; tar xvf ../a.tar; tar cvf b.tar //o/x/", on)
    assert out == "x/y\no/x/\no/x/y\n"
    fs = Filesystem.load(on[0])
    assert fs.read("o/x/y") == "y" and fs.lookup("x") is None


def test_tar_skips_what_is_no_file_or_directory(shell):
    trytes = ustar(("link", b""), type=tarfile.SYMTYPE)[:512] + ustar(("f", b"f"))
    on = with_archive(trytes)
    out = output(shell, "tar xf a.tar", on)
    assert out == "tar: link: not a file or directory; skipped\nsh: exit 2\n"
    fs = Filesystem.load(on[0])
    assert fs.read("f") == "f" and fs.lookup("link") is None


def test_tar_reads_the_headers_of_an_old_tar(shell):
    # No type but a 0: a directory is a name that ends with /.
    trytes = ustar("d", ("d/f", b"f"))
    for at in (0, 512):
        trytes[at + 156] = 0
        trytes[at + 148 : at + 156] = b" " * 8
        trytes[at + 148 : at + 156] = b"%06o\0 " % sum(trytes[at : at + 512])
    on = with_archive(trytes)
    assert output(shell, "tar xf a.tar; ls d", on) == "1 f\n"


def test_tar_goes_on_past_what_it_cannot_read(shell):
    out = said(shell, "tar cvf a.tar gone docs\ntar cf b.tar\n", tree_disk())
    assert out.startswith(
        "$ tar cvf a.tar gone docs\ntar: gone: no such file or directory\ndocs/\n"
    )
    assert out.endswith(
        "docs/sub/c.txt\nsh: exit 2\n$ tar cf b.tar\n"
        "tar: refusing to make an empty archive\nsh: exit 2\n$ \n"
    )


def test_tar_says_names_on_standard_error_when_the_archive_is_its_output(shell):
    on = tree_disk()
    out = output(shell, "tar cv docs/a.txt > a.tar; tar t < a.tar", on)
    assert out == "docs/a.txt\ndocs/a.txt\n"


def test_tar_closes_each_file_and_directory(shell):
    on = bin_disk()
    fs = Filesystem.load(on[0])
    for n in range(L["NDESC"] + 1):
        fs.mkdir(f"d{n}")
        fs.write(f"d{n}/f", "f")
    fs.save(on[0])
    typed = "tar cf a.tar d*\nmkdir x\ncd x\ntar xf ../a.tar\n"
    out = said(shell, typed, on, max_steps=100_000_000)
    assert "tar:" not in out
    assert Filesystem.load(on[0]).read(f"x/d{L['NDESC']}/f") == "f"


def test_tar_lists_a_member_before_the_next_one_comes(shell):
    # The archive has no end yet: tar waits for its next header.
    on = with_archive(ustar(("one", b"1"))[:1024])
    typed = "sh -c 'cat a.tar; sleep 20000000; echo late >&2' | tar t"
    assert output(shell, typed, on) == "one\nlate\n"


def test_tar_gives_a_directory_its_mode_and_time_back(shell):
    on = with_archive(ustar("d", mode=0o701, mtime=12345))
    assert output(shell, "tar xf a.tar", on) == ""
    d = Filesystem.load(on[0]).stat("d")
    assert (d.mode % 0o1000, d.mtime.secs) == (0o701, 12345)


def test_tar_keeps_the_checksum_of_a_name_past_latin_1_in_its_field(shell):
    # 81 trytes of 8,364 are past the 262,143 its six digits hold.
    name = "/".join(["\u20ac" * 27] * 3)
    on = bin_disk()
    fs = Filesystem.load(on[0])
    fs.mkdir(name[:27])
    fs.mkdir(name[:55])
    fs.write(name, "x\n")
    fs.save(on[0])
    out = said(shell, "tar cf a.tar \u20ac*\ntar tf a.tar\n", on)
    assert out.endswith(f"$ tar tf a.tar\n{name[:28]}\n{name[:56]}\n{name}\n$ \n")


def test_tar_says_a_write_that_fails_and_goes_on(shell):
    on = with_archive(
        ustar(("big", b"b" * 19_000), ("small", b"s")),
        programs=(ROOT / "tests/fill.tst",),
    )
    typed = "touch big small\nfill /fill\ntar xvf a.tar\n"
    assert said(shell, typed, on).endswith(
        "big\ntar: big: no space left\nsmall\nsh: exit 2\n$ \n"
    )
    assert Filesystem.load(on[0]).read("small") == "s"


@pytest.mark.parametrize(
    ("mode", "old", "got"),
    [
        (b"0100600", "old", 0o600),
        (b"0100666", None, 0o666),
        (b"0104755", None, 0o4755),
    ],
)
def test_tar_takes_the_permissions_of_a_mode_with_the_type_in_it(shell, mode, old, got):
    # Some archivers put a file's type in its mode, above the permissions.
    raw = ustar(("f", b"f"))
    raw[100:108] = mode + b"\0"
    raw[148:156] = b" " * 8
    raw[148:156] = b"%06o\0 " % sum(raw[:512])
    on = with_archive(raw)
    if old:
        fs = Filesystem.load(on[0])
        fs.write("f", old)
        fs.save(on[0])
    assert output(shell, "tar xf a.tar", on) == ""
    assert Filesystem.load(on[0]).stat("f").mode == got


def test_tar_says_a_failed_write_of_a_member_cut_short(shell):
    on = with_archive(
        ustar(("big", b"b" * 19_000))[: 512 + 1024 * 9],
        programs=(ROOT / "tests/fill.tst",),
    )
    out = said(shell, "touch big\nfill /fill\ntar xf a.tar\n", on)
    assert out.endswith(
        "tar: big: no space left\n"
        "tar: a.tar: the archive ends inside a member\nsh: exit 2\n$ \n"
    )


def test_tar_gives_the_whole_mode_back(shell):
    # Past what the umask lets a new file or directory have.
    on = with_archive(ustar("d", ("f", b"f"), mode=0o4777))
    assert output(shell, "tar xf a.tar", on) == ""
    fs = Filesystem.load(on[0])
    assert (fs.stat("d").mode, fs.stat("f").mode) == (0o4777, 0o4777)


def test_tar_adds_setgid_only_to_a_directory_whose_header_has_none(shell):
    on = with_archive(ustar("d", mode=0o2755)[:512] + ustar(("f", b"f"), mode=0o644))
    typed = "mkdir o; chmod 2777 o; cd o; touch f; chmod 2755 f; tar xf ../a.tar"
    assert output(shell, typed, on) == ""
    fs = Filesystem.load(on[0])
    assert (fs.stat("o/d").mode, fs.stat("o/f").mode) == (0o2755, 0o644)


def test_tar_says_when_its_listing_cannot_be_written(shell):
    names = [(f"{n:02}" + "n" * 97, b"") for n in range(60)]
    on = with_archive(ustar(*names), programs=(ROOT / "tests/fill.tst",))
    out = said(shell, "touch l\nfill /fill\ntar tf a.tar > l\n", on)
    assert out.endswith("> l\ntar: a.tar: no space left\nsh: exit 2\n$ \n")


@pytest.mark.parametrize("cut", [512 + 1024, None])
def test_tar_gives_no_setuid_to_part_of_a_file(shell, cut):
    on = with_archive(ustar(("f", b"x" * 3000), mode=0o4755)[:cut])
    output(shell, "tar xf a.tar", on)
    want = 0o755 if cut else 0o4755
    assert Filesystem.load(on[0]).stat("f").mode == want
