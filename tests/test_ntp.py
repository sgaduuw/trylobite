"""sbin/ntpd sets the time of day from an NTP server. The tests need no
internet: tests/ntpsd.rs serves on the machine's own address over a loop
link, with a time a fixed offset from the machine's clock, and detrytus
--clock fixes that clock, so runs repeat exactly."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_clock import NOW
from tests.test_logd import log, texts
from tools.fs import Filesystem

NTPSD = ROOT / "tests" / "ntpsd.rs"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, etc_init: str | None = None, disk=None) -> str:
    """What the shell said to typed, the kernel's messages left out."""
    result = run_image(
        shell,
        input=typed,
        disk=disk or bin_disk(programs=(NTPSD,), etc_init=etc_init),
        link="loop",
        clock=NOW,
        ram_pages=729,  # Rust programs beside the shell's
        max_steps=200_000_000,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_ntpd_asks_and_only_init_s_programs_set_the_clock(shell):
    out = session(
        shell,
        "ntpsd 3600 | ntpd -n 10.0.0.2\n"
        "ntpsd -3600 | ntpd -n 10.0.0.2\n"
        "ntpsd 4000000 | ntpd -n 10.0.0.2\n"
        "ntpsd 60 | ntpd -q 10.0.0.2\n"
        "ntpsd kiss | ntpd -n 10.0.0.2\n"
        "ntpd -q 10.0.0.2\n"
        "ntpd -x\n"
        "ntpctl\n"
        "date +%T\n",
    )
    assert re.fullmatch(
        r"\$ ntpsd 3600 \| ntpd -n 10\.0\.0\.2\n"
        # Off by the server's hour, give or take half the way there and back.
        r"10\.0\.0\.2: offset \+3600\.0\d{5} s, delay \+0\.\d{6} s, stratum 2\n"
        # Behind, and further ahead than a word of µs (H27 µs is 44 days).
        r"\$ ntpsd -3600 \| ntpd -n 10\.0\.0\.2\n"
        r"10\.0\.0\.2: offset -3599\.9\d{5} s, delay \+0\.\d{6} s, stratum 2\n"
        r"\$ ntpsd 4000000 \| ntpd -n 10\.0\.0\.2\n"
        r"10\.0\.0\.2: offset \+4000000\.0\d{5} s, delay \+0\.\d{6} s, stratum 2\n"
        # What the shell runs may ask, but not set the clock.
        r"\$ ntpsd 60 \| ntpd -q 10\.0\.0\.2\n"
        r"ntpd: setting the clock: not allowed\nsh: exit 1\n"
        r"\$ ntpsd kiss \| ntpd -n 10\.0\.0\.2\n"
        r"ntpd: 10\.0\.0\.2: the server sent a kiss of death\nsh: exit 1\n"
        r"\$ ntpd -q 10\.0\.0\.2\nntpd: 10\.0\.0\.2: no answer\nsh: exit 1\n"
        r"\$ ntpd -x\nusage: ntpd \[-n \| -q\] \[SERVER\]\nsh: exit 2\n"
        r"\$ ntpctl\nntpctl: ntpd is not running\nsh: exit 1\n"
        # So the clock is as it was, seconds after boot.
        r"\$ date \+%T\n01:30:\d\d\n"
        r"\$ \n",
        out,
    ), out


def test_ntpd_from_etc_init_sets_the_clock(shell):
    etc_init = "pipe\nnet\nip\n/bin/ntpsd 3600\n/sbin/ntpd 10.0.0.2\n"
    out = session(shell, "sleep 5000000\ndate +%T\n", etc_init)
    assert re.search(
        # Loading the shell from disk meanwhile can slow the answer.
        r"ntpd: clock stepped by \+3600\.[0-4]\d{5} s \(10\.0\.0\.2\)\n",
        out,
    ), out
    assert re.search(r"\$ date \+%T\n02:30:\d\d\n", out), out
    out = session(
        shell, "sleep 5000000\nntpctl\nntpctl -s status\nntpctl -x\n", etc_init
    )
    assert re.search(
        r"\$ ntpctl\n"
        r"1/1 sources answering, clock synced to 10\.0\.0\.2, "
        r"stepped \+3600\.[0-4]\d{5} s \ds ago\n"
        r"10\.0\.0\.2 asks every 1024 s\n\n"
        r"  remote +refid +st +when +poll reach +delay ms +offset ms\n"
        # Asked once (reach 001), its own server 192.0.2.1, seconds ago.
        r"\* 10\.0\.0\.2 +192\.0\.2\.1 +2 +\ds +1024 +001 "
        r"+\d+\.\d{3} +\+3600\d{3}\.\d{3}\n"
        r"\$ ntpctl -s status\n1/1 sources answering, clock synced to 10\.0\.0\.2, "
        r"stepped \+3600\.[0-4]\d{5} s \ds ago\n10\.0\.0\.2 asks every 1024 s\n"
        r"\$ ntpctl -x\nusage: ntpctl \[-s status\|sources\|all\]\nsh: exit 2\n",
        out,
    ), out


def test_ntpd_steps_the_clock_past_a_word_of_microseconds(shell):
    # 4,000,000 s is past H27 µs (44 days), the most a word of µs holds.
    etc_init = "pipe\nnet\nip\n/bin/ntpsd 4000000\n/sbin/ntpd 10.0.0.2\n"
    out = session(shell, "sleep 5000000\ndate +%F\nntpctl -s status\n", etc_init)
    assert re.search(
        r"ntpd: clock stepped by \+4000000\.[0-4]\d{5} s \(10\.0\.0\.2\)\n", out
    ), out
    assert re.search(r"\$ date \+%F\n2027-01-13\n", out), out
    assert re.search(
        r"clock synced to 10\.0\.0\.2, stepped \+4000000\.[0-4]\d{5} s ", out
    ), out


def test_ntpctl_shows_a_source_that_does_not_answer(shell):
    etc_init = "pipe\nnet\nip\n/sbin/ntpd 10.0.0.9\n"
    out = session(shell, "sleep 9000000\nntpctl -s all\n", etc_init)
    assert re.search(
        r"\$ ntpctl -s all\n"
        r"0/1 sources answering, clock unsynced\n"
        r"10\.0\.0\.9 asks every 64 s\n\n"
        r"  remote[^\n]*\n"
        r"\? 10\.0\.0\.9 +- +- +- +64 +000 +- +-\n",
        out,
    ), out


def test_ntpd_steps_the_clock_back(shell):
    # Behind: the step's seconds and microseconds both below 0, as the
    # kernel's stepclock takes them (one sign), so the clock goes back.
    etc_init = "pipe\nnet\nip\n/bin/ntpsd -3600\n/sbin/ntpd 10.0.0.2\n"
    out = session(shell, "sleep 5000000\ndate +%F\ndate +%T\n", etc_init)
    assert re.search(
        r"ntpd: clock stepped by -3(599\.9|600\.0)\d{5} s \(10\.0\.0\.2\)\n", out
    ), out
    # The test machine boots at 01:30 (test_ntpd_asks_..., date +%T).
    assert re.search(r"\$ date \+%T\n00:30:\d\d\n", out), out


LOGGED = "pipe\nnet\nip\ndevice log /sbin/logd\n"


def logged(shell, typed: str, daemons: str) -> tuple[str, Filesystem]:
    """What the shell said, and the disk, with logd before `daemons`."""
    disk = bin_disk(programs=(NTPSD,), etc_init=LOGGED + daemons)
    out = session(shell, typed, disk=disk)
    return out, Filesystem.load(disk[0])


STEPPED = r"ntpd: clock stepped by \+3600\.[0-4]\d{5} s \(10\.0\.0\.2\)"


def test_ntpd_keeps_a_log(shell):
    out, fs = logged(shell, "sleep 5000000\n", "/bin/ntpsd 3600\n/sbin/ntpd 10.0.0.2\n")
    [(when, _, _, text)] = log(fs, "ntpd")
    assert re.fullmatch(STEPPED, text)
    # By the clock it had just set: the machine boots at 01:30.
    assert re.search(r"T02:30:\d\d\.", when), when
    assert "ntpd:" not in out, out


def test_ntpd_logs_that_nobody_answers(shell):
    # Once, after the third round, 64 s after the one before.
    out, fs = logged(shell, "sleep 300s\n", "/sbin/ntpd 10.0.0.9\n")
    assert texts(fs, "ntpd") == ["ntpd: 10.0.0.9: timed out"]
    assert "ntpd:" not in out, out


def test_ntpds_next_line_finds_a_new_logd(shell):
    # The server leaves after the first round; the next, 1,024 s later, and
    # the two after it, 64 s apart, find nobody.
    out, fs = logged(
        shell,
        "sleep 5000000\nps\nkill -9 7\nsleep 1300s\nps\n",
        "/bin/ntpsd 3600\n/sbin/ntpd 10.0.0.2\n",
    )
    # init's child, not its thread, which ps gives no parent.
    before, after = re.findall(r"^ *(\d+) +0 .*\blogd$", out, re.M)
    assert before == "7" and after != "7", out
    first, second = texts(fs, "ntpd")
    assert re.fullmatch(STEPPED, first) and second == "ntpd: 10.0.0.2: no answer"
    assert "ntpd:" not in out, out


def test_ntpd_q_says_its_step_on_the_console(shell):
    out, fs = logged(
        shell, "sleep 5000000\n", "/bin/ntpsd 3600\n/sbin/ntpd -q 10.0.0.2\n"
    )
    assert len(re.findall(STEPPED + r"\n", out)) == 1, out
    assert fs.lookup("var/log/ntpd") is None


def test_what_is_typed_is_answered_where_it_was(shell):
    # The sleep gives logd the time to write what it might have been sent.
    out, fs = logged(
        shell,
        "ntpsd 3600 | ntpd -n 10.0.0.2\nntpsd 3600 | ntpd 10.0.0.2\nsleep 5000000\n",
        "",
    )
    assert "\n10.0.0.2: offset +3600." in out, out
    assert "\nntpd: setting the clock: not allowed\nsh: exit 1\n" in out, out
    assert fs.lookup("var/log/ntpd") is None
