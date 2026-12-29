"""The system tools of bin/: dmesg, uname, uptime, free, ps, kill, sleep,
top and df, run from the shell on a disk of bin/."""

import re

import pytest

from tests.kernel import CHECKED, ROOT, assemble_file, bin_disk, run_image
from tools import fs


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, on=None, max_steps: int = 25_000_000, clock=None):
    result = run_image(
        shell, input=typed, disk=on or bin_disk(), max_steps=max_steps, clock=clock
    )
    assert result.exit_code == 0, result.console
    return result


def said(shell, typed: str, on=None, **options) -> str:
    """What the shell and its programs printed after the boot, without
    the kernel's lines."""
    console = session(shell, typed, on, **options).after_boot
    return re.sub(r"trylobite: [^\n]*\n", "", console)


def test_dmesg_says_the_boot_report_again(shell):
    result = session(shell, "dmesg\n")
    out = re.sub(r"trylobite: process \d+ exited[^\n]*\n", "", result.after_boot)
    _, _, again = out.partition("$ dmesg\n")
    boot = result.console.partition("$ ")[0]
    assert again.startswith(boot)  # every line of the boot, init's too


def test_uname_names_the_system_and_its_version(shell):
    assert said(shell, "uname\nuname -a\nuname -x\n") == (
        "$ uname\ntrylobite\n"
        "$ uname -a\ntrylobite 0.1.0 detrytus\n"
        "$ uname -x\nusage: uname [-a]\nsh: exit 2\n$ \n"
    )


def test_uptime_says_time_ticks_processes_and_harts(shell):
    from tests import kernel

    out = said(shell, "uptime\n")
    harts = "1 hart" if kernel.HARTS == 1 else f"{kernel.HARTS} harts"
    assert re.fullmatch(
        rf"\$ uptime\nup 00:00:\d\d, \d+ ticks, 10 processes, {harts}\n\$ \n", out
    ), out


def test_free_adds_up(shell):
    out = said(shell, "free\n")
    lines = out.splitlines()
    assert lines[1].split() == ["total", "used", "free"]
    pages = [int(n) for n in lines[2].split()[1:]]
    trytes = [int(n) for n in lines[3].split()[1:]]
    assert pages[0] == 243 and pages[1] + pages[2] == pages[0]
    assert trytes == [n * 19683 for n in pages]


def test_ps_lists_every_process_by_name(shell):
    out = said(shell, "ps\n/bin/ps\n")
    rows = [line.split() for line in out.splitlines() if line[:1] == " "]
    assert rows[0] == ["PID", "PPID", "USER", "STATE", "PAGES", "TIME", "NAME"]
    assert {r[2] for r in rows[1:] if r[0] != "PID"} == {"0"}  # no /etc/passwd
    table = {int(r[0]): (r[1], r[3], r[6]) for r in rows[1:11]}
    assert table == {
        0: ("-", "receive", "init"),
        1: ("0", "receive", "consd"),
        2: ("0", "receive", "diskd"),
        3: ("0", "receive", "fsd"),
        4: ("0", "receive", "piped"),
        5: ("0", "receive", "netd"),
        6: ("0", "receive", "ipd"),
        7: ("-", "receive", "ipd"),  # its sender thread
        8: ("0", "wait", "sh"),
        9: ("8", "run", "ps"),
    }
    last = rows[-1]
    assert [last[1], last[3], last[6]] == ["8", "run", "ps"]  # not /bin/ps


def test_ps_names_each_process_user(shell):
    out = said(shell, "ps\n", on=bin_disk(users=True))
    rows = [line.split() for line in out.splitlines() if line[:1] == " "]
    assert {r[2] for r in rows[1:]} == {"root"}, out


TIMES = ("time", "sys", "ready", "idle", "call", "futex", "other")


