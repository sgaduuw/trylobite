"""Programs written in Tryst: tools/fs.py builds one from its .tst file,
lib/tryst-start.s and tryst/trystd, and the guest runs it as any other."""

import os
import re
import shutil

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_files import L
from tools import fs

ARGS = ROOT / "tests" / "tstargs.tst"
PANIC = ROOT / "tests" / "tstpanic.tst"
HEAP = ROOT / "tests" / "tstheap.tst"
NAME = ROOT / "tests" / "tstname.tst"
SERVE = ROOT / "tests" / "tstserve.tst"
SPOOF = ROOT / "tests" / "tstspoof.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, on, max_steps: int = 25_000_000, **machine) -> str:
    """What the shell printed between booting and its exit, without the
    kernel's lines."""
    result = run_image(shell, input=typed, disk=on, max_steps=max_steps, **machine)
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


# A Rust function with an index that is always out of bounds, and the program
# that calls it.
RUST_PANIC = """\
#![no_std]
#[unsafe(no_mangle)]
pub extern "C" fn tst_past(at: *const u8, n: usize) -> usize {
    // SAFETY: the caller's n trytes.
    let s = unsafe { core::slice::from_raw_parts(at, n) };
    s[n].into()
}
#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    loop {}
}
"""
CALLS_IT = """\
extern fn tst_past(s: [Tryte]) -> Word;
pub fn run(argc: Word, argv: Word) -> Word {
    // SAFETY: it reads only what it is lent.
    unsafe { tst_past("abc") }
}
"""


def test_a_panic_in_linked_rust_ends_the_program(shell, tmp_path, monkeypatch):
    # By lib/tryst-rust.s's abort, which the translated panic calls.
    rust, source = tmp_path / "past.rs", tmp_path / "tstpast.tst"
    rust.write_text(RUST_PANIC)
    source.write_text(CALLS_IT)
    disk, blocks = bin_disk()  # first: its programs need the cryptography
    monkeypatch.setattr(fs, "TRYST_RUST", rust)
    made = fs.Filesystem.load(disk)
    made.write_trytes("/bin/tstpast", fs.program_file(fs.assemble(source)))
    made.save(disk)
    code = fs.L["RUST_PANIC"]
    assert said(shell, "tstpast\n", (disk, blocks)) == (
        f"$ tstpast\nsh: exit {code}\n$ \n"
    )


# Two runs of bytes, how many of them memcmp compares, and what it says: the
# difference of the first two that differ, an i32 held as its unsigned value.
COMPARED = [
    ([1, 2, 3], [1, 2, 3], 3, 0),
    ([1, 9, 9], [1, 2, 99], 3, 7),  # the first that differs, not the last
    ([1, 2, 99], [1, 9, 9], 3, 2**32 - 7),
    ([1, 2, 4], [1, 2, 3], 3, 1),  # the last of them
    ([1, 2, 4], [1, 2, 3], 2, 0),  # and none past it
    ([1], [2], 0, 0),
    ([0] * 15 + [1], [0] * 16, 16, 1),
    ([255], [0], 1, 255),  # a byte has no sign
    ([0], [255], 1, 2**32 - 255),
]


