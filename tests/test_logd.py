"""sbin/logd, the log server (#333,
docs/superpowers/specs/2026-12-18-log-server-design.md): tests/logc.tst
opens /dev/log and writes, and what is in /var/log is read from the disk
once the machine has stopped."""

import re
import time

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import BLOCK_BYTES, Filesystem, L

LOGC, FILL, ASUSER = (
    ROOT / "tests" / n for n in ("logc.tst", "fill.tst", "asuser.tst")
)
TSTDEV = ROOT / "tests" / "tstdev.tst"
SPACED, LATEOPEN = (ROOT / "tests" / n for n in ("spaced.tst", "lateopen.tst"))
NOON = 1_800_014_400  # 2027-01-15T12:00:00Z
LINE = re.compile(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z) (\d+)(\+?) (.*)")
# Long enough for the writer thread to have written and rotated what was
# queued: what is still in memory when the machine stops is lost. The
# machine is idle for most of it, which costs a test nothing.
SETTLE = "sleep:5000"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def run(
    shell, typed: str, conf: str | None = None, files=None, steps=100_000_000, **options
):
    """What the console showed after the boot, without the kernel's lines,
    and the disk; conf is /etc/logd and files, path to text, are put on
    the disk first."""
    disk = bin_disk(programs=(LOGC, FILL, ASUSER), etc_init="device log /sbin/logd\n")
    if conf is not None or files:
        made = Filesystem(disk[0].read_bytes())
        if conf is not None:
            made.write("etc/logd", conf)
        for path, text in (files or {}).items():
            at = ""
            for part in path.split("/")[:-1]:
                at = f"{at}/{part}".lstrip("/")
                if part not in [
                    n for n, _ in made.listdir(at.rpartition("/")[0] or "/")
                ]:
                    made.mkdir(at)
            made.write(path, text)
        disk[0].write_bytes(made.image.read_bytes())
    options.setdefault("clock", NOON)
    result = run_image(
        shell, input=typed + "exit\n", disk=disk, max_steps=steps, **options
    )
    assert result.exit_code == 0, result.console
    console = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    made = Filesystem.load(disk[0])
    made.check()
    return console, made


def log(made, name: str, file: str = "current") -> list[tuple[str, str, str, str]]:
    """The lines of a log file: time, process, `+` or nothing, text."""
    text = made.read(f"var/log/{name}/{file}")
    assert text == "" or text.endswith("\n")
    found = [LINE.fullmatch(line) for line in text.splitlines()]
    assert all(found), text
    return [m.groups() for m in found]


def texts(made, name: str, file: str = "current") -> list[str]:
    return [line[3] for line in log(made, name, file)]


def numbers(made, name: str) -> list[str]:
    return sorted(n for n, _ in made.listdir(f"var/log/{name}"))


def test_lines_are_stamped_and_kept(shell):
    console, made = run(
        shell,
        "logc open name:one say:first part:sec 'part:ond\\r\\nthird\\n' "
        f"'thread:fourth\\nla' thread:st close {SETTLE}\n"
        f"logc open name:one say:again {SETTLE}\n",
    )
    lines = log(made, "one")
    assert [line[3] for line in lines] == [
        "first", "second", "third", "fourth", "last", "again",
    ]  # fmt: skip
    assert {line[0][:17] for line in lines} == {"2027-01-15T12:00:"}
    assert [line[0] for line in lines] == sorted(line[0] for line in lines)
    # One process, whichever thread wrote or left a line unfinished, then
    # another.
    assert len({line[1] for line in lines[:5]}) == 1
    assert lines[5][1] != lines[0][1]
    assert "say 6\npart 3\npart 11\nthread 9\nthread 2\nclose 0\n" in console
    assert numbers(made, "one") == ["current"]
    assert made.stat("var/log/one/current").mode & 0o777 == 0o640
    assert made.stat("var/log/one").mode & 0o777 == 0o755


