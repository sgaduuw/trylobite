"""sbin/ntpd sets the time of day from an NTP server. The tests need no
internet: tests/ntpsd.tst serves on the machine's own address over a loop
link, with a time a fixed offset from the machine's clock, and detrytus
--clock fixes that clock, so runs repeat exactly."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_clock import NOW
from tests.test_logd import log, texts
from tests.test_tryst_programs import NAME, answer, record
from tools.fs import Filesystem

NTPSD = ROOT / "tests" / "ntpsd.tst"
ODD = ROOT / "tests" / "tstntp.tst"
NTPD = ROOT / "tests" / "tstntpd.tst"
DNSD = ROOT / "tests" / "dnsd.tc"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, etc_init: str | None = None, disk=None) -> str:
    """What the shell said to typed, the kernel's messages left out."""
    result = run_image(
        shell,
        input=typed,
        disk=disk or bin_disk(programs=(NTPSD, ODD, DNSD), etc_init=etc_init),
        link="loop",
        clock=NOW,
        ram_pages=729,  # programs beside the shell's
        max_steps=200_000_000,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


# One of ntpd -n's lines: the offset it measured and the delay, there and back.
OFFSET = r"10\.0\.0\.2: offset ([+-]\d+\.\d{6}) s, delay \+(0\.\d{6}) s, stratum 2\n"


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
    m = re.fullmatch(
        r"\$ ntpsd 3600 \| ntpd -n 10\.0\.0\.2\n"
        f"{OFFSET}"
        # Behind, and further ahead than a word of µs (H27 µs is 44 days).
        r"\$ ntpsd -3600 \| ntpd -n 10\.0\.0\.2\n"
        f"{OFFSET}"
        r"\$ ntpsd 4000000 \| ntpd -n 10\.0\.0\.2\n"
        f"{OFFSET}"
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
    )
    assert m, out
    # Off by what the server was set to, give or take half the way there and
    # back: which way depends on which of the two ways was the longer, and
    # either may be (measured 2026-12-28: -3,599.998971 s on main with checks
    # at 3 harts, and -3,600.001810 s once each sleep looks at its signals
    # under its lock, #234).
    pairs = re.findall(OFFSET, out)
    for ahead, (offset, delay) in zip((3600, -3600, 4000000), pairs, strict=True):
        assert abs(float(offset) - ahead) <= float(delay) / 2, out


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
    disk = bin_disk(programs=(NTPSD, ODD), etc_init=LOGGED + daemons)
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
        "sleep 5000000\nps\nkill -9 8\nsleep 1300s\nps\n",
        "/bin/ntpsd 3600\n/sbin/ntpd 10.0.0.2\n",
    )
    # init's child, not its thread, which ps gives no parent.
    before, after = re.findall(r"^ *(\d+) +0 .*\blogd$", out, re.M)
    assert before == "8" and after != "8", out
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


NTP_NOW = NOW + 2_208_988_800  # as NTP counts, from 1900


def test_ntpd_reads_the_time_of_either_side_of_2036(shell):
    # From the clock's NOW to the time an answer gives, in whole seconds, but
    # for the few the runs before took.
    top = 2**32
    times = [
        (NTP_NOW, 0, 0),
        (2**31, 0, 2**31 - NTP_NOW),  # 1968, the first of its era
        (2**31 - 1, 0, top + 2**31 - 1 - NTP_NOW),  # 2104, the last of the next
        (0, 1, top - NTP_NOW),  # 2036: not no time, for its fraction
    ]
    typed = [
        f"tstntp - 36 2 192 0 2 1 {secs} {part} | ntpd -n 10.0.0.2"
        for secs, part, _ in times
    ]
    out = session(shell, "\n".join(typed) + "\n")
    offsets = [float(x) for x in re.findall(r"offset ([+-]\d+\.\d{6}) s", out)]
    assert len(offsets) == len(times), out
    for offset, (_, _, want) in zip(offsets, times, strict=True):
        assert want - 60 < offset < want + 1, out


def test_ntpd_asks_as_a_client_at_the_time_of_day(shell):
    out = session(shell, "tstntp v 36 2 1 1 1 1 9 9 | ntpd -n 10.0.0.2\n")
    [(first, at)] = re.findall(r"^asked (\d+) (\d+) \d+$", out, re.M)
    assert first == "35" and 0 <= int(at) - NOW < 60, out  # version 4, a client


def test_ntpd_says_to_the_microsecond_when_it_asks(shell):
    # An answer that came and left when the question says it was sent is half
    # the way there and back behind, so the offset shows the time sent.
    out = session(shell, 3 * "tstntp ev 36 2 1 1 1 1 0 0 | ntpd -n 10.0.0.2\n")
    parts = [int(x) for x in re.findall(r"^asked \d+ \d+ (\d+)$", out, re.M)]
    # One late in its second, where a slightly wrong fraction shows too.
    assert len(parts) == 3 and max(parts) > 2**32 // 2, out
    pairs = re.findall(OFFSET, out)
    assert len(pairs) == 3, out
    for offset, delay in pairs:
        # There and back, the conversion loses 1 µs at most, and the halving
        # rounds by half of one.
        assert -1.6e-6 < float(offset) + float(delay) / 2 < 0.6e-6, out