def ps_times(out: str) -> list[dict[str, dict[str, int]]]:
    """Each table of `ps -o pid,name,` and the TIMES, by process: its name
    and ticks in each, and their sum as "all"."""
    tables = []
    for table in out.split("$ ps -o")[1:]:
        lines = table.splitlines()
        assert lines[1].split() == ["PID", "NAME"] + [t.upper() for t in TIMES]
        rows = {}
        for line in lines[2:]:
            if not line.startswith(" "):
                break
            pid, name, *ticks = line.split()
            row = dict(zip(TIMES, map(int, ticks), strict=True))
            row["all"] = sum(row.values())
            rows[f"{pid} {name}"] = row
        tables.append(rows)
    return tables


def test_ps_says_where_each_process_time_went(shell):
    from tests import kernel

    columns = "pid,name," + ",".join(TIMES)
    out = said(
        shell,
        f"spin &\nps -o {columns}\n/bin/sleep 1000000\nps -o {columns}\n"
        "/bin/kill -9 $!\n",
        max_steps=60_000_000,
    )
    before, after = ps_times(out)
    # Each ps is a new process, and sleep came and went between them: a
    # million ticks (a bare number is ticks), so every span is longer.
    lived = [k for k in before if k in after and not k.endswith(" ps")]
    gone = {k: {t: after[k][t] - before[k][t] for t in after[k]} for k in lived}
    assert {"0 init", "2 diskd", "3 fsd", "8 sh", "9 spin"} <= gone.keys(), out
    # With the user's ticks the columns are every tick of a process's life,
    # so between the tables each process that lived through them has the
    # same number of ticks more: what passed between ps's two looks at it.
    spans = sorted(g["all"] for g in gone.values())
    assert spans[0] >= 1_000_000 and spans[-1] - spans[0] < spans[0] // 100, gone
    span = spans[0]
    # Each in its own column: a server waiting for work, the shell waiting
    # for its children and the console's reply, a busy process running.
    for server in ("0 init", "2 diskd", "3 fsd"):
        assert gone[server]["idle"] > span * 8 // 10, gone[server]
    assert gone["8 sh"]["call"] + gone["8 sh"]["other"] > span // 2, gone["8 sh"]
    assert gone["9 spin"]["time"] > span // 2, gone["9 spin"]
    assert gone["9 spin"]["idle"] == gone["9 spin"]["call"] == 0, gone["9 spin"]
    # On one hart spin has it most of the time, so the shell waits for it
    # (ready) more than it runs in the kernel (sys). With three it has a
    # hart of its own, and waits for one little. (2026-12-29: ready 31% and
    # sys 1.5% on one hart; ready and sys about 5.5% each on three and six. The
    # shell's sys was 17 to 18% there before C1a, most of it waits for K
    # while an idle hart walked the process table in stuck, so it says
    # nothing about the shell; the test no longer asserts it.)
    sh = gone["8 sh"]
    if kernel.HARTS == 1:
        assert sh["ready"] > span // 4 > sh["sys"], sh
    else:
        assert span // 8 > sh["ready"], sh


def test_ps_says_each_process_lock_waits_as_part_of_its_kernel_time(shell):
    from tests import kernel

    out = said(shell, "ps -o name,sys,lock\n")
    rows = [line.split() for line in out.splitlines()[2:-1]]
    assert len(rows) >= 9 and all(len(r) == 3 for r in rows), out
    assert all(0 <= int(lock) <= int(sys_) for _, sys_, lock in rows), out
    # Booting on three harts, the servers start at once and meet at the
    # lock; on one, nobody waits for it.
    waited = [name for name, _, lock in rows if int(lock) > 0]
    assert bool(waited) == (kernel.HARTS > 1), out


def test_ps_takes_its_columns_in_the_order_given(shell):
    out = said(shell, "ps -o name,pid,state\n")
    rows = [line.split() for line in out.splitlines()[1:-1]]
    assert rows[0] == ["NAME", "PID", "STATE"], out
    assert rows[1] == ["init", "0", "receive"] and rows[-1] == ["ps", "9", "run"]
    # A name not last fills its width, so that the next column lines up.
    assert out.splitlines()[2].startswith("init         0 receive"), out