def test_memcmp_for_linked_rust_says_which_is_lower(shell, tmp_path):
    # lib/tryst-rust.s's, called as the translated code calls it. Rust here
    # only asks it what is equal, so no program would show a wrong order. The
    # exit code is the number of the first case that it gets wrong.
    lines = [
        f'.include "{fs.LAYOUT}"',
        ".section program, V_USER, V_USER",
        ".gp USER_GP",
    ]
    for i, (_, _, n, want) in enumerate(COMPARED, 1):
        lines += [f"la a0, x{i}", f"la a1, y{i}", f"li a2, {n}", "call memcmp"]
        lines += [f"li t0, {want}", f"li a1, {i}", "bne a0, t0, out"]
    lines += ["li a1, 0", "out: li a0, SYS_EXIT", "sys"]
    lines.append(f'.include "{ROOT / "lib" / "tryst-rust.s"}"')
    for i, (a, b, _, _) in enumerate(COMPARED, 1):
        lines += [f"x{i}: .tryte {', '.join(map(str, a))}"]
        lines += [f"y{i}: .tryte {', '.join(map(str, b))}"]
    source = tmp_path / "compare.s"
    source.write_text("\n".join(lines) + "\n")
    on = bin_disk()
    made = fs.Filesystem.load(on[0])
    made.write_trytes("/bin/compare", fs.program_file(fs.assemble(source)))
    made.save(on[0])
    assert said(shell, "compare\n", on) == "$ compare\n$ \n"


def test_a_program_grows_its_heap_and_frees_it(shell):
    # 12 rounds of 27 pages: 324, on a machine of 243.
    assert said(shell, "tstheap free\n", bin_disk(programs=(HEAP,))) == (
        f"$ tstheap free\n{12 * (sum(range(27)) + 27 * 7)}\n$ \n"
    )


def test_out_of_memory_is_said_and_ends_the_program(shell):
    on = bin_disk(programs=(HEAP,))
    code = fs.L["RUST_PANIC"]
    assert said(shell, "tstheap full > out\ncat out\n", on) == (
        f"$ tstheap full > out\nout of memory\nsh: exit {code}\n$ cat out\n$ \n"
    )


def test_the_print_forms_write_output_and_errors_apart(shell):
    on = bin_disk(programs=(HEAP,))
    out = said(shell, "tstheap say > out 2> err\n", on)
    assert out == "$ tstheap say > out 2> err\n$ \n"
    made = fs.Filesystem.load(on[0])
    assert made.read("out") == "  -42|h\u00e9 7\n"
    assert made.read("err") == "to the errors\n"


def test_a_program_without_a_heap_carries_none(tmp_path):
    """Only a program that calls them has the heap's and the print forms'
    system calls, the one that answers in more than a0, and the Rust that
    hashes passwords: the rest stay as small as they were."""

    def parts(source):
        binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
        host = fs.tryst_host(binary, source, tmp_path)
        return [
            name
            for name in ("tryst-brk.s", "tryst-write.s", "tryst-sys2.s", "tryst-rust.s")
            if name in host.read_text()
        ]

    assert parts(HEAP) == ["tryst-brk.s", "tryst-write.s"]
    assert parts(ROOT / "bin/dmesg/main.tst") == ["tryst-sys2.s"]
    assert "tryst-rust.s" in parts(ROOT / "bin/su/main.tst")
    assert parts(ARGS) == []
    assert parts(ROOT / "bin/hello/main.tst") == []


def test_a_program_is_built_again_when_trystd_changes(monkeypatch):
    before = fs.build_key(ARGS)
    library = ROOT / "tryst" / "trystd" / "lib.tst"
    real = type(library).read_bytes

    def changed(path):
        return real(path) + (b"\n" if path == library else b"")

    monkeypatch.setattr(type(library), "read_bytes", changed)
    assert fs.build_key(ARGS) != before


def test_what_is_generated_beside_the_sources_is_no_input_of_a_program():
    tryfs, crates = ROOT / "tryst" / "tryfs", ROOT / "crates"
    for made in ("tests.dti", "layout.tst", "layout.7.tmp", "escape-tst"):
        assert fs.generated(tryfs / made), made
    assert fs.generated(crates / "trynum" / "Cargo.lock")
    for source in (tryfs / "lib.tst", crates / "trycrypto" / "Cargo.lock"):
        assert source.is_file() and not fs.generated(source), source


def test_a_build_key_leaves_out_what_is_generated(monkeypatch):
    library = ROOT / "tryst" / "trystd" / "lib.tst"
    before = fs.build_key(ARGS)
    monkeypatch.setattr(fs, "generated", lambda file: file == library)
    assert fs.build_key(ARGS) != before