def test_ntpd_takes_no_time_from_a_server_that_has_none(shell):
    said = {
        # Not synchronised, by its leap indicator and by its stratum.
        "- 228 2": "the server is not synchronised",
        "- 36 16": "the server is not synchronised",
        "- 36 0": "the server sent a kiss of death",
        # A client's packet, an answer to another question, one a tryte
        # short and one from another port are none.
        "- 35 2": "no answer",
        "o 36 2": "no answer",
        "s 36 2": "no answer",
        "p 36 2": "no answer",
    }
    typed = [f"tstntp {a} 1 1 1 1 {NTP_NOW} 0 | ntpd -n 10.0.0.2" for a in said]
    typed.append("tstntp - 36 2 1 1 1 1 0 0 | ntpd -n 10.0.0.2")
    out = session(shell, "\n".join(typed) + "\n")
    assert re.findall(r"^ntpd: 10\.0\.0\.2: (.*)$", out, re.M) == [
        *said.values(),
        "the server sent no time",
    ]


def test_ntpd_names_the_addresses_of_a_name(shell):
    out = session(
        shell,
        "ifconfig nameserver 10.0.0.2\n"
        "dnsd | ntpsd 60 | ntpd -n a.test\n"
        "dnsd | ntpd -n example.test\n"
        "dnsd | ntpd -n nx.test\n",
    )
    assert re.search(r"^a\.test 10\.0\.0\.2: offset \+(59\.9|60\.0)", out, re.M), out
    # Every address is asked, and none of these is there.
    assert "\nntpd: example.test 192.0.2.7: timed out\n" in out, out
    assert "\nntpd: example.test 192.0.2.8: timed out\n" in out, out
    assert "\nntpd: nx.test: no such host\nsh: exit 1\n" in out, out


def test_ntpctl_shows_a_stratum_1_reference_as_letters(shell):
    # 65 7 200 0: a letter, what is not printable, and an end.
    etc_init = (
        f"pipe\nnet\nip\n/bin/tstntp - 36 1 65 7 200 0 {NTP_NOW} 0\n"
        "/sbin/ntpd 10.0.0.2\n"
    )
    out = session(shell, "sleep 5000000\nntpctl -s peers\n", etc_init)
    assert re.search(r"^\* 10\.0\.0\.2         A\?\?               1 ", out, re.M), out


HEAD = (
    "  remote           refid            st  when  poll reach    delay ms   offset ms\n"
)


def shown(shell, state: str, how: str = "") -> str:
    """What ntpctl says when ntpd's state is `state`."""
    disk = bin_disk(programs=(NTPD,), state=state)
    typed = f"tstntpd state &\nsleep 1s\nntpctl {how}\nkill %1\n"
    out = session(shell, typed, disk=disk)
    return out.split(f"$ ntpctl {how}\n")[1].split("$ kill")[0]


def test_ntpctl_shows_each_source_in_its_columns(shell):
    state = (
        "server pool.test 1024000000 1 @172800 -90000000001\n"
        "source 10.0.0.2 2 255 @117 -123456789 1000 0 a.very.long.reference\n"
        "source 10.0.0.3 15 2 @7190 999 999999 0 GPS\n"
        "source 10.0.0.4 1 1 @172700 -1 1 1 ab\n"
        "source 10.0.0.5 0 0 0 0 0 0 -\n"
        "source 10.0.0.6 3 4 @120 0 0 0 b\n"
        "source 10.0.0.7 3 4 @7200 0 0 0 c\n"
    )
    # A second may pass between the two readings of the clock: so none of
    # these is the last of its unit, but 120, 7200 and 172800 s are the first.
    out = shown(shell, state)
    assert re.fullmatch(
        r"2/6 sources answering, clock synced to 10\.0\.0\.4, "
        r"stepped -90000\.000001 s 2d ago\npool\.test asks every 1024 s\n\n"
        + re.escape(HEAD)
        + r"  10\.0\.0\.2         a\.very\.long\.reference  2  11[78]s  1024   377 "
        r"      1\.000 -123456\.789\n"
        r"\? 10\.0\.0\.3         GPS              15  119m  1024   002 "
        r"    999\.999      \+0\.999\n"
        r"\* 10\.0\.0\.4         ab                1   47h  1024   001 "
        r"      0\.001      -0\.001\n"
        r"\? 10\.0\.0\.5         -                 -     -  1024   000 "
        r"          -           -\n"
        r"\? 10\.0\.0\.6         b                 3    2m  1024   004 "
        r"      0\.000      \+0\.000\n"
        r"\? 10\.0\.0\.7         c                 3    2h  1024   004 "
        r"      0\.000      \+0\.000\n",
        out,
    ), out


@pytest.mark.parametrize("state", ["\n", "server x 1 1 1\n", "server x y 1 1 0 0\n"])
def test_ntpctl_says_that_an_answer_makes_no_sense(shell, state):
    out = shown(shell, state)
    assert out == "ntpctl: ntpd's answer made no sense\nsh: exit 1\n"


