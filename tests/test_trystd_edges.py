"""trystd's integers at their edges (tests/redges.rs), pinned before #221
moves the library onto trynum's types: a word stored and read back, a
time of two words, the calendar, file times, sizes and seeks, process
and thread numbers, and the time of day. Each expected line comes from
a Python model of what the library does today, so a migration that
changes one value fails here."""

import datetime
import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import L

REDGES = ROOT / "tests" / "redges.rs"
REXIT = ROOT / "tests" / "rexit.rs"
WORD_MAX = (3**27 - 1) // 2
TIMEH_TICKS = 3**27

EDGES = [0, 1, -1, 2**31 - 1, 2**31, -(2**31), -(2**31) - 1, 2**32, -(2**32), 2**32 + 5]
EDGES += [WORD_MAX, -WORD_MAX]
PAIRS = [(0, 0), (-1, 1), (WORD_MAX, 0), (-WORD_MAX, 1), (5, -1)]
SECONDS = [
    -1,
    0,
    2**31 - 1,
    2**31,
    2**32,
    -(2**31) - 1,
    253_402_300_799,
    -62_135_596_800,
]
EPOCH = datetime.datetime(1970, 1, 1)


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, clock=None) -> str:
    result = run_image(
        shell,
        input=typed,
        # users: /etc/passwd, for the user lookups; rexit returns a Word
        # past an i32 from its run.
        disk=bin_disk(programs=(REDGES, REXIT), users=True),
        max_steps=60_000_000,
        clock=clock,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def as_i32(v: int) -> int:
    """v cut to 32 bits, two's complement: what `Words::word` gives."""
    return (v + 2**31) % 2**32 - 2**31


def calendar(s: int) -> str:
    """Utc's fields for s seconds after the epoch, as redges prints them:
    year month day hour minute second weekday (0 Sunday) yday."""
    t = EPOCH + datetime.timedelta(seconds=s)
    fields = [t.year, t.month, t.day, t.hour, t.minute, t.second]
    fields += [t.isoweekday() % 7, t.timetuple().tm_yday]
    return " ".join(map(str, fields))


def seek_model() -> list[str]:
    """Seeks on a 20,001-byte file. The file server refuses a position
    before the start (E_INVAL). An offset and a position of 2^31 or more
    cross whole: trystd makes its calls through trysys, and fsd replies in
    whole words (#241)."""
    return [
        "seek end -1 20000",
        "seek current -5 19995",
        "seek start 2147483647 2147483647",
        "seek start 2147483648 2147483648",
        "seek current 1 2147483649",
        "seek end -20002 invalid argument",
        "seek end -2147483649 invalid argument",
        "seek start 0 0",
    ]


def fs_words_model() -> list[str]:
    """fs's word twins: a descriptor past an i32 reaches the kernel whole
    (#241), which answers for it, not the small one it would be cut to; an
    id past an i32 is refused (E_INVAL) until #223; a mode no u32 holds is
    refused by the server or has no bits."""
    return [
        "from_raw_w 2^32 + 1 -1",
        "is_open_w 2^32 + 1 0",
        "dup2_w 2^32 + 5 bad descriptor",
        "close_w 2^32 + 1 leaves 1 1",
        "set_inherit_w 2^32 + 1 bad descriptor",
        "mode_w 2^32 + 0o644 invalid argument",
        "mode_w -1 invalid argument",
        "dir mode_w 2^32 + 0o755 invalid argument",
        "metadata_w same 1",
        f"from_mode_w 0o100644 {0o644}",
        "from_mode_w 2^32 + 0o644 4294967295",
        "from_mode_w -1 4294967295",
        "set_permissions from_mode_w 2^32 + 0o644 invalid argument",
        "set_permissions from_mode_w kept mode 1",
        "chown_w 2^32 owner 4294967296 group 4294967297",
        "chown_w 7 owner 7",
        "chown_w -2 invalid argument",
        "umask_w -1 invalid argument",
        f"umask_w 0o27 {0o22}",
        f"get_umask_w {0o27}",
        "copy_w 20001",
        "ino_w same 1",
        "statfs_w same 1",
    ]


def test_integers_at_their_edges(shell):
    out = session(shell, "redges\n")
    want = ["$ redges"]
    for v in EDGES:
        want += [f"word {v} {v} {as_i32(v)}", f"word_w {v}"]
    for lo, hi in PAIRS:
        want += [f"time {lo} {hi} {hi * TIMEH_TICKS + lo}", "time_w same 1"]
    want += ["trytes_w same 1", "sleep_until_w woke 1"]
    want += [f"utc {s} {calendar(s)} back {s}" for s in SECONDS]
    want += [f"utc_w {s} {calendar(s)} back {s}" for s in SECONDS]
    want += ["parts_w 5 1500000000 6 500000000", "parts_w 5 -1 4 999999999"]
    want += ["parts_w -5 -2000000001 -8 999999999"]
    want += [f"parts_w {WORD_MAX} 0 {WORD_MAX} 0"]
    # A second carried past a word: the time past it, not wrapped.
    want += [f"parts_w {WORD_MAX} 1000000000 {WORD_MAX} 0"]
    want += [f"past a word {WORD_MAX} {-WORD_MAX}"]
    want += [f"mtime {v} {v} 999999999" for v in EDGES]
    # Written at 20,000, past the end: the gap takes no block.
    want += ["len 20001 blocks 1"]
    want += seek_model()
    want += fs_words_model()
    # net's word twins: past the old form's type is refused, not cut.
    want += ["new_w 65535 65535", "new_w 65536 + 80 none 1", "new_w -1 none 1"]
    want += ["bind_with_limit_w 2^32 + 1 invalid argument"]
    want += ["timeout_w 2^32 + 5 invalid argument", "timeout_w 5 1"]
    want += ["ping_w seq 65536 + 1 invalid argument"]
    want += ["ping_w wait 2^32 + 1 invalid argument"]
    # The shell runs its programs from process 8; the child and the
    # thread take the next free slots.
    want += ["pid 8 thread 8 group 8", "in child 9 parent 8", "child 9", "tid 10 10"]
    # process's word twins: past an i32 is refused, or a failure.
    want += ["id_w same 1", "child id_w same 1"]
    want += ["signal_w 2^32 + 15 invalid argument"]
    want += ["exit_w 2^32 code_w 4294967296", "exit_w 2^32 not signalled 1"]
    want += ["Termination 2^32 code_w 4294967296"]
    want += ["of_w 2^32 + me none 1", "of_w me 1", "group_w same 1"]
    no_proc = "no such process or program"
    want += [f"group_w 2^32 + me {no_proc}", f"group_w -1 {no_proc}"]
    want += [f"set_group_w 2^32 + me {no_proc}"]
    want += [f"release_group_w 2^32 + me {no_proc}"]
    want += [f"set_group_w -1 {no_proc}", f"release_group_w -1 {no_proc}"]
    want += ["of_w -1 none 1"]
    want += ["spawn_image_w 2^32 + 1 invalid argument"]
    # signal's word twins: refused, or in no set, not cut or wrapped.
    want += ["by_name_w TERM 15", "name_w 2^32 + INT none 1"]
    want += ["signal_w 2^32 + USR1 invalid argument"]
    want += [f"kill_w 2^32 + me {no_proc}", "kill_w sig 2^32 invalid argument"]
    want += [f"kill_group_w -1 {no_proc}", f"kill_group_w 2^32 + group {no_proc}"]
    want += ["raise_w 2^32 + USR1 invalid argument"]
    want += ["with_w 2^32 + INT empty 1", "contains_w 33 0"]
    want += ["without_w 2^32 + INT keeps 1", "of_w same 1"]
    want += ["alarm_w 2^32 invalid argument"]
    # thread's word twins; a sleep past 2^31 - 1 ticks is not cut.
    want += ["thread id_w same 1", "hart_w in range 1"]
    want += ["sleep_ticks_w 2^32 + 5 slept 1"]
    # A spawned thread's stack stays in its block.
    want += ["thread stack sum 1 heap kept 1"]
    # console's word twins: past an i32 is no process, not NO_FOREGROUND.
    want += [f"set_foreground_w 2^32 + me {no_proc}"]
    want += [f"set_foreground_w 2^32 - 1 {no_proc}"]
    want += [f"set_foreground_keys_w 2^32 + me {no_proc}"]
    want += [f"set_foreground_w -1 {no_proc}", f"set_foreground_keys_w -1 {no_proc}"]
    # os's word twins: a number past an i32 is not cut to a small one.
    want += ["info_w same 1", "process_w same 1", "process_w 2^32 + me none 1"]
    want += ["hart_w 0 1", "hart_w 2^32 none 1", "read_log_w 2^31 invalid argument"]
    # users's word twins: an id past an i32 is refused or nobody's.
    want += ["ids_w same 1", "cred_w same 1"]
    want += ["cred_w 2^32 + me no such process or program"]
    want += ["cred_w 2^32 - 1 no such process or program"]
    want += ["cred_w 2^31 no such process or program"]
    # Ids past an i32 are read back whole (#223): never cut to root's 0.
    want += ["setresuid_w 2^32 getuid_w 4294967296"]
    want += ["setresgid_w 2^32 getgid_w 4294967296"]
    want += ["setgroups_w 2^32 last 4294967296"]
    want += ["setresuid_w -2 invalid argument", "setgroups_w ten invalid argument"]
    want += ["setgroups_w -2 invalid argument"]
    want += ["setresuid_w keeps 1"]
    want += ["user_by_uid_w root 1", "user_by_uid_w 2^32 none 1"]
    # A call's number and arguments reach the kernel whole (#241): getpid
    # answers whatever its argument, and a number past an i32 is no call.
    want += ["call_w arg 2147483647 8", "call_w arg -2147483648 8"]
    want += ["call_w arg 2147483648 8", "call_w arg -2147483649 8"]
    want += ["call_w arg max 8", f"call_w number 2^32 + getpid {L['E_NOCALL']}"]
    want += [f"call_w proc -5 {L['E_NOPROC']}"]
    # A server's version and its answer reach the other side whole.
    want += ["register_w 2^32 + 5 version 4294967301"]
    want += [f"Server 5 of 2^32 + 5 {no_proc}", "reply_w 2^32 + 7 4294967303"]
    want += ["$ "]
    assert out == "\n".join(want) + "\n", out


@pytest.mark.parametrize("clock", [1_767_225_600, 2**31 + 7, 2**32 + 11])
def test_the_time_of_day_past_32_bits(shell, clock):
    out = session(shell, "redges clock\n", clock=clock)
    m = re.fullmatch(
        r"\$ redges clock\nclock (-?\d+) (.*)\ncall_w clock (-?\d+)\n\$ \n", out
    )
    assert m, out
    seen = int(m.group(1))
    assert clock <= seen < clock + 60, out
    assert m.group(2) == calendar(seen), out
    # A system call's result whole, past an i32 (call_w, crates/trysys).
    assert seen <= int(m.group(3)) < seen + 60, out


def test_a_sleep_past_h27_sleeps_until_then(shell):
    # Its time's remainder of 3^27 is past a word (sys::wide, #221).
    out = session(shell, "redges wide\n")
    assert out == "$ redges wide\nsleep_until_w past H27 woke 1\n$ \n", out