def test_a_file_below_a_program_in_no_directory_of_its_own_is_not_read(tmp_path):
    source = tmp_path / "a.tst"
    source.write_text("pub fn run(argc: Word, argv: Word) -> Word {\n    0\n}\n")
    (tmp_path / "old").mkdir()
    (tmp_path / "old" / "n.tst").write_bytes(b"// caf\xe9\n")
    fs.assemble(source)


def test_ci_keeps_programs_by_every_input():
    ci = (ROOT / ".github" / "workflows" / "ci.yml").read_text()
    keys = re.findall(r"key: programs-.*hashFiles\((.*)\)", ci)
    assert keys
    for key in keys:
        for name in fs._BUILD_INPUTS:
            assert f"'{name}/**'" in key or f"'{name}'" in key, name


def test_a_program_that_does_not_compile_says_where(tmp_path):
    source = tmp_path / "bad.tst"
    source.write_text("pub fn run(argc: Word, argv: Word) -> Word {\n    nope\n}\n")
    with pytest.raises(fs.FsError, match=r"bad\.tst:2: .*nope"):
        fs.assemble(source)


# --- the programs of bin/ -----------------------------------------------------


def typed_long(name: str, text: str) -> str:
    """Shell lines that set variable `name` to `text`, 60 trytes a line: a
    line typed at the console is shorter than some words these tests need."""
    parts = [text[i : i + 60] for i in range(0, len(text), 60)]
    return "".join(f"{name}=${{{name}}}{part}\n" for part in parts)


PORTED = (
    "bin/chmod",
    "bin/chown",
    "bin/cp",
    "bin/date",
    "bin/df",
    "bin/diff",
    "bin/dmesg",
    "bin/echo",
    "bin/fail",
    "bin/fetch",
    "bin/find",
    "bin/free",
    "bin/grep",
    "bin/head",
    "bin/hello",
    "bin/host",
    "bin/id",
    "bin/kill",
    "bin/less",
    "bin/login",
    "bin/ls",
    "bin/mandel",
    "bin/mv",
    "bin/nc",
    "bin/passwd",
    "bin/ping",
    "bin/printenv",
    "bin/ps",
    "bin/sh",
    "bin/sleep",
    "bin/sort",
    "bin/spin",
    "bin/stat",
    "bin/stty",
    "bin/su",
    "bin/tar",
    "bin/tee",
    "bin/top",
    "bin/touch",
    "bin/uname",
    "bin/upper",
    "bin/uptime",
    "bin/vi",
    "bin/wc",
    "bin/whoami",
    "bin/xargs",
    "sbin/dhcp",
    "sbin/fsck",
    "sbin/ifconfig",
    "sbin/nologin",
    "sbin/ntpctl",
    "sbin/ntpd",
    "sbin/nulld",
    "sbin/randomd",
    "sbin/zerod",
)
CHUNK = 243  # trytes tryst/trystd/io.tst reads and writes at a time


@pytest.mark.parametrize("name", PORTED)
def test_the_program_on_the_disk_is_the_tryst_one(name):
    # The tests run what this names.
    home = (ROOT / name).parent
    assert ROOT / name / "main.tst" in fs.program_sources(home)


def test_every_error_has_words_of_its_own():
    text = (ROOT / "tryst/trystd/error.tst").read_text()
    said = dict(re.findall(r'^ +(E_\w+) => o\.write\("([^"]+)"\)', text, re.M))
    assert {L[name] for name in said} == {
        n for name, n in L.items() if name.startswith("E_")
    }
    assert len({*said.values(), "system error"}) == len(said) + 1


