"""The kernel's shutdown once init has died (tryst/kernel/down.tst,
docs/kernel.md, When init dies). init here is made to die as it reaps its
first child: a sleep that /etc/init names, so that says when."""

import re
import shutil

import pytest

from tests.kernel import ROOT, _assemble, bin_disk, kernel_with, run_image
from tests.kernel import run as run_kernel
from tests.test_spawnw import program
from tools.fs import Filesystem, L, program_file

PANIC = "j     init$tryst_panic"
FAULT = "lw    t0, 0(zero)  # nothing is there"
LOGC, RESPAWN = (ROOT / "tests" / n for n in ("logc.tst", "respawn.tst"))
DOWN = "trylobite: init has died, shutting down\n"
OFF = "trylobite: every server is done, powering off\n"
BUSY = "trylobite: a server is still busy, powering off\n"


def replaced(text: str, old: str, new: str) -> str:
    assert text.count(old) == 1, old
    return text.replace(old, new)


def dying(how: str, pipe: str | None = None, kernel: str | None = None):
    """shell.s with an init that does `how` when it waits for a child that
    has ended, and `pipe`, if given, as its pipe server; `kernel`, if given,
    the kernel to include (kernel_with)."""
    init = replaced(
        (ROOT / "servers/init/init.s").read_text(),
        "init_sys:\n",
        f"init_sys: li t0, SYS_WAIT\n        bne   a0, t0, 9f\n        {how}\n9:\n",
    )
    init = replaced(init, '"init-tryst.s"', '"servers/init/init-tryst.s"')
    source = replaced(
        (ROOT / "shell.s").read_text(),
        '        .include "servers/init/init.s"\n',
        init,
    )
    if kernel is not None:
        source = replaced(source, '.include "include/kernel.s"', f'.include "{kernel}"')
    if pipe is not None:
        source = replaced(source, ".equ  INIT_PIPED, 7", ".equ  INIT_PIPED, 10")
        source = replaced(source, ".equ  NPROG, 10", ".equ  NPROG, 11")
        source += f"""
        .section prog10, (P_PROG0 + 10 + FS_PAGES - 1 + IP_PAGES - 1) * PAGE, V_USER
        .gp   USER_GP
{pipe}
"""
    return _assemble(["-"], stdin=source)


@pytest.fixture(scope="module")
def panics():
    return dying(PANIC)


def run(image, typed: str, etc: str = "pipe\n", after: int = 5_000_000, **files):
    """What the console showed from init's end on, and the disk, for an init
    that dies `after` ticks from the start of /etc/init's programs."""
    disk = bin_disk(
        etc_init=f"{etc}/bin/sleep {after}\n",
        programs=(LOGC, RESPAWN),
        **files,
    )
    result = run_image(image, input=typed, disk=disk, max_steps=100_000_000)
    assert result.exit_code == L["HALT_INIT"], result.console
    before, down, console = result.after_boot.partition(DOWN)
    assert down, result.console
    assert "trylobite: process 0 faulted" in before
    made = Filesystem.load(disk[0])
    made.check()
    return console, made


VI = "sh -c 'echo dd; sleep 60000000' | vi notes\n"


@pytest.mark.parametrize("how", [PANIC, FAULT])
def test_programs_save_and_the_machine_powers_off(how):
    console, made = run(dying(how), VI, notes="one\ntwo\n")
    assert "vi: input ended, changes saved in notes.save\n" in console
    assert made.read("notes.save") == "two\n"
    assert made.read("notes") == "one\ntwo\n"
    assert console.endswith(OFF)


def test_an_init_that_panics_says_so(panics):
    disk = bin_disk(etc_init="/bin/sleep 1000000\n")
    result = run_image(panics, input="", disk=disk)
    cause = "init: panic\ntrylobite: process 0 faulted, cause 5 at address "
    assert cause in result.console


def test_a_stopped_program_saves_too(panics):
    # A script of init's own runs vi: no shell at the console sets it going.
    console, made = run(
        panics,
        "sleep 2000000\nkill -STOP 9\nsleep 60000000\n",
        etc="pipe\n/bin/sh /script\n",
        script=VI.replace("notes", "/notes"),
        notes="one\ntwo\n",
    )
    assert made.read("notes.save") == "two\n", console
    # In the first round, not as an orphan once the script has ended.
    assert "vi: input ended" in console.partition("process 5 killed\n")[0]
    assert console.endswith(OFF)