def test_what_is_refused(shell):
    name = "x" * L["LOG_NAME_MAX"]
    console, made = run(
        shell,
        "logc open say:early set:1,1,0,0 read name: name:Up name:a/b name:.. "
        f"name:{name}y name:{name} name:two bad say:fine {SETTLE}\n"
        f"asuser 100 100 /bin/logc open\n",
    )
    wrong, memory = L["E_INVAL"], L["E_FAULT"]
    assert (
        f"open 0\nsay {wrong}\nset {wrong}\nread {L['E_BADF']}\n"
        + f"name {wrong}\n" * 5
        + f"name 0\nname {wrong}\nbad {memory}\nsay 5\n"
    ) in console, console
    assert "open: permission denied\n" in console, console
    assert texts(made, name) == ["fine"]
    assert sorted(n for n, _ in made.listdir("var/log")) == [name]


def test_a_long_line_is_cut_and_said_to_go_on(shell):
    _, made = run(shell, f"logc open name:long long:5000 say:after {SETTLE}\n")
    assert [(line[2], len(line[3])) for line in log(made, "long")] == [
        ("", 4096), ("+", 904), ("", 5),
    ]  # fmt: skip


def test_a_log_is_rotated_by_size_and_the_newest_kept(shell):
    console, made = run(
        shell,
        "logc open name:turn set:1,3,-1,-1 "
        + " ".join(f"many:40 {SETTLE}" for _ in range(6))
        + "\n",
        steps=400_000_000,
    )
    assert "many 0\n" * 6 in console, console
    assert numbers(made, "turn") == ["1", "2", "3", "current"]
    for file in ("1", "2", "3", "current"):
        assert 0 < made.stat(f"var/log/turn/{file}").size <= 1024
    kept = [t for f in ("3", "2", "1", "current") for t in texts(made, "turn", f)]
    want = [f"line {i}" for _ in range(6) for i in range(1, 41)]
    assert len(kept) < len(want)  # some went, the oldest
    assert kept == want[-len(kept) :]
    assert kept[-1] == want[-1] and len(kept) > 90  # three files' worth


def test_a_line_the_power_cut_is_ended_first(shell):
    cut = "2027-01-15T11:59:59.000Z 9 cut sho"
    _, made = run(
        shell,
        f"logc open name:cut say:one {SETTLE} say:two {SETTLE}\n",
        files={"var/log/cut/current": cut},
    )
    assert texts(made, "cut") == ["cut sho", "one", "two"]


def test_a_file_being_read_stops_no_rotation(shell):
    # One holds `current` as it is rotated away and past keep; it is still
    # whole for its reader, and goes with the first rotation after.
    fill = f"many:30 {SETTLE} "
    console, made = run(
        shell,
        f"logc open name:busy set:1,1,-1,-1 say:oldest {SETTLE} "
        f"hold:/var/log/busy/current {fill * 4}held\n"
        f"logc open name:busy {fill * 2}\n",
        steps=400_000_000,
    )
    assert int(re.search(r"held (\d+)", console)[1]) > 500, console
    assert numbers(made, "busy") == ["1", "current"]
    assert "dropped" not in console and "logd: busy" not in console, console


def test_the_console_copy_has_no_stamp(shell):
    console, made = run(
        shell,
        f"logc open name:loud set:-1,-1,-1,1 say:hear-this {SETTLE}\n"
        f"logc open name:quiet say:not-this {SETTLE}\n",
    )
    assert console.splitlines().count("hear-this") == 1, console
    assert "not-this" not in console.replace("say:not-this", "")
    assert texts(made, "loud") == ["hear-this"]
    assert texts(made, "quiet") == ["not-this"]


def test_logds_own_lines_always_reach_the_console(shell):
    console, made = run(
        shell,
        f"logc open name:logd set:-1,-1,-1,0 open name:logd set:0,-1,-1,0 {SETTLE}\n",
    )
    said = "logd: logd: log.size is out of range: the default is used"
    assert said in console.splitlines(), console
    assert texts(made, "logd") == [said]