@pytest.mark.parametrize("length", [1, CHUNK - 2, CHUNK - 1, CHUNK, 2 * CHUNK + 5])
def test_echo_writes_a_line_of_any_length_whole(shell, length):
    # The newline is the last of a chunk, or the first of the next.
    text = "".join(chr(ord("a") + n % 26) for n in range(length))
    on = bin_disk()
    out = said(shell, typed_long("T", text) + "echo $T > out\n", on)
    assert "sh: exit" not in out
    assert fs.Filesystem.load(on[0]).read("out") == text + "\n"


def test_echo_says_what_is_past_ascii(shell):
    on = bin_disk()
    said(shell, "echo h\u00e9 \u20ac > out\n", on)
    assert fs.Filesystem.load(on[0]).read("out") == "h\u00e9 \u20ac\n"


def test_echo_fails_when_its_output_does(shell):
    # Descriptor 1 is a file open only to read: the write is refused.
    out = said(shell, "echo a < notes >&0\n", bin_disk(notes="x\n"))
    assert out == "$ echo a < notes >&0\nsh: exit 1\n$ \n"


def test_a_write_that_takes_nothing_is_an_error_not_a_loop(shell):
    # Only zerodev's first write takes nothing: the rest of a line longer
    # than one write would go, and must not hide that its start did not.
    zerodev = ROOT / "tests" / "zerodev.tst"
    on = bin_disk(etc_init="device null /bin/zerodev\n", programs=(zerodev,))
    typed = typed_long("T", "x" * (CHUNK + 5))
    typed += "echo $T > /dev/null\necho ended $?\necho a > /dev/null\necho then $?\n"
    out = said(shell, typed + "exit\n", on)
    assert "\nended 1\n" in out
    assert "\nthen 0\n" in out


def test_a_write_cut_at_a_blocks_end_goes_on(shell):
    # The file server writes to the end of a block and says how much; the
    # "ab" before puts the ends of head's writes out of step with blocks'.
    text = "".join(f"line {n}\n" for n in range(3000))
    on = bin_disk(notes=text)
    said(shell, "echo ab > z\nhead -n 3000 notes >> z\n", on)
    assert fs.Filesystem.load(on[0]).read("z") == "ab\n" + text


def test_each_file_is_closed(shell):
    many = "a " * (fs.L["NDESC"] + 1)
    on = bin_disk(a="x\n")
    # Measured 2026-12-27 (#234, detrytus eaed8c1), at 3 harts: 22,230,419
    # steps, and 25,501,211 with checks, past said's 25,000,000. Some 18%
    # over the second, so a path grown much dearer still fails here.
    out = said(
        shell,
        f"wc {many}> z\nhead {many}> z\ntouch {many}\n",
        on,
        max_steps=30_000_000,
    )
    assert "sh: exit" not in out


@pytest.mark.parametrize(
    "text",
    [
        "",
        "a",
        "a b",
        "x" * CHUNK,
        "x" * (CHUNK + 1),
        "ab " * CHUNK,
        "a\tb\n",
        "h\u00e9 \u20ac\n",
    ],
)
def test_wc_counts_across_reads(shell, text):
    counts = f"{text.count(chr(10))} {len(text.split())} {len(text)}"
    assert said(shell, "wc notes\nwc < notes\n", bin_disk(notes=text)) == (
        f"$ wc notes\n{counts} notes\n$ wc < notes\n{counts}\n$ \n"
    )


def test_wc_reads_again_after_a_stop_cut_its_read_short(shell):
    # In the background it may not read the console: SIGTTIN stops it and
    # its read ends with E_INTR (tryst/consd). lib/tryst-sys.s
    # makes it again from kept registers, as the call's own come back
    # changed; without that wc gives up with exit 1.
    out = said(shell, "wc &\nwait\nfg\none two\n", bin_disk())
    assert "stopped  wc\n" in out
    assert "\n1 2 8\n" in out


def test_wc_says_why_it_cannot_read(shell):
    assert said(shell, "wc bin\n", bin_disk()) == (
        "$ wc bin\nwc: bin: is a directory\nsh: exit 1\n$ \n"
    )