@pytest.mark.parametrize("option", ["-o", "-o pid,", "-o ,pid", "-o pid,bogus", "-x"])
def test_ps_refuses_a_column_it_does_not_have(shell, option):
    out = said(shell, f"ps {option}\n")
    assert out == f"$ ps {option}\nusage: ps [-e] [-o COLUMN,...]\nsh: exit 2\n$ \n"


def test_ps_lines_its_header_up_with_its_rows_and_takes_e(shell):
    out = said(shell, "ps\nps -e\nps -e -o pid,name\n")
    plain, every, named = (
        [x for x in t.splitlines()[1:] if x.startswith(" ")]
        for t in out.split("$ ps")[1:]
    )
    header, row = plain[0], plain[1]
    # Each column's header ends where its numbers do, or starts where its
    # words do: NAME over init, TIME over its ticks.
    assert header.index("NAME") == row.index("init"), plain
    assert header.index("TIME") + 4 == row.index(" init"), plain
    assert header.index("STATE") == row.index("receive"), plain

    def who(rows):  # PID, PPID, STATE and NAME, ps itself left out
        return [[r.split()[i] for i in (0, 1, 3, 6)] for r in rows[1:-1]]

    assert who(every) == who(plain) and every[-1].split()[-1] == "ps", every
    assert named[0].split() == ["PID", "NAME"] and named[1].split() == ["0", "init"]


def test_id_and_whoami_name_root_and_other_users(shell):
    out = said(shell, "whoami\nid\nid nobody\nid nemo\n", on=bin_disk(users=True))
    assert out == (
        "$ whoami\nroot\n"
        "$ id\nuid=0(root) gid=0(root) groups=0(root)\n"
        "$ id nobody\nuid=65534(nobody) gid=65534(nobody) groups=65534(nobody)\n"
        "$ id nemo\nid: nemo: no such user\nsh: exit 1\n$ \n"
    ), out


def test_whoami_gives_the_number_without_a_name(shell):
    out = said(shell, "whoami\n")
    assert out == (
        "$ whoami\nwhoami: cannot find name for user ID 0\nsh: exit 1\n$ \n"
    ), out