def test_etc_logd_gives_the_defaults_and_what_is_wrong_is_said(shell):
    console, made = run(
        shell,
        f"logc open name:conf set:-1,0,-1,-1 many:120 {SETTLE} many:120 {SETTLE}\n",
        conf="# small\nsize=1\nkeep=2\nage=x\n",
        steps=400_000_000,
    )
    said = [
        "logd: /etc/logd: age=x: left out",
        "logd: conf: log.keep is out of range: the default is used",
    ]
    # Not by line: the first may come among what the shell echoes.
    for line in said:
        assert line + "\n" in console, console
    assert texts(made, "logd") == said
    assert numbers(made, "conf") == ["1", "2", "current"]


def test_what_the_buffer_cannot_hold_is_dropped_and_counted(shell):
    console, made = run(
        shell, f"logc open name:flood burst:400 {SETTLE} say:after {SETTLE}\n"
    )
    assert "burst 32000\n" in console  # taken whole all the same
    lines = texts(made, "flood")
    gaps = [
        int(m[1]) for t in lines if (m := re.fullmatch(r"logd: (\d+) lines dropped", t))
    ]
    assert gaps and sum(gaps) + lines.count("b" * 79) == 400, lines
    assert lines[-1] == "after"


def test_a_full_disk_is_said_once_and_the_log_goes_on_after(shell):
    console, made = run(
        shell,
        f"logc open name:full say:before {SETTLE}\nfill /fill\n"
        f"logc open name:full long:4000 {SETTLE} long:4000 {SETTLE} "
        f"long:4000 {SETTLE} long:4000 {SETTLE} long:4000 {SETTLE} long:4000 {SETTLE}\n"
        f"rm /fill\nlogc open name:full say:after {SETTLE}\n",
        steps=600_000_000,
    )
    said = "logd: full: no space left: its lines are dropped until it can be written"
    assert console.splitlines().count(said) == 1, console
    text = made.read("var/log/full/current")
    whole = [m[4] for line in text.splitlines() if (m := LINE.fullmatch(line))]
    assert whole[0] == "before" and whole[-1] == "after"
    gap = re.fullmatch(r"logd: (\d+) lines dropped", whole[-2])
    assert gap and int(gap[1]) + whole.count("x" * 4000) == 6, whole


def test_old_files_go_by_age(shell):
    old = "2020-01-01T00:00:00.000Z 9 old\n"
    files = {
        f"var/log/{name}/{n}": old
        for name in ("aged", "kept")
        for n in ("1", "2", "note")
    }
    # Ten years on, so that what the host wrote now is old; an hour of
    # sleep for logd's look.
    _, made = run(
        shell,
        "logc open name:aged set:-1,-1,30,-1 open name:kept sleep:3700000\n",
        files=files,
        clock=2_100_000_000,
        steps=2_000_000_000,
    )
    assert numbers(made, "aged") == ["note"]
    assert numbers(made, "kept") == ["1", "2", "note"]


def test_what_was_written_before_a_disk_filled_is_not_counted_as_dropped(shell):
    # fill takes the last block between the two writes a chunk that crosses
    # a block's end is made with. When that is depends on the harts and on
    # the blocks free: some 40 ms long, and the later the lines come, the
    # fewer are written. So it is searched for, and the count holds in
    # every try. With some numbers of free blocks there is no such moment,
    # so a file of a few blocks more is put on the disk until there is: with
    # checks at one hart it took 4 such blocks (2026-12-31, #234 C4a, whose
    # kfold moves the timing), at three 3.
    cut = 14  # of the 50 lines, those written before the block's end
    head = "2027-01-15T11:59:59.000Z 9 "
    old = (head + "a" * (99 - len(head)) + "\n") * 181  # 1,583 short of a block
    early, late = 0, 3000
    written, spare = 50, 0
    while written != cut:
        if late - early <= 5:
            early, late, spare = 0, 3000, spare + 1
            assert spare < 8, "the disk never filled between the two writes"
        ms = (early + late) // 2
        console, made = run(
            shell,
            f"fill /fill & logc sleep:{ms} open name:part burst:50 {SETTLE}\n"
            f"rm /fill\nlogc open name:part say:after {SETTLE}\n",
            files={"var/log/part/current": old, "spare": "x" * (BLOCK_BYTES * spare)},
            steps=900_000_000,
        )
        lines = [
            m[4]
            for line in made.read("var/log/part/current").splitlines()
            if (m := LINE.fullmatch(line))
        ]
        gaps = [
            int(m[1])
            for t in lines
            if (m := re.fullmatch(r"logd: (\d+) lines dropped", t))
        ]
        written = lines.count("b" * 79)
        assert written + sum(gaps) == 50, (ms, lines[181:])
        early, late = (ms, late) if written > cut else (early, ms)
    assert "logd: part: no space left" in console, console