@pytest.mark.parametrize("past", [0, 1])
def test_a_path_past_the_longest_is_refused_by_name(shell, past):
    # Whole, though the complaint is longer than what is written at once.
    path = "./" * 100 + "p" * (fs.L["PATH_MAX"] + past - 200)
    on = bin_disk()
    said(shell, typed_long("P", path) + "wc $P 2> err\n", on)
    why = "name too long" if past else "no such file or directory"
    assert fs.Filesystem.load(on[0]).read("err") == f"wc: {path}: {why}\n"


@pytest.mark.parametrize("before", [CHUNK - 1, CHUNK])
def test_head_stops_at_a_newline_on_either_side_of_a_read(shell, before):
    on = bin_disk(notes="x" * before + "\nsecond\n")
    said(shell, "head -n 1 notes > out\n", on)
    assert fs.Filesystem.load(on[0]).read("out") == "x" * before + "\n"


def test_head_takes_at_most_nine_digits(shell):
    usage = "usage: head [-n N] [FILE]...\nsh: exit 1\n"
    typed = ["head -n 999999999 notes", "head -n 1234567890 notes", "head -n", "head -"]
    assert said(shell, "\n".join(typed) + "\n", bin_disk(notes="a\n")) == (
        f"$ {typed[0]}\na\n$ {typed[1]}\n{usage}$ {typed[2]}\n{usage}"
        f"$ {typed[3]}\n{usage}$ \n"
    )


def test_a_file_head_cannot_open_leaves_no_blank_line(shell):
    assert said(shell, "head nope a b\n", bin_disk(a="1\n", b="2\n")) == (
        "$ head nope a b\nhead: nope: no such file or directory\n"
        "==> a <==\n1\n\n==> b <==\n2\nsh: exit 1\n$ \n"
    )


def test_an_empty_argument_is_a_name_there_is_no_file_of(shell):
    # It has no first tryte to look for a dash in.
    typed = "head ''\nwc ''\ntouch ''\nchmod 600 ''\n"
    why = "no such file or directory\nsh: exit 1\n"
    assert said(shell, typed, bin_disk()) == (
        f"$ head ''\nhead: : {why}$ wc ''\nwc: : {why}"
        f"$ touch ''\ntouch: : {why}$ chmod 600 ''\nchmod: : {why}$ \n"
    )


def test_touch_sets_the_time_and_keeps_what_is_there(shell):
    on = bin_disk(notes="kept\n")
    before = fs.Filesystem.load(on[0]).stat("notes")
    assert before.mtime.secs < 1_800_000_000
    result = run_image(
        shell,
        input="touch notes new\n",
        disk=on,
        max_steps=25_000_000,
        clock=1_800_000_000,
    )
    assert "sh: exit" not in result.console
    after = fs.Filesystem.load(on[0])
    assert after.read("notes") == "kept\n"
    assert after.read("new") == ""
    for name in ("notes", "new"):
        node = after.stat(name)
        assert 0 <= node.mtime.secs - 1_800_000_000 < 60
        assert 0 <= node.atime.secs - 1_800_000_000 < 60


@pytest.mark.parametrize(
    "typed", ["hello", "find", "less", "printenv", "printenv HOME", "uname", "upper"]
)
def test_a_program_whose_output_fails_exits_with_1(shell, typed):
    # As echo above: descriptor 1 is a file open only to read.
    out = said(shell, f"{typed} < notes >&0\n", bin_disk(notes="x\n"))
    assert out == f"$ {typed} < notes >&0\nsh: exit 1\n$ \n"


def test_nologin_says_so_and_fails(shell):
    assert said(shell, "nologin\n", bin_disk()) == (
        "$ nologin\nThis account is currently not available.\nsh: exit 1\n$ \n"
    )