def test_ntpd_leaves_out_the_time_the_server_held_the_question(shell):
    # Half a second: in the round trip when the server does not say so.
    out = session(
        shell,
        f"tstntp d 36 2 1 1 1 1 {NTP_NOW} 0 | ntpd -n 10.0.0.2\n"
        "tstntp dn 36 2 1 1 1 1 0 0 | ntpd -n 10.0.0.2\n",
    )
    unsaid, told = map(float, re.findall(r"delay ([+-]\d+\.\d{6}) s", out))
    assert unsaid > 0.5 and 0 < told < 0.4, out


def test_ntpd_takes_the_quickest_of_four_sources(shell):
    # Five addresses, all one server's, which is slow to answer the first.
    five = answer(5 * record("\x0a\0\0\2"), count=5)
    etc_init = (
        "pipe\nnet\nip\n/sbin/ifconfig nameserver 10.0.0.2\n/bin/tstname five\n"
        f"/bin/tstntp d 36 2 1 1 1 1 {NTP_NOW} 0\n/sbin/ntpd pool.test\n"
    )
    disk = bin_disk(programs=(NAME, ODD), etc_init=etc_init)
    made = Filesystem.load(disk[0])
    made.write_trytes("five", [ord(c) for c in five])
    made.save(disk[0])
    out = session(shell, "sleep 5000000\nntpctl\n", disk=disk)
    assert "\n4/4 sources answering, clock synced to 10.0.0.2, " in out, out
    rows = re.findall(r"^([*? ]) 10\.0\.0\.2 .* 001 +(\d+\.\d+) ", out, re.M)
    marks, delays = [m for m, _ in rows], [float(d) for _, d in rows]
    assert len(rows) == 4 and delays[0] > 500 > max(delays[1:]), out
    # The first of the quickest: the other three take equally long.
    assert marks.index("*") == delays.index(min(delays)), out


def test_ntpd_steps_by_less_than_a_second_too(shell):
    # To half past a second, which the log's stamp then shows.
    _, fs = logged(
        shell,
        "sleep 5000000\n",
        f"/bin/tstntp - 36 2 1 1 1 1 {NTP_NOW + 3600} {2**31}\n/sbin/ntpd 10.0.0.2\n",
    )
    [(when, _, _, _)] = log(fs, "ntpd")
    assert re.search(r"T02:30:00\.[5-9]", when), when


def test_ntpd_logs_no_small_step_after_the_first(shell):
    out, fs = logged(
        shell,
        "sleep 1100s\nntpctl -s sources\n",
        "/bin/tstntp ln 36 2 1 1 1 1 0 0\n/sbin/ntpd 10.0.0.2\n",
    )
    assert re.search(r"^\* 10\.0\.0\.2 .* 1024   003 ", out, re.M), out  # two rounds
    assert len(texts(fs, "ntpd")) == 1


@pytest.mark.parametrize("wait, lines", [("110s", 0), ("150s", 1)])
def test_ntpd_reports_the_third_failure(shell, wait, lines):
    # The second is a minute after the first, the third two.
    out = session(shell, f"sleep {wait}\n", "pipe\nnet\nip\n/sbin/ntpd 10.0.0.9\n")
    assert out.count("ntpd: 10.0.0.9: ") == lines, out


def test_ntpd_forgets_a_source_silent_for_eight_rounds(shell):
    # One answer, then none: 1,024 s, and 64 s after each of eight.
    etc_init = "pipe\nnet\nip\n/bin/ntpsd 60\n/sbin/ntpd 10.0.0.2\n"
    out = session(shell, "sleep 2000s\nntpctl -s sources\n", etc_init)
    assert re.search(r"^\? 10\.0\.0\.2 +- +- +- +64   000 +- +-$", out, re.M), out


def test_ntpctl_shows_what_fits_of_a_long_answer(shell):
    # Past the 4,096 trytes it gives ntpd room for.
    out = shown(shell, "server x 64000000 0 0 0\n" + "x" * 6000, "-s status")
    assert out == "0/0 sources answering, clock unsynced\nx asks every 64 s\n"


def test_ntpctl_reads_no_more_than_it_gave_room_for(shell):
    # ntpd says that it wrote 9,999 trytes; it wrote none.
    disk = bin_disk(programs=(NTPD,), state="")
    out = session(shell, "tstntpd state 9999 &\nsleep 1s\nntpctl\nkill %1\n", disk=disk)
    assert "$ ntpctl\nntpctl: ntpd's answer made no sense\nsh: exit 1\n" in out, out


def test_ntpd_logs_a_large_step_after_the_first(shell):
    # The same time in both rounds, 1,024 s apart: back by that at the second.
    _, fs = logged(
        shell,
        "sleep 1100s\n",
        f"/bin/tstntp l 36 2 1 1 1 1 {NTP_NOW + 3600} 0\n/sbin/ntpd 10.0.0.2\n",
    )
    steps = re.findall(r"stepped by ([+-]\d+)\.", "\n".join(texts(fs, "ntpd")))
    assert len(steps) == 2 and -1040 < int(steps[1]) < -1000, steps