def test_a_directory_with_a_number_for_a_name_costs_no_lines(shell):
    console, made = run(
        shell,
        "logc open name:turn set:1,1,-1,-1 "
        + " ".join(f"many:30 {SETTLE}" for _ in range(4))
        + "\n",
        files={"var/log/turn/7/note": "x"},
        steps=400_000_000,
    )
    assert "logd:" not in console, console
    assert numbers(made, "turn") == ["1", "7", "current"]


def test_logd_outlives_a_machine_out_of_memory(shell):
    console, made = run(
        shell,
        f"logc open name:a say:one {SETTLE} eat logs:200 {SETTLE}\n"
        # Behind a line, and so a directory to make, for each log there was
        # memory for.
        "logc open name:a say:two sleep:6000000\n",
        steps=1_900_000_000,
    )
    refused = re.search(r"^logs (\d+)$", console, re.M)
    assert refused and int(refused[1]) > 0, console  # it did run out
    assert texts(made, "a") == ["one", "two"]


def test_names_do_not_eat_the_spare_memory(shell):
    # The list of logs doubles to 512 while there is memory, so that the
    # later names, more than the spare holds, are all that is asked for.
    console, _ = run(
        shell,
        f"logc logs:260 {SETTLE} eat soak logs:510 {SETTLE}\nls /dev\n",
        steps=1_900_000_000,
    )
    assert "\nsoak 0\n" in console, console
    assert console.split("$ ls /dev\n")[1].startswith("0 log\n"), console


def test_a_long_rotation_fits_the_spare_memory(shell):
    files = {f"var/log/k/{i}": "old\n" for i in range(1, 200)}
    files["var/log/k/current"] = "x" * 1000 + "\n"
    console, made = run(
        shell,
        "logc open name:k set:1,243,-1,-1 "
        + "many:40 sleep:200000 " * 2
        + "eat soak many:40 sleep:200000\nls /dev\n",
        files=files,
        steps=2_900_000_000,
    )
    assert "\nsoak 0\n" in console, console
    assert console.split("$ ls /dev\n")[1].startswith("0 log\n"), console
    # Every line of the three batches is there or counted: with no memory
    # some of the last are dropped. That batch began in a file since
    # rotated, so there was a rotation after `soak`.
    kept = {
        n: [
            m[4]
            for t in made.read(f"var/log/k/{n}").splitlines()
            if (m := LINE.fullmatch(t))
        ]
        for n in ("current", "1", "2", "3", "4", "5")
    }
    said = [t for texts_ in kept.values() for t in texts_]
    gaps = [
        int(m[1]) for t in said if (m := re.fullmatch(r"logd: (\d+) lines dropped", t))
    ]
    assert sum(t.startswith("line ") for t in said) + sum(gaps) == 120, kept
    assert said.count("line 1") == 3 and "line 1" not in kept["current"], kept


def test_a_handle_sets_the_rules_once(shell):
    # svcd sets them and hands the descriptor to a service, which may not.
    console, made = run(
        shell,
        f"logc open name:once set:1,1,-1,-1 set:9,9,9,1 many:120 {SETTLE}\n",
        steps=400_000_000,
    )
    assert f"\nset 0\nset {L['E_INVAL']}\n" in console, console
    assert numbers(made, "once") == ["1", "current"]


def test_what_is_queued_when_the_shell_exits_is_written(shell):
    # No SETTLE: init asks logd to end, which it does with every line on
    # the disk, the unfinished one of a program still running too.
    _, made = run(
        shell,
        "logc open name:late part:tail sleep:3000 &\n"
        "logc sleep:500 open name:last burst:60\n",
    )
    assert texts(made, "last") == ["b" * 79] * 60
    assert texts(made, "late") == ["tail"]