def test_upper_changes_a_to_z_alone(shell):
    # What is next to a and z, and letters past ASCII, stay as they are:
    # \u0161 too, which is an a (97) when cut to a byte.
    text = "`az{ @AZ[ h\u00e9 \u20ac \u0161 09\n"
    text += "x" * (2 * CHUNK) + "z"  # over two reads, no newline at the end
    on = bin_disk(notes=text)
    said(shell, "upper < notes > out\n", on)
    want = "`AZ{ @AZ[ H\u00e9 \u20ac \u0161 09\n" + "X" * (2 * CHUNK) + "Z"
    assert fs.Filesystem.load(on[0]).read("out") == want


def test_printenv_takes_a_whole_name_and_a_whole_value(shell):
    # A name is what comes before the first =, so A=1 is none; AB and an
    # empty name are not A; and a missing one does not stop the rest.
    typed = "export A='1=2 =' ABC=no\nprintenv A=1 AB '' A\nprintenv ABC\n"
    assert said(shell, typed, bin_disk()) == (
        "$ export A='1=2 =' ABC=no\n$ printenv A=1 AB '' A\n1=2 =\nsh: exit 1\n"
        "$ printenv ABC\nno\n$ \n"
    )


def test_printenv_says_what_is_past_ascii(shell):
    on = bin_disk()
    said(shell, "export A='h\u00e9 \u20ac'\nprintenv A > out\n", on)
    assert fs.Filesystem.load(on[0]).read("out") == "h\u00e9 \u20ac\n"


def test_printenv_reads_a_block_the_shell_would_not_make(shell):
    # A name with no =, which is an empty value, an empty name, and a name
    # twice, of which the first counts.
    on = bin_disk(programs=(ROOT / "tests" / "oddenv.tst",))
    assert said(shell, "oddenv\noddenv A '' B\n", on) == (
        "$ oddenv\nA=\n=x\nB=1\nB=2\n$ oddenv A '' B\n\nx\n1\n$ \n"
    )


def test_printenv_without_even_its_name_says_nothing(shell):
    on = bin_disk(programs=(ROOT / "tests" / "noargs.tst",))
    assert said(shell, "noargs\n", on) == "$ noargs\n$ \n"


def test_uname_knows_one_argument(shell):
    usage = "usage: uname [-a]\nsh: exit 2\n"
    typed = [
        "uname -a x",
        "uname -",
        "uname -ab",
        "uname xa",
        "uname ''",
        "uname \u00e9",
    ]
    want = "".join(f"$ {t}\n{usage}" for t in typed) + "$ \n"
    assert said(shell, "\n".join(typed) + "\n", bin_disk()) == want


@pytest.mark.parametrize("mode", ["0", "7", "640", "0640", "7777"])
def test_chmod_sets_the_mode(shell, mode):
    on = bin_disk(notes="x\n", more="y\n")
    assert "sh: exit" not in said(shell, f"chmod {mode} notes more\n", on)
    made = fs.Filesystem.load(on[0])
    assert [made.stat(n).mode for n in ("notes", "more")] == [int(mode, 8)] * 2


@pytest.mark.parametrize(
    "args", ["", "644", "'' notes", "8 notes", "-1 notes", "64/ notes", "00644 notes"]
)
def test_chmod_refuses_what_is_not_a_mode_or_names_no_file(shell, args):
    on = bin_disk(notes="x\n")
    before = fs.Filesystem.load(on[0]).stat("notes").mode
    assert said(shell, f"chmod {args}\n", on) == (
        f"$ chmod {args}\n"
        + "usage: chmod MODE FILE... (MODE in octal, such as 644)\nsh: exit 2\n$ \n"
    )
    assert fs.Filesystem.load(on[0]).stat("notes").mode == before