def test_logd_outlives_what_logs_to_it_and_writes_its_lines(panics):
    # logd is process 4, the shell 7 and logc, which init did not start, 8.
    console, made = run(
        panics,
        "logc open name:one part:tail burst:60 sleep:60000\n",
        etc="device log /sbin/logd\n",
        after=3_000_000,
    )
    killed = re.findall(r"process (\d+) killed\n", console)
    assert killed[0] == "8" and set(killed) == {"4", "7", "8"}, console
    lines = made.read("var/log/one/current").splitlines()
    assert len(lines) == 60 and lines[0].endswith(" tail" + "b" * 79)
    assert console.endswith(OFF)


# Init dies between two of respawn's programs, or as one runs, which then ends as
# it would have: which of the two depends on how fast the kernel is.
@pytest.mark.parametrize("after", (1_960_000, 1_990_000, 2_020_000, 2_050_000))
def test_no_program_starts_and_one_that_stays_is_killed(panics, after):
    console, _ = run(panics, "respawn\n", after=after)
    before, _, refused = console.partition("respawn: not allowed\n")
    assert before.count("respawn: started\n") <= 1, console
    assert "respawn: started" not in refused, console
    # Refused ten times a second for as long as it may stay: both rounds, 76
    # times, where one is 38 (2026-12-24). Without the second, init's own
    # programs would be killed unasked.
    assert 60 < console.count("respawn: not allowed\n") < 110, console
    assert re.search(r"process \d+ killed\n", console)
    assert console.endswith(OFF)


def test_a_program_of_inits_own_gets_its_round(panics):
    # respawn, which SIGTERM does not end, is refused ten times a second for all of
    # the second round, 39 times, the first having nobody to wait for.
    console, _ = run(panics, "", etc="pipe\n/bin/respawn\n", after=2_000_000)
    assert 30 < console.count("respawn: not allowed\n") < 55, console
    assert console.endswith(OFF)


def test_a_server_that_waits_for_anothers_answer_is_not_done():
    # Nobody is ready: one server's call is held by the other, which is in receive
    # until its alarm, as a disk's server is until its interrupt.
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        csrr  a1, time
        li    t0, 200000
        add   a1, a1, t0
        li    a2, 0                  # the time's high word
        li    a0, SYS_SLEEP
        sys
        {FAULT}
"""
    asks = """
        .gp   USER_GP
        li    a0, SYS_CALL
        li    a1, 1
        li    a2, 1
        li    a3, 0
        sys
        li    a0, SYS_PUTS
        la    a1, 2f
        sys
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
2:      .string "answered\\n"
"""
    answers = """
        .gp   USER_GP
        li    a0, SYS_RECEIVE
        sys
        mv    s0, a0
        csrr  a1, time
        li    t0, 1000000
        add   a1, a1, t0
        li    a2, 0                  # the time's high word
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys
1:      li    a0, SYS_RECEIVE        # init's end is told too
        sys
        li    t0, NOTE_ALARM
        bne   a1, t0, 1b
        li    a0, SYS_REPLY
        mv    a1, s0
        li    a2, 0
        sys
        j     1b
"""
    console = run_kernel(init, answers, asks).console
    assert console.endswith(DOWN + "answered\n" + OFF), console


def test_a_server_finishes_what_it_was_asked_first():
    # Two million turns for its first call: init dies, and the caller with
    # it, during them.
    pipe = """
        li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, PIPE_PROTOCOL
        sys
        li    a0, SYS_RECEIVE
        sys
        li    s0, 2000000
2:      addi  s0, s0, -1
        bnez  s0, 2b
        la    a1, 4f
        li    a0, SYS_PUTS
        sys
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
3:      .string "pipe"
4:      .string "pipe: done\\n"
"""
    console, _ = run(dying(PANIC, pipe), "ls | ls\n", after=1_000_000)
    assert console.endswith("pipe: done\n" + OFF)
    assert "process 6 killed\n" in console.partition("pipe: done")[0]


def test_a_server_that_never_rests_does_not_keep_the_machine_on():
    pipe = """
        li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, PIPE_PROTOCOL
        sys
        li    a0, SYS_RECEIVE        # at rest until init has died
        sys
        j     .