def test_a_killed_logd_writes_its_lines_and_is_started_again(shell):
    console, made = run(
        shell,
        "logc open name:one burst:60\nlogc sleep:3000 bad &\nsleep 1000000\n"
        "kill 4\nsleep 5000000\n"
        f"logc open name:one say:after {SETTLE}\n",
    )
    # At once, not when some program next ends, as the second logc does.
    before = console.partition("bad -")[0]  # the call's failure
    assert "init: /sbin/logd ended, starting it again\n" in before
    assert texts(made, "one") == ["b" * 79] * 60 + ["after"]


def test_sigterm_has_the_lines_written_and_no_files_deleted_by_age(shell):
    # Going through this many old files takes longer than init waits.
    old = {f"var/log/log{k}/{i}": "x\n" for k in range(4) for i in range(1, 41)}
    _, made = run(
        shell,
        "logc open name:log0 open name:log1 open name:log2 open name:log3 burst:60\n",
        conf="age=1\nkeep=243\n",
        files=old,
        # The files are as old as the host's clock makes them.
        clock=int(time.time()) + 40 * 86400,
    )
    assert texts(made, "log3") == ["b" * 79] * 60
    for k in range(4):
        assert {str(i) for i in range(1, 41)} <= set(numbers(made, f"log{k}"))


@pytest.mark.parametrize("spin", range(410, 660, 25))
def test_a_logd_told_more_than_once_to_end_is_not_done(shell, spin):
    # One that exits is not started again. The spinners keep the harts busy,
    # so that a signal comes while the other thread is in its handler, at
    # some of these spacings; they never end, and the run stops at its step
    # limit.
    disk = bin_disk(programs=(SPACED,), etc_init="device log /sbin/logd\n")
    typed = "spin &\n" * 3 + f"spaced 4 60 {spin} 0\nexit\n"
    result = run_image(shell, input=typed, disk=disk, max_steps=30_000_000)
    assert "process 4 killed" in result.console
    assert "process 4 exited" not in result.console


def test_a_logd_that_is_ending_takes_no_new_opens(shell):
    disk = bin_disk(programs=(LATEOPEN,), etc_init="device log /sbin/logd\n")
    typed = "lateopen\nsleep 5000000\nexit\n"
    result = run_image(shell, input=typed, disk=disk, max_steps=100_000_000)
    assert " stray 0\n" in result.console


@pytest.mark.parametrize("long", [5000, 9000])
def test_a_long_bad_line_of_etc_logd_is_said_within_a_line(shell, long):
    # 9,000 is past a whole queue, 5,000 past the longest line.
    console, made = run(
        shell,
        f"logc open name:x say:hi {SETTLE}\n",
        conf="z" * long + "\nsize=0\n",
    )
    said = texts(made, "logd")
    assert "logd: /etc/logd: zzz" in console, said
    assert len(said) == 2 and said[0].startswith("logd: /etc/logd: zzz"), said
    assert said[1] == "logd: /etc/logd: size=0: left out"
    assert max(map(len, said)) <= 4096


def test_a_call_on_a_handle_logd_did_not_give(shell):
    # logd is process 4. An open passed by anyone but the file server has
    # had no look at who asks.
    disk = bin_disk(programs=(TSTDEV, LOGC), etc_init="device log /sbin/logd\n")
    typed = (
        "tstdev ask 4 0\ntstdev ask 4 243\ntstdev ask 4 1000000\n"
        "tstdev pass 4 &\ntstdev ask 10 0\nsleep 300000\n"
        "logc open name:x say:alive\nexit\n"
    )
    out = run_image(shell, input=typed, disk=disk, max_steps=100_000_000).console
    assert "process 4 exited" not in out, out
    assert out.count(f"\n{L['E_BADF']}\n") == 3, out
    assert f"\n{L['E_PERM']}\n" in out, out
    assert "say 6\n" in out