def test_chmod_goes_on_after_a_file_it_cannot_change(shell):
    on = bin_disk(notes="x\n")
    assert said(shell, "chmod 600 nope notes\n", on) == (
        "$ chmod 600 nope notes\nchmod: nope: no such file or directory\n"
        "sh: exit 1\n$ \n"
    )
    assert fs.Filesystem.load(on[0]).stat("notes").mode == 0o600


def test_cp_mv_and_date_take_text_past_ascii(shell):
    # The Rust ones panicked.
    on = bin_disk(notes="x\n")
    typed = "cp notes š\nmv š é\nmkdir ü\nmv é ü\ndate -d @0 +š%Yé\n"
    assert said(shell, typed, on).endswith("$ date -d @0 +š%Yé\nš1970é\n$ \n")
    assert fs.Filesystem.load(on[0]).read("ü/é") == "x\n"


# --- the network's, on a looped link ------------------------------------------


REPLIES = {
    # A server's whole reply: what fetch writes of it, and says of it.
    "HTTP/1.0 200 OK\r\nA: b\r\n\r\nbody\n": ("body\n", None),
    "HTTP/1.0 299\r\n\r\n": ("", None),
    "HTTP/1.0 404 Not Found\r\n\r\ngone\n": ("gone\n", "404 Not Found"),
    # No empty line ends the header, so all of it is written.
    "HTTP/1.0 301 Moved\r\nno end\n": ("HTTP/1.0 301 Moved\r\nno end\n", "301 Moved"),
    # The first empty line ends it, and the body may have more.
    "junk 200 x\r\n\r\nq\r\n\r\nz\n": ("q\r\n\r\nz\n", "not an HTTP response"),
    "HTTP/1.0\r\n\r\nx\n": ("x\n", "not an HTTP response"),
    "": ("", "not an HTTP response"),
}


def test_fetch_writes_the_body_and_says_a_status_that_is_not_2xx(shell):
    files = {f"r{i}": reply for i, reply in enumerate(REPLIES)}
    on = bin_disk(programs=(SERVE,), **files)
    typed = [
        f"tstserve 81 r{i} | fetch {option}- > {to}{i} 2> why{to}{i}"
        for i in range(len(REPLIES))
        for option, to in (("", "body"), ("-i ", "all"))
    ]
    said(shell, "\n".join(typed) + "\n", on, 150_000_000, link="loop")
    made = fs.Filesystem.load(on[0])
    for i, (reply, (body, why)) in enumerate(REPLIES.items()):
        line = f"fetch: http://10.0.0.2:81/: {why}\n" if why else ""
        assert made.read(f"body{i}") == body
        assert made.read(f"all{i}") == reply
        assert made.read(f"whybody{i}") == made.read(f"whyall{i}") == line


@pytest.mark.parametrize(
    "url", ["http://10.0.0.2/a b", "http://10.0.0.2/\u00e9", "http://\u0100.test/"]
)
def test_fetch_asks_only_for_what_is_a_url(shell, url):
    # Its request is lines of octets, so no space or other text goes in one.
    out = said(shell, f"fetch '{url}'\n", bin_disk(), link="loop")
    assert f"\nfetch: {url}: not a URL\nsh: exit 1\n" in out


def test_fetch_reads_a_url_from_each_line_less_the_space_around_it(shell):
    on = bin_disk(urls=" \tftp://a \t\r\n\n \r\nftp://b")
    assert said(shell, "fetch - < urls\n", on) == (
        "$ fetch - < urls\nfetch: ftp://a: only http:// URLs\n"
        "fetch: ftp://b: only http:// URLs\nsh: exit 1\n$ \n"
    )


def answer(records: str, flags: str = "\x81\x80", count: int = 1, asked="\1a\0") -> str:
    """A name server's answer after its number: one question, `count` records."""
    return f"{flags}\0\1\0{chr(count)}\0\0\0\0{asked}\0\1\0\1{records}"


def record(data: str, kind: int = 1, name: str = "\xc0\x0c", length=None) -> str:
    length = len(data) if length is None else length
    return f"{name}\0{chr(kind)}\0\1\0\0\0\1\0{chr(length)}{data}"