def test_kill_ends_a_server_and_init_starts_it_again(shell):
    result = session(shell, "/bin/kill 0\n/bin/kill 99\n/bin/kill x\n/bin/kill 4\nps\n")
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out.startswith(
        "$ /bin/kill 0\nkill: 0: not allowed\nsh: exit 1\n"
        "$ /bin/kill 99\nkill: 99: no such process\nsh: exit 1\n"
        "$ /bin/kill x\nusage: kill [-SIGNAL] PID... | kill -l\nsh: exit 2\n"
        "$ /bin/kill 4\n"
    ), out
    assert "process 4 killed" in result.console
    assert "init: pipe ended, starting it again" in result.console
    # Its pages: its own four, and its pipes' buffers in its heap.
    k = result.image.symbols
    ring = k["NHANDLE"] // 2 * 729  # tryst/piped: NPIPE pipes of SIZE trytes
    pages = k["PAGES_PER_PROCESS"] + -(-ring // k["PAGE"])
    assert re.search(rf" 0 +0 +receive +{pages} +\d+ piped\n", out), out


def test_kill_takes_a_signal_by_name_or_number(shell):
    # Each names a signal, or there would be no word on process 99.
    good = ("-INT", "-int", "-SigInt", "-s TERM", "-s 9", "-0", "-30", "-ttou")
    bad = ("-SIG", "-IN", "-INTS", "-31", "-1234567")
    typed = "".join(f"/bin/kill {s} 99\n" for s in good + bad)
    typed += "/bin/kill -s IN 99\n/bin/kill -s\n/bin/kill -\n/bin/kill -9 -4\n"
    out = said(shell, typed)
    usage = "usage: kill [-SIGNAL] PID... | kill -l\nsh: exit 2\n"
    assert out == (
        "".join(
            f"$ /bin/kill {s} 99\nkill: 99: no such process\nsh: exit 1\n" for s in good
        )
        + "".join(
            f"$ /bin/kill {s} 99\nkill: {s}: no such signal\nsh: exit 2\n" for s in bad
        )
        + "".join(f"$ /bin/kill {s}\n{usage}" for s in ("-s IN 99", "-s", "-", "-9 -4"))
        + "$ \n"
    ), out


def test_kill_lists_every_signal(shell):
    names = {n for n in fs.L if re.fullmatch(r"SIG[A-Z]+[12]?", n)} - {"SIGFRAME"}
    want = sorted((fs.L[n], n[3:]) for n in names)
    assert len(want) == 16, want
    listed = "".join(f"{n:>2} {name}\n" for n, name in want)
    assert said(shell, "/bin/kill -l\n") == f"$ /bin/kill -l\n{listed}$ \n"


def test_kill_goes_on_after_a_process_that_is_not_there(shell):
    out = said(shell, "spin &\n/bin/kill 98 $! 99\nwait\n")
    assert re.search(
        r"\nkill: 98: no such process\nkill: 99: no such process\nsh: exit 1\n", out
    ), out
    assert "[1] exit 143  spin\n" in out, out  # SIGTERM


def test_sleep_waits_its_ticks(shell):
    out = said(shell, "uptime\nsleep 3000000\nuptime\nsleep\n")
    ups = [int(n) for n in re.findall(r"(\d+) ticks", out)]
    assert ups[1] - ups[0] >= 3_000_000
    assert out.endswith(
        "$ sleep\nusage: sleep TICKS | sleep NUMBER{s|ms|us}\nsh: exit 2\n$ \n"
    )


def test_sleep_waits_real_time(shell):
    # With a fixed clock the monotonic clock moves a microsecond a tick,
    # so real time shows in ticks.
    # so 1.5 s takes as long as 1,500,000 ticks, starting sleep and
    # uptime included.
    typed = (
        "uptime\nsleep 1500000\nuptime\nsleep 1.5s\nuptime\n"
        "sleep 1500ms\nuptime\nsleep 2x\nsleep .5s\n"
    )
    out = said(shell, typed, clock=1795829400, max_steps=30_000_000)
    ups = [int(n) for n in re.findall(r"(\d+) ticks", out)]
    ticks, seconds, millis = (ups[k + 1] - ups[k] for k in range(3))
    assert seconds >= 1_500_000 and millis >= 1_500_000
    # With checks, starting each sleep costs more and varies more: as much
    # as 117,454 apart (measured 2026-12-28 at three harts, #234, B4c-3),
    # against 59,866 without.
    off = 200_000 if CHECKED else 100_000
    assert abs(seconds - ticks) < off and abs(millis - ticks) < off
    usage = "usage: sleep TICKS | sleep NUMBER{s|ms|us}\nsh: exit 2\n"
    assert out.endswith(f"$ sleep 2x\n{usage}$ sleep .5s\n{usage}$ \n"), out


def test_sleep_takes_a_fraction_of_any_unit(shell):
    # 1.25 s three ways; the digits past a nanosecond count for nothing.
    times = ("1.25s", "1250.0ms", "1249999.999999us")
    typed = "uptime\n" + "".join(f"sleep {t}\nuptime\n" for t in times)
    bad = ("1.s", "1.5", "1.5m", "1s2", "-1", "1234567890")
    out = said(
        shell,
        typed + "".join(f"sleep {t}\n" for t in bad),
        clock=1795829400,
        max_steps=30_000_000,
    )
    ups = [int(n) for n in re.findall(r"(\d+) ticks", out)]
    # Starting sleep and uptime takes some 450,000 more, and with checks at
    # three harts as much as 653,004: measured 2026-12-28 with the records'
    # locks (#234, B4c-2a), against 608,312 on main. With every write to a
    # record asserting its lock (B4c-3, measured the same day): at most
    # 552,361, and with checks 695,801 to 1,065,746. A whole unit too many,
    # 2 s, would take at least 2,695,801 there (reasoned from that least):
    # the bound with checks sits between.
    longest = 2_500_000 if CHECKED else 2_000_000
    for k in range(3):
        assert 1_249_999 <= ups[k + 1] - ups[k] < longest, ups
    usage = "usage: sleep TICKS | sleep NUMBER{s|ms|us}\nsh: exit 2\n"
    assert out.endswith("".join(f"$ sleep {t}\n{usage}" for t in bad) + "$ \n"), out


def test_sleep_counts_the_fraction_of_a_millisecond(shell):
    def slept(time):
        result = run_image(
            shell,
            input=f"uptime\nsleep {time}\nuptime\n",
            disk=bin_disk(),
            clock=1795829400,
            max_steps=30_000_000,
            harts=1,
            seed=1,
        )
        before, after = map(int, re.findall(r"(\d+) ticks", result.after_boot))
        return after - before

    assert 800 <= slept("900.900ms") - slept("900.000ms") <= 1000


def test_top_gives_a_busy_process_its_share_and_a_stopped_one_its_state(shell):
    # On one hart: spin has all top leaves it between two screens, and
    # nothing once it is stopped.
    typed = "spin &\ntop -n 2\n/bin/kill -STOP $!\ntop -n 2\n/bin/kill -9 $!\n"
    result = run_image(
        shell, input=typed, disk=bin_disk(), harts=1, max_steps=60_000_000
    )
    out = result.after_boot
    rows = re.findall(r"^ +\d+ +8 (\w+) +\d+ +([\d.]+) +\d+ spin$", out, re.M)
    assert [r[0] for r in rows] == ["ready", "ready", "stopped", "stopped"], out
    assert 50.0 < float(rows[1][1]) <= 100.0 and rows[3][1] == "0.0", rows
    tasks = re.findall(r"^Tasks:.*$", out, re.M)
    assert tasks[1] == (
        "Tasks:  11 total,   1 running,   1 ready,   9 waiting,   0 zombie"
    )
    assert tasks[3] == (
        "Tasks:  11 total,   1 running,   0 ready,  10 waiting,   0 zombie"
    )


def test_top_shows_a_screen_each_period(shell):
    from tests import kernel

    out = said(shell, "top -n 2\ntop -n 0\n", max_steps=40_000_000)
    screens = out.split("\x1b[H\x1b[2J")
    assert len(screens) == 3
    for n, screen in enumerate(screens[1:]):
        lines = screen.splitlines()
        assert re.fullmatch(
            r"top - \d\d:\d\d:\d\d up \d+:\d\d:\d\d, trylobite 0\.1\.0, "
            r"load average: \d+\.\d\d, \d+\.\d\d, \d+\.\d\d",
            lines[0],
        ), lines[0]
        # The first screen may come before the shell has gone on to wait for top
        # and consd has dealt with its line: either may still be ready, or
        # running on another hart.
        tasks = r"Tasks: +10 total, +1 running, +0 ready, +9 waiting, +0 zombie"
        if n == 0:
            tasks = (
                r"Tasks: +10 total, +[123] running, +[012] ready, +[789] waiting, "
                r"+0 zombie"
            )
        assert re.fullmatch(tasks, lines[1]), lines[1]
        total, *states = map(int, re.findall(r"\d+", lines[1]))
        assert sum(states) == total, lines[1]
        cpus = lines[2 : 2 + kernel.HARTS]
        locks = []
        for cpu in cpus:
            m = re.fullmatch(
                r"%Cpu-?\d *: +([\d.]+) us, +([\d.]+) sy, +([\d.]+) lk, "
                r"+([\d.]+) id",
                cpu,
            )
            assert m, cpu
            assert 99.0 <= sum(float(x) for x in m.groups()) <= 100.0, cpu
            locks.append(float(m[3]))
            # top waits a period between screens, so from the second on
            # every hart was idle for most of it (about 84% for top's).
            if n > 0:
                assert float(m[4]) >= 50.0, cpu
        # The first screen counts from each hart's start: the boot, where
        # several harts take the kernel's lock in turn, so one of them waited
        # for it. With one hart there is nobody to wait for.
        if n == 0:
            assert (max(locks) > 0) == (kernel.HARTS > 1), cpus
        mem = lines[2 + kernel.HARTS]
        m = re.fullmatch(
            r"Mem   : +243 pages total, +(\d+) free, +(\d+) used  "
            r"\(19,683 trytes a page\)",
            mem,
        )
        assert m and int(m[1]) + int(m[2]) == 243, mem
        table = lines[4 + kernel.HARTS :]
        header = "PID PPID STATE PAGES CPU% TIME NAME"
        assert table[0].split() == header.split()
        assert re.fullmatch(r" +9 +8 run +\d+ +\d+\.\d +\d+ top", table[10]), table[10]
    assert out.endswith("$ top -n 0\nusage: top [-n COUNT]\nsh: exit 2\n$ \n")


def test_df_counts_blocks_and_inodes(shell):
    # Another file if the programs happen to fill a whole percentage, for
    # rounding is to show.
    for files in ({}, {"filler": "x" * 5000}):
        on = bin_disk(**files)
        blocks = on[1]
        out = said(shell, "df\nwrite notes hello\ndf\n", on)
        rows = [line.split() for line in out.splitlines() if line.startswith("disk0")]
        before, after = ([int(n.rstrip("%")) for n in row[1:7]] for row in rows)
        if before[1] * 100 % blocks:
            break
    assert before[0] == after[0] == blocks
    assert before[1] + before[2] == blocks
    assert before[1] * 100 % blocks  # so that rounding shows
    assert before[3] == -(-before[1] * 100 // blocks)
    assert after[1] == before[1]  # the new file is inline: no block
    # Inodes take no room of their own: the free ones are as many as the
    # free blocks would hold, and the total those and the ones in use.
    per = fs.L["INODES_PER_BLOCK"]
    assert (before[5], after[5]) == (before[2] * per, after[2] * per)
    assert after[4] - after[5] == before[4] - before[5] + 1  # its inode


@pytest.mark.parametrize(
    "command",
    [
        "free",
        "df",
        "dmesg",
        "uptime",
        "ps",
        "id",
        "whoami",
        "top -n 1",
        "/bin/kill -l",
    ],
)
def test_a_report_that_cannot_be_written_exits_with_1(shell, command):
    # Standard output is /bin, open only to read.
    typed = f"{command} < /bin >&0\n"
    assert said(shell, typed, bin_disk(users=True)) == f"$ {typed}sh: exit 1\n$ \n"


def test_uptime_counts_days(shell):
    out = said(shell, "sleep 90000s\nuptime\nsleep 90000s\nuptime\n", clock=0)
    assert re.search(r"\nup 1 day, 01:00:\d\d, \d+ ticks", out), out
    assert re.search(r"\nup 2 days, 02:00:\d\d, \d+ ticks", out), out


def test_uptime_counts_ticks_past_a_word(shell):
    # The low word of the clock ends at 3,812,798,742,493 ticks.
    typed = "sleep 4320000s\nuptime\n"
    out = said(shell, typed, clock=0, max_steps=250_000_000)
    assert re.search(r"\nup 50 days, 00:00:\d\d, 432000\d{7} ticks", out), out


def test_dmesg_ends_after_the_log_has_wrapped(shell):
    size = fs.L["LOG_SIZE"]
    n = size // len("trylobite: process 9 exited with code 3\n") + 20
    on = bin_disk()
    # 102,362,533 steps with checks at three harts, measured 2026-12-28 with
    # the records' locks (#234, B4c-2a); 96,235,892 on main.
    said(shell, "fail\n" * n + "dmesg > out\n", on, max_steps=150_000_000)
    log = fs.Filesystem.load(on[0]).read("out")
    assert size - 200 < len(log) < size + 200
    assert log.count("exited with code 3\n") > 400