3:      .string "pipe"
"""
    console, _ = run(dying(PANIC, pipe), "ls | ls\n", after=2_000_000)
    assert console.endswith(BUSY)


def test_a_program_whose_parent_has_ended_goes_in_the_first_round(panics):
    # The sleep is nobody's once sh has ended, and not init's: it goes before the
    # shell does, which init started.
    console, _ = run(panics, "sh -c 'sleep 60000000 & ps'\n", etc="pipe\n")
    killed = re.findall(r"process (\d+) killed\n", console)
    assert len(killed) == 2 and int(killed[0]) > int(killed[1]), console


def test_no_stage_waits_for_a_program_that_has_ended():
    # The sleep init was waiting for is a zombie, and the shell ends when asked: so
    # there is only the last stage to wait for, which a dot every fifth of it counts.
    pipe = """
        li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, PIPE_PROTOCOL
        sys
1:      csrr  a1, time
        li    t0, DOWN_WAIT / 5
        add   a1, a1, t0
        li    a2, 0                  # the time's high word
        li    a0, SYS_SLEEP
        sys
        li    a0, SYS_PUTC
        li    a1, '.'
        sys
        j     1b
3:      .string "pipe"
"""
    console, _ = run(dying(PANIC, pipe), "", after=2_000_000)
    assert console.endswith(BUSY)
    assert 4 <= console.count(".") <= 6, console


def test_a_program_asleep_in_receive_is_no_server():
    # It blocks SIGTERM, so the machine stays on for its rounds, though nothing is
    # ready and nobody left is asleep in anything but receive.
    child = f"""
        li    a0, SYS_SIGMASK
        li    a1, SIG_BLOCK
        li    a2, {2 ** L["SIGTERM"]}
        sys
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""
    trytes = list(program_file(program(child)))
    init = f"""
        .gp   USER_GP
        li    a0, SYS_WINDOW
        li    a1, 0
        sys
        la    a0, file
        li    a1, V_BLOCK - 9841
        li    a2, {len(trytes)}
        call  copy
        li    a0, SYS_SPAWNW
        li    a1, 0
        li    a2, FOR_SELF
        li    a3, 0
        li    a4, 0
        li    a5, KEEP_ID
        sys
        csrr  a1, time
        li    t0, 100000
        add   a1, a1, t0
        li    a2, 0
        li    a0, SYS_SLEEP
        sys
        {FAULT}
copy:   lt    t0, 0(a0)
        st    t0, 0(a1)
        addi  a0, a0, 1
        addi  a1, a1, 1
        addi  a2, a2, -1
        bnez  a2, copy
        ret
file:   .tryte {", ".join(map(str, trytes))}
"""
    console = run_kernel(init).console
    assert "trylobite: process 1 killed\n" in console, console
    assert console.endswith(OFF)


def test_the_file_server_may_be_gone_too(panics):
    # init dies as it reaps the file server.
    console, _ = run(panics, "kill 3\n", after=60_000_000)
    assert console.endswith(OFF)


# The clock looks at a stage's time without PROC (sched.tst, wake_sleepers),
# and every hart's clock comes due at it at once: two that both find it up
# must step once, or the second skips the next stage's wait, here powering
# off at the last as if a server were still busy. Three harts, each
# held between the look and down::due (down_hold) for longer than a slice,
# so that another's clock finds the time up too. Only one that found it
# up is held: a hart that looked a little before, held as long, would step
# it late and alone (MEASURED 2026-12-31 with C3's timing: 32 looks, none
# up, down_early 0). Timing, MEASURED 2026-12-31 plain: harts 1 and 0 came
# to the hold at 752,936 and 753,020, the stage's time. The precondition
# below, down_early, says whether two still do.
DOWN_HELD = 30_000  # ticks (khold_ticks)


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_two_harts_that_find_a_stages_time_up_step_it_once():
    kernel = kernel_with(
        "data.s", "down_hold: .word 0", f"down_hold: .word {DOWN_HELD}"
    )
    image = dying(PANIC, kernel=str(kernel))
    disk = bin_disk(
        etc_init="pipe\n/bin/respawn\n/bin/sleep 2000000\n",
        programs=(LOGC, RESPAWN),
    )
    again = (disk[0].with_suffix(".again"), disk[1])  # for words' rerun
    shutil.copyfile(disk[0], again[0])
    result = run_image(image, input="", disk=disk, harts=3, max_steps=300_000_000)
    assert result.exit_code == L["HALT_INIT"], result.console
    console = result.after_boot.partition(DOWN)[2]
    (early,) = result.words([image.labels["down_early"] + image.symbols["KOFF"]], again)
    assert console.endswith(OFF), (early, console[-300:])  # not BUSY
    assert "respawn: not allowed\n" in console, console  # respawn ran into it
    assert early >= 1, early  # precondition: a second hart found it up