FAILED = "host: a: the name server failed\n"
NONE = "host: a: no such host\n"
SILENT = "host: a: the name server did not answer\n"
GOOD = record("\1\2\3\xff")
ANSWERS = [
    (answer(GOOD), "a has address 1.2.3.255\n"),
    # Another type's record, and a name in full, come before the address.
    (answer(record("wxyz", 5) + record("\4\3\2\1", name="\1b\1c\0"), count=2),
     "a has address 4.3.2.1\n"),
    (answer(record("\1\2\3\4\5")), NONE),  # no address is five octets
    (answer("", count=0), NONE),
    # Longer than the 512 octets a server keeps to unless asked otherwise.
    (answer(40 * GOOD, count=40), 40 * "a has address 1.2.3.255\n"),
    (answer("", flags="\x81\x83", count=0), NONE),
    (answer(GOOD, flags="\x81\x82"), FAILED),
    # Cut short, in each part there is.
    (answer(""), FAILED),
    (answer("\1"), FAILED),
    (answer("\xc0"), FAILED),
    (answer(GOOD[:11]), FAILED),
    (answer(GOOD[:-1]), FAILED),
    (answer(record("", length=255)), FAILED),
    (answer(GOOD, count=2), FAILED),
    (answer(GOOD, asked="\x40" + 64 * "a" + "\0"), FAILED),  # no label is this long
    # Not answers: a question, and less than a header.
    (answer(GOOD, flags="\1\0"), SILENT),
    ("\x81\x80\0", SILENT),
]  # fmt: skip


def test_the_resolver_takes_no_answer_past_its_end(shell):
    on = bin_disk(programs=(NAME,))
    made = fs.Filesystem.load(on[0])
    for i, (reply, _) in enumerate(ANSWERS):
        made.write_trytes(f"r{i}", [ord(c) for c in reply])
    made.save(on[0])
    typed = "".join(f"tstname r{i} | host a 10.0.0.2\n" for i in range(len(ANSWERS)))
    out = said(shell, typed, on, 150_000_000, link="loop")
    want = "".join(
        f"$ tstname r{i} | host a 10.0.0.2\n{line}"
        + ("" if "address" in line else "sh: exit 1\n")
        for i, (_, line) in enumerate(ANSWERS)
    )
    assert out == want + "$ \n"


def test_the_resolver_takes_only_its_servers_answer_to_its_question(shell):
    typed = "tstspoof | host a 10.0.0.2\n"
    out = said(shell, typed, bin_disk(programs=(SPOOF,)), 100_000_000, link="loop")
    assert out == f"$ {typed}a has address 1.2.3.4\n$ \n"


@pytest.mark.parametrize("name", ["\u00e9.test", "\u0100.test"])
def test_a_host_name_past_ascii_is_none(shell, name):
    out = said(shell, f"host {name} 10.0.0.2\n", bin_disk(), link="loop")
    assert f"\nhost: {name}: not a host name\nsh: exit 1\n" in out


@pytest.mark.parametrize("options", ["", "-u "])
def test_nc_refuses_what_is_not_octets_rather_than_time_out(shell, options):
    # The network device takes no frame with such a tryte. U+00FF is the last
    # that is an octet.
    on = bin_disk(good="\u00ff\n", past="ok\u0100\n")
    made = fs.Filesystem.load(on[0])
    made.write_trytes("low", [-1])
    made.save(on[0])
    typed = [f"nc {options}10.0.0.2 7 < {name}" for name in ("good", "past", "low")]
    no = "nc: the input is not all octets\nsh: exit 1\n"
    assert said(shell, "\n".join(typed) + "\n", on, link="loop") == (
        f"$ {typed[0]}\n\u00ff\n$ {typed[1]}\n{no}$ {typed[2]}\n{no}$ \n"
    )
