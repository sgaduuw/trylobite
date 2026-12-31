"""What the kernel tells system tools about itself (tryst/kernel/info.tst,
tryst/kernel/procinfo.tst): its log, a summary of the machine,
each process, a process's name and the user-mode ticks it ran; and waiting
for the clock (sleep), and kill from any process."""

import tomllib

import pytest

from tests.kernel import (
    CHECKED,
    EXIT,
    RAM_PAGES,
    ROOT,
    build,
    exit_with,
    kernel_with,
    run,
    run_image,
    start,
    wait_for,
)
from tests.test_brk import HEAP_START, brk
from tests.test_files import L, report, said
from tests.test_job_control import state
from tests.test_signals import EXIT_A1, RECV_WORD, SPAWN, kill
from tests.test_threads import thread

LOG_SIZE = L["PAGE"]
WORDS = """
        .align 1
info:   .words SYSINFO / 3
pinfo:  .words PROCINFO / 3
"""


def info(at: str = "info") -> str:
    load = "la" if at.startswith("info") else "li"  # a label, or an address
    return f"""
        li    a0, SYS_INFO
        {load}    a1, {at}
        sys"""


def word(label: str, offset: str) -> str:
    return f"        lw    a0, {label} + {offset}"


def puts(label: str) -> str:
    return f"""
        li    a0, SYS_PUTS
        la    a1, {label}
        sys"""


# --- info --------------------------------------------------------------------


def test_info_says_memory_the_process_table_and_harts():
    from tests import kernel

    program = report(
        info(),
        word("info", "SI_PAGES"),
        word("info", "SI_NPROC"),
        word("info", "SI_PROCS"),
        word("info", "SI_HARTS"),
        word("info", "SI_TIME") + "\n        cmp   a0, a0, zero",
        f"""{word("info", "SI_FREE")}
        li    t0, {RAM_PAGES}
        cmp   a0, t0, a0""",
        puts("info + SI_RELEASE"),
        data=WORDS,
    )
    result = run(program)
    assert said(result)[:7] == [0, RAM_PAGES, L["NPROC"], 1, kernel.HARTS, 1, 1]
    assert "0.1.0" in result.console


def test_memory_is_what_the_machine_has():
    # The kernel reads the RAM size register at boot: a build runs on a
    # machine of any size, and boot touches none of the free pages.
    program = report(
        info(),
        word("info", "SI_PAGES"),
        f"""{word("info", "SI_FREE")}
        lw    t0, info + SI_PAGES
        sub   a0, t0, a0""",
        data=WORDS,
    )
    used = said(run(program))[2]
    for pages in (RAM_PAGES + 1, 100_000):
        assert said(run(program, ram_pages=pages)) == [0, pages, used]


def test_ram_past_the_direct_map_goes_unused():
    # The direct map takes mid entries -16 to -1 and reaches page MEM_MAX;
    # the machine may have more (detrytus allows every positive page),
    # which the kernel leaves alone.
    program = report(info(), word("info", "SI_PAGES"), data=WORDS)
    biggest = (3**18 - 1) // 2
    assert said(run(program, ram_pages=biggest)) == [0, L["MEM_MAX"]]
    assert said(run(program, ram_pages=L["MEM_MAX"])) == [0, L["MEM_MAX"]]


def test_info_wants_a_whole_aligned_buffer_of_its_own():
    program = report(
        info("info + 1"),
        info("V_USER + 9840"),  # runs off the end of the page
        info("0"),
        data=WORDS,
    )
    assert said(run(program)) == [L["E_FAULT"]] * 3


def test_stepping_the_clock_moves_the_boot_time_with_it():
    # Init's child steps the clock; uptime in seconds must not jump.
    init = report(
        """
        li    a0, SYS_STEPCLOCK
        li    a1, 3600
        li    a2, 0
        sys""",
        info(),
        word("info", "SI_BOOTED"),
        data=WORDS,
    )
    spawn = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    a1, a0
        li    a0, SYS_WAIT
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys"""
    assert said(run(spawn, init, clock=1_800_000_000)) == [0, 0, 1_800_003_600]


def test_info_says_when_it_booted():
    # The real-time clock at boot, which uptime in seconds counts from:
    # with --clock fixed, a microsecond a tick, boot is well under a second.
    program = report(info(), word("info", "SI_BOOTED"), data=WORDS)
    assert said(run(program, clock=1_800_000_000)) == [0, 1_800_000_000]


SPIN = """
        csrr  t0, time                 # spin until the time CSR passes {until}
        li    t1, {until}
1:      csrr  t0, time
        blt   t0, t1, 1b
        li    a0, 0"""


def next_load(old: int, exp: int, runnable: int) -> int:
    """An average that keeps `exp` of itself, one LOAD_PERIOD later (Unix's
    calc_load): rounded up while it climbs, else down."""
    one = L["LOAD_ONE"]
    up = one - 1 if runnable * one > old else 0
    return (old * exp + runnable * one * (one - exp) + up) // one


def test_load_averages_fall_while_nothing_runs():
    # Init spins through three samples (at 0 and after two periods) and
    # sleeps through three more. The pick that wakes it takes those at once:
    # two of no load, and the last of init, ready again.
    period = L["LOAD_PERIOD"]
    program = report(
        SPIN.format(until=2 * period + L["QUANTUM"] + 1000),
        f"""
        li    a1, {5 * period + 1000}
        li    a2, 0
        li    a0, SYS_SLEEP
        sys""",
        info(),
        *(word("info", f"SI_LOAD{m}") for m in (1, 5, 15)),
        data=WORDS,
    )
    loads = said(run(program, max_steps=25_000_000))[-3:]
    expected = [0, 0, 0]
    for runnable in (1, 1, 1, 0, 0, 1):
        expected = [
            next_load(old, L[f"LOAD_EXP{m}"], runnable)
            for old, m in zip(expected, (1, 5, 15), strict=True)
        ]
    assert loads == expected


def test_load_averages_follow_the_processes_ready_or_running():
    # One process runs throughout: each LOAD_PERIOD the averages move a
    # share towards 1, the 1-minute one fastest (Unix's calc_load). It
    # spins a slice past the last period: only a pick takes a sample.
    one = L["LOAD_ONE"]
    program = report(
        SPIN.format(until=4 * L["LOAD_PERIOD"] + L["QUANTUM"] + 1000),
        info(),
        word("info", "SI_LOAD1"),
        word("info", "SI_LOAD5"),
        word("info", "SI_LOAD15"),
        data=WORDS,
    )
    _, _, load1, load5, load15 = said(run(program, max_steps=25_000_000))
    loads = [0, 0, 0]
    for _ in range(5):  # at time 0 and after each of four periods
        for k, e in enumerate(("LOAD_EXP1", "LOAD_EXP5", "LOAD_EXP15")):
            loads[k] = next_load(loads[k], L[e], 1)
    assert [load1, load5, load15] == loads
    assert 0.3 < load1 / one < 0.4 and load15 < load5 < load1


def test_a_long_idle_costs_the_load_averages_few_steps():
    # Init sleeps 20,000 periods from boot. The averages, which boot's
    # first sample left above 0, decay to 0 within a few hundred periods
    # of no load, and so the pick that wakes init folds its one process
    # into averages of 0. Taken one period at a time, the catch-up cost
    # some 1,400 steps a period under the kernel lock, 28 million here,
    # and a billion for a machine idle for 44 days.
    one = L["LOAD_ONE"]
    program = report(
        info(),
        word("info", "SI_LOAD15"),
        f"""
        li    a1, {20_000 * L["LOAD_PERIOD"]}
        li    a2, 0
        li    a0, SYS_SLEEP
        sys""",
        info(),
        word("info", "SI_LOAD1"),
        word("info", "SI_LOAD5"),
        word("info", "SI_LOAD15"),
        data=WORDS,
    )
    result = run(program, max_steps=3_000_000)
    assert result.exit_code == 0, result.console[-300:]
    _, before, _, _, *loads = said(result)
    assert before > 0  # something to decay
    first = [
        (one * (one - L[e]) + one - 1) // one
        for e in ("LOAD_EXP1", "LOAD_EXP5", "LOAD_EXP15")
    ]
    assert loads == first


HART = """
.align 1
hinfo:  .words HARTINFO / 3
"""


def hartinfo(hart: str, at: str = "hinfo") -> str:
    return f"""
        li    a0, SYS_HARTINFO
        li    a1, {hart}
        la    a2, {at}
        sys"""


def test_hartinfo_counts_each_harts_user_and_idle_ticks():
    # Spin until tick 500,000 (boot takes about 150,000), then sleep for
    # 1,000,000: hart 0, the only one, has run the spin in user mode and
    # waited out the sleep idle, and the three parts it reports never add
    # up past the time it has run.
    program = report(
        SPIN.format(until=500_000),
        """
        csrr  a1, time
        li    t0, 1000000
        add   a1, a1, t0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys""",
        hartinfo("0"),
        """
        lw    t0, hinfo + HI_USER
        li    t1, 300000
        cmp   a0, t0, t1               # 1: the spin, after boot""",
        """
        lw    t0, hinfo + HI_IDLE
        li    t1, 990000
        cmp   a0, t0, t1               # 1: about the sleep""",
        """
        lw    t0, hinfo + HI_TIME
        lw    t1, hinfo + HI_STARTED
        sub   t0, t0, t1
        lw    t1, hinfo + HI_USER
        sub   t0, t0, t1
        lw    t1, hinfo + HI_IDLE
        sub   t0, t0, t1
        cmp   a0, t0, zero             # 1: some ticks left for the kernel""",
        hartinfo("1"),  # absent with one hart
        hartinfo("5"),  # outside the middle nine
        hartinfo("0", "hinfo + 1"),  # not aligned
        data=WORDS + HART,
    )
    result = run(program, harts=1, max_steps=5_000_000)
    assert said(result) == [
        0,
        0,
        0,
        1,
        1,
        1,
        L["E_NOHART"],
        L["E_NOHART"],
        L["E_FAULT"],
    ]


def test_hartinfo_refuses_any_hart_outside_the_middle_nine():
    # Present or not: the kernel keeps nothing about it, and the hart
    # controller has nothing where such a number would point.
    steps = [hartinfo(h) for h in ("5", "-5", "1000000", "-1000000")]
    result = run(report(*steps, data=WORDS + HART), harts=11)
    assert said(result) == [L["E_NOHART"]] * 4


def test_hartinfo_counts_the_stretch_a_hart_is_in():
    # The child spins on the other hart, which adds up its time in user mode
    # only when an interrupt ends a stretch, once a slice. Asked eight times
    # in less than half a slice, it has run longer nearly each time: a slice's
    # end may fall among them, and a look just then misses the whole stretch
    # (ktrap clears hart_ran before it adds to hart_user). Without the stretch
    # it is in, only the first look and one past a slice's end find more.
    look = f"""
{hartinfo("-1")}
        lw    t1, hinfo + HI_USER
        cmp   t2, t1, s2               # 1: more than before
        add   s3, s3, t2
        mv    s2, t1"""
    program = f"""
        .gp   USER_GP
        li    s2, 0
        li    s3, 0
{start(1)}
{SPIN.format(until=200_000)}
{look * 8}
        mv    a1, s3
        li    a0, SYS_EXIT
        sys
{HART}"""
    child = SPIN.format(until=400_000) + "\n" + exit_with("zero")
    result = run(program, child, harts=2)
    assert result.code_of(0) >= 5


def test_hartinfo_tells_harts_apart():
    # On three harts init sleeps; the others, never given work, are idle
    # nearly all the time since they started.
    program = report(
        """
        csrr  a1, time
        li    t0, 2000000
        add   a1, a1, t0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys""",
        hartinfo("1"),
        """
        lw    t0, hinfo + HI_TIME
        lw    t1, hinfo + HI_STARTED
        sub   t0, t0, t1
        li    t1, 100
        div   t0, t0, t1
        li    t1, 95
        mul   t0, t0, t1               # 95% of its time
        lw    t1, hinfo + HI_IDLE
        cmp   a0, t1, t0               # 1: idle more than that""",
        """
        lw    a0, hinfo + HI_USER""",
        hartinfo("-1"),
        data=WORDS + HART,
    )
    assert said(run(program, harts=3, max_steps=5_000_000)) == [0, 0, 1, 0, 0]


def test_all_nine_harts_are_started_and_counted_from_the_lowest_to_the_highest():
    # Hart 0 starts with the clock, so the kernel keeps no time for it; it
    # starts each other hart after that.
    started = "lw    a0, hinfo + HI_STARTED\n        cmp   a0, a0, zero"
    steps = [s for h in (-4, 0, 4) for s in (hartinfo(str(h)), started)]
    program = report(
        info(),
        word("info", "SI_HARTS"),
        *steps,
        hartinfo("-5"),
        data=WORDS + HART,
    )
    result = run(program, harts=9)
    assert said(result) == [0, 9, 0, 1, 0, 0, 0, 1, L["E_NOHART"]]


def test_a_buffer_past_either_end_of_a_processs_memory_is_refused():
    # A page's word of the leaf table is found from its address, and past the
    # ends of the table lies RAM: the last word of the page before it, two
    # pages below the lowest, since the kernel's division rounds towards 0,
    # and the first word of the page after it, one above the highest. The
    # first child's own page comes after its table. The second child, whose
    # pages are the first's in another order, has init's before it. Each
    # writes there what an entry for page 3, the kernel's, would be.
    def forge(at: str) -> str:
        return f"""
        li    t0, {at}
        li    t1, 3 * PAGE + USER_FLAGS
        sw    t1, 0(t0)
        li    a0, 0"""

    def info_at(at: str) -> str:
        return f"        li    a0, SYS_INFO\n        li    a1, {at}\n        sys"

    child = f"""
{forge("V_USER - 9840")}
{info_at("V_USER + PAGE * (LEAF_HALF + 1)")}
        li    t0, 1000
        mul   s1, a0, t0
{info_at("V_USER - PAGE * (LEAF_HALF + 2)")}
        add   s1, s1, a0
        {exit_with("s1")}"""
    once = f"{start(1)}\n        mv    s1, a0\n{wait_for('s1')}\n        mv    a0, a1"
    result = run(report(forge("V_USER + 9840"), once, once), child)
    assert said(result) == [0, 1001 * L["E_FAULT"], 1001 * L["E_FAULT"]]
    # The pages lie as it says: the children's records are still there.
    init = result.procs()
    first, second = init + L["PCB_SIZE"], init + 2 * L["PCB_SIZE"]
    table, after = result.words([first + L["PCB_LEAFPG"], first + L["PCB_USERPG"]])
    assert after == table + 1
    own, before = result.words([init + L["PCB_USERPG"], second + L["PCB_LEAFPG"]])
    assert before == own + 1


def test_the_version_is_padded_with_zeros():
    # In a buffer full of ones: 9 trytes from SI_RELEASE, the version's and
    # then nothing of what lies after it in the kernel.
    fill = """
        la    t0, info + SI_RELEASE
        li    t1, 1
        li    t2, RELEASE_MAX + 1
1:      st    t1, 0(t0)
        addi  t0, t0, 1
        addi  t2, t2, -1
        bnez  t2, 1b
        li    a0, 0"""
    trytes = [
        f"        la    t0, info + SI_RELEASE\n        lt    a0, {k}(t0)"
        for k in range(L["RELEASE_MAX"] + 1)
    ]
    version = [
        ord(c)
        for c in tomllib.loads((ROOT / "pyproject.toml").read_text())["project"][
            "version"
        ]
    ]
    padded = version + [0] * (L["RELEASE_MAX"] + 1 - len(version))
    assert len(version) < L["RELEASE_MAX"]
    assert said(run(report(fill, info(), *trytes, data=WORDS)))[2:] == padded


def test_info_counts_the_timers_interrupts():
    # The kernel says how many it took as it stops; none comes in the few
    # instructions after the call but the last slice's, at most.
    program = report(
        SPIN.format(until=20 * L["QUANTUM"]),
        info(),
        word("info", "SI_TICKS"),
        data=WORDS,
    )
    result = run(program, harts=1)
    ticks = said(result)[2]
    assert ticks > 5 and result.ticks() - ticks in (0, 1), result.console


# --- the log -----------------------------------------------------------------


def log(buf: str, n: str, start: str) -> str:
    return f"""
        li    a0, SYS_LOG
        la    a1, {buf}
        li    a2, {n}
        mv    a3, {start}
        sys"""


def test_the_log_gives_back_what_the_kernel_printed():
    # Find where the log is now (a read far ahead gets nothing and says
    # where it stands), print, and read back from there.
    program = f"""
        .gp   USER_GP
        li    s0, 1000000000
{log("buf", "0", "s0")}
        mv    s5, a1                   # s5: where the log stands
{puts("text")}
{log("buf", "243", "s5")}
        mv    s6, a0                   # how many
{puts("buf")}
        li    s0, -5                   # before the start: from the oldest
{log("buf", "9", "s0")}
        li    t0, 9
        bne   a0, t0, 9f
        bne   a1, t0, 9f
{puts("buf")}
        li    s0, 0
{log("buf", "-1", "s0")}
        li    t0, E_INVAL
        bne   a0, t0, 9f
        mv    a1, s6
        li    a0, SYS_EXIT
        sys
9:      li    a1, 99
        li    a0, SYS_EXIT
        sys
text:   .string "a line\\n"
buf:    .zero 300
"""
    result = run(program)
    assert result.code_of(0) == 7
    assert "a line\na line\ntrylobite" in result.console


def test_the_log_keeps_the_last_page_of_it():
    # Print more than the log keeps: a reader from the start then gets the
    # oldest it still has, LOG_SIZE behind where it stands.
    program = f"""
        .gp   USER_GP
        li    s1, 260                  # 260 lines of 81: more than a page
1:
{puts("line")}
        addi  s1, s1, -1
        bnez  s1, 1b
        li    s0, 1000000000
{log("buf", "0", "s0")}
        mv    s5, a1                   # s5: where it stands
        li    s0, 0
{log("buf", "20", "s0")}
        sub   a1, s5, a1               # how far behind the oldest is
        li    a0, SYS_EXIT
        sys
line:   .string "{"x" * 80}\\n"
buf:    .zero 30
"""
    assert run(program, max_steps=4_000_000).code_of(0) == LOG_SIZE - 20


def test_a_read_across_the_logs_end_goes_on_at_its_start():
    # The log is a ring of LOG_SIZE: a read from ten before its end gives
    # what was printed there and then what was printed next, and says where
    # to go on. The console shows all the kernel printed, from the first.
    program = f"""
        .gp   USER_GP
        li    s1, 250                  # more than the log keeps, once over
        la    s2, line
1:      mv    a1, s2
        li    a0, SYS_PUTS
        sys
        addi  s2, s2, 1                # each line starts one letter on
        la    t0, line + 26
        blt   s2, t0, 2f
        la    s2, line
2:      addi  s1, s1, -1
        bnez  s1, 1b
        li    s0, LOG_SIZE - 10
{log("buf", "20", "s0")}
        mv    s3, a0                   # how many
        sub   s4, a1, s0               # how far on the next starts
{puts("mark")}
{puts("buf")}
        li    t0, 1000
        mul   s3, s3, t0
        add   a1, s3, s4
        li    a0, SYS_EXIT
        sys
mark:   .string "\\nread: "
line:   .string "{"abcdefghijklmnopqrstuvwxyz" * 4}\\n"
buf:    .zero 21
"""
    result = run(program, max_steps=4_000_000)
    assert result.code_of(0) == 20 * 1000 + 20, result.console[-300:]
    expected = result.console[LOG_SIZE - 10 : LOG_SIZE + 10]
    assert expected[:10] != expected[10:]  # else either half would do for both
    assert f"\nread: {expected}trylobite: " in result.console


def test_a_log_read_fills_a_buffer_to_the_end_of_its_page_and_no_further():
    # Five trytes are left of the page, and there is none after it. A buffer
    # with no page at all is refused.
    start = log("buf", "0", "s0") + "\n        mv    s5, a1"
    short = """
        li    a0, SYS_LOG
        li    a1, V_USER + 9841 - 4
        li    a2, 9
        li    a3, 7
        sys"""
    program = report(
        "li    s0, 1000000000\n" + start,  # ahead of the log: nothing
        """
        li    s0, 7
        """
        + short
        + "\n        mv    s6, a1",
        "mv    a0, s6",
        short.replace("V_USER + 9841 - 4", "V_USER + 9842"),
        short.replace("V_USER + 9841 - 4", "0"),
    )
    assert said(run(program)) == [0, 5, 12, L["E_FAULT"], L["E_FAULT"]]


# --- processes -----------------------------------------------------------------


def proc(pid: str, at: str = "pinfo") -> str:
    load = "la" if at.startswith("pinfo") else "li"
    return f"""
        li    a0, SYS_PROC
        li    a1, {pid}
        {load}    a2, {at}
        sys"""


def test_proc_says_a_process_and_name_names_it():
    program = report(
        """
        li    a0, SYS_NAME
        la    a1, long
        sys""",
        proc("0"),
        word("pinfo", "PI_STATE"),
        word("pinfo", "PI_PARENT"),
        word("pinfo", "PI_PAGES"),
        puts("pinfo + PI_NAME"),
        data=WORDS + 'long:   .string "/bin/a/abcdefghijk"\n',
    )
    result = run(program)
    assert said(result)[:5] == [0, 0, L["ST_RUNNING"], L["NO_PARENT"], 4]
    assert "abcdefgh0 " in result.console  # its last part, cut to 8; then 0


@pytest.mark.parametrize("harts", [1, 3])
def test_proc_says_each_slots_blocked_signals_and_its_processs_actions(harts):
    # Init ignores SIGUSR1 and catches SIGUSR2; its thread blocks SIGALRM
    # and says so, then init blocks SIGHUP. Proc gives each slot its own
    # mask (PI_SIGMASK) and both their process's actions (PI_SIGIGN,
    # PI_SIGCATCH), as sets with bit 2^sig for each.
    hup, alrm = 2 ** L["SIGHUP"], 2 ** L["SIGALRM"]
    usr1, usr2 = 2 ** L["SIGUSR1"], 2 ** L["SIGUSR2"]

    def slot(reg: str) -> list[str]:
        return [
            f"li a0, SYS_PROC\n        mv a1, {reg}\n        la a2, pinfo\n        sys",
            word("pinfo", "PI_SIGIGN"),
            word("pinfo", "PI_SIGCATCH"),
            word("pinfo", "PI_SIGMASK"),
        ]

    program = report(
        "li a0, SYS_SIGACTION\n        li a1, SIGUSR1\n        li a2, SIG_IGN\n"
        "        sys",
        "li a0, SYS_SIGACTION\n        li a1, SIGUSR2\n        li a2, SIG_CATCH\n"
        "        la a3, t_spin\n        sys",
        "li a0, SYS_THREAD\n        la a1, t_main\n        li a2, V_USER - 3000\n"
        "        li a3, 0\n        li a4, 0\n        sys\n        mv s1, a0",
        "1:      li a0, SYS_YIELD\n        sys\n        lw a0, t_set\n"
        "        beqz a0, 1b",
        "li a0, SYS_SIGMASK\n        li a1, SIG_BLOCK\n"
        f"        li a2, {hup}\n        sys",
        "li s0, 0",
        *slot("s0"),
        *slot("s1"),
        data=WORDS
        + f"""
t_main: li    a0, SYS_SIGMASK
        li    a1, SIG_BLOCK
        li    a2, {alrm}
        sys
        li    t0, 1
        sw    t0, t_set
t_spin: li    a0, SYS_YIELD
        sys
        j     t_spin
t_set:  .word 0
""",
    )
    got = said(run(program, harts=harts))
    assert got[-8:] == [0, usr1, usr2, hup, 0, usr1, usr2, alrm], got


def test_proc_refuses_free_slots_and_bad_buffers():
    program = report(
        proc("1"),
        proc("-1"),
        proc("NPROC"),
        proc("0", "pinfo + 1"),
        proc("0", "V_USER + 9840"),
        data=WORDS,
    )
    assert said(run(program)) == [L["E_NOPROC"]] * 3 + [L["E_FAULT"]] * 2


# proc runs without K (C4a), so the slot it was asked about can end and be
# reaped between its first look and its lock: it looks again under the lock.
# Init calls proc on its child and is held there (proc_hold) while its
# thread reaps the child, which ends at 400,000 ticks. Without the second
# look it would describe a free slot.
@pytest.mark.parametrize("harts", [2, 3])
def test_proc_on_a_slot_reaped_in_its_window_says_no_such_process(harts):
    kernel = kernel_with("data.s", "proc_hold: .word 0", "proc_hold: .word 1500000")
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        sw    s1, child
        {thread("reaper")}
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        mv    a1, a0
        {EXIT}
reaper: lw    a1, child
        li    a0, SYS_WAIT
        sys
1:      j     1b
        .align 1
child:  .word 0
{WORDS}"""
    child = f"""
1:      csrr  t0, time
        li    t1, 400000
        blt   t0, t1, 1b
        li    a1, 3
        {EXIT}
"""
    image = build(init, child, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=40_000_000)
    assert result.exit_code == 0, result.console[-300:]
    assert result.code_of(0) == L["E_NOPROC"], result.console[-300:]
    (came,) = result.words([image.labels["proc_gone"] + image.symbols["KOFF"]])
    assert came == 1, came  # precondition: the reap landed in the window


def test_proc_counts_the_ticks_each_process_runs():
    # Program 1 spins; init sleeps meanwhile, so it runs far less.
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        csrr  a1, time
        li    t0, 300000
        add   a1, a1, t0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
{proc("1")}
        lw    s1, pinfo + PI_CPU       # s1: the spinner's ticks
{proc("0")}
        lw    s2, pinfo + PI_CPU       # s2: init's
        li    a0, SYS_KILL
        li    a3, SIGKILL
        li    a1, 1
        li    a2, FOR_SELF
        sys
        li    s3, 0
        li    t0, 100000
        blt   s1, t0, 1f
        blt   s2, t0, 2f
1:      li    s3, 99
2:      mv    a1, s3
        li    a0, SYS_EXIT
        sys
{WORDS}"""
    spin = "1:      j     1b"
    assert run(init, spin, max_steps=4_000_000).code_of(0) == 0


# --- sleep ---------------------------------------------------------------------


def test_a_sleeper_wakes_on_time_beside_a_busy_process():
    # One hart: the spinner holds it, and only the timer gives it back.
    # A slice is QUANTUM ticks, but it ends early at the earliest
    # sleeper's time, so init wakes well before the slice would end. Within
    # `late`, as test_wide_time's: measured 2026-12-31 (#234, C4a), main
    # woke 975 ticks late and 2,482 with checks (FSD_CHECKS), 18 inside
    # QUANTUM / 4; kfold's call in Proc::enter (kernel/lock.s) made that
    # 2,518, 18 past QUANTUM / 4 and a quarter of the 12,126 a resume that
    # ignored sleepers gave (the review of febaa6ca, MEASURED).
    late = 4_000 if CHECKED else L["QUANTUM"] // 4
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        csrr  s0, time
        li    t0, {L["QUANTUM"] // 5}
        add   s0, s0, t0
        mv    a1, s0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        csrr  s1, time
        sub   s1, s1, s0               # s1: how late it woke
        li    a0, SYS_KILL
        li    a3, SIGKILL
        li    a1, 1
        li    a2, FOR_SELF
        sys
        li    a1, 0
        li    t0, {late}
        blt   s1, t0, 1f
        li    a1, 99                   # woke only when the slice ended
1:      li    a0, SYS_EXIT
        sys
"""
    spin = "1:      j     1b"
    assert run(init, spin, harts=1).code_of(0) == 0


def alarm_lateness(call: str) -> int:
    """How late SIGALRM's handler runs, in ticks, for init alone on one
    hart: it catches SIGALRM, yields for a slice of its own, sets an
    alarm 300 ticks away and makes the call `call` in a loop until the
    handler has run."""
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGALRM
        li    a2, SIG_CATCH
        la    a3, a_h
        sys
        li    a0, SYS_YIELD
        sys
        csrr  s0, time
        addi  s0, s0, 300              # s0: when it rings
        mv    a1, s0
        li    a2, 0                    # the time's high word
        li    a3, ALARM_SIGNAL
        li    a0, SYS_ALARM
        sys
1:      li    a0, {call}
        sys
        lw    t0, a_at
        beqz  t0, 1b
        sub   a1, t0, s0
        li    a0, SYS_EXIT
        sys
a_h:    csrr  t0, time
        sw    t0, a_at
        li    a0, SYS_SIGRETURN
        sys
        .align 1
a_at:   .word 0
"""
    return run(init, harts=1, max_steps=600_000).code_of(0)


def test_an_alarm_set_by_a_busy_process_rings_on_time():
    # Each yield is a pick, which rings an alarm whose time has come; a
    # getpid returns to the caller without one, so only its slice, cut
    # short at the earliest sleeper's time, ends it then rather than
    # when the slice would. Starting the handler costs the same either
    # way (some 13,000 ticks), so the difference is the timer's lateness
    # alone.
    calm = alarm_lateness("SYS_YIELD")
    busy = alarm_lateness("SYS_GETPID")
    assert busy - calm < L["QUANTUM"] // 4, (calm, busy)


def test_a_process_is_on_the_sleepers_list_once_however_often_it_sets_its_alarm():
    # The list has a word for each slot of the process table, and the run
    # queue comes right after it: a program that sets its alarm again and
    # again must not grow the one into the other.
    alarm = """
        li    a1, 1000000000
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys"""
    result = run(report(alarm, alarm, alarm))
    assert said(result) == [0, 0, 0]
    at = result.image.labels["nsleep"] + result.image.symbols["KOFF"]
    assert result.words([at]) == [1]


def test_a_wake_pass_keeps_the_sleepers_list_whole_past_a_stale_entry():
    # The list is init's cancelled alarm (an entry that no longer waits),
    # child 1 asleep a short while, child 2 asleep for good, in that order.
    # Waking child 1 first drops init's entry, the last taking its place:
    # the pass that finds child 1 must keep the shortened count, or child 2
    # is on the list twice. After child 2 is killed asleep nothing walks the
    # list again (its slot is not taken), so it holds that one entry.
    init = f"""
        li    a1, 1000000000
        li    a2, 0
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys
        li    a1, -1                   # cancelled: init's entry stays, stale
        li    a2, -1
        li    a0, SYS_ALARM
        sys
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_YIELD            # child 1 falls asleep
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s2, a0
        li    a0, SYS_YIELD            # then child 2
        sys
        li    a0, SYS_WAIT             # child 1 wakes and ends
        mv    a1, s1
        sys
        {kill("SIGKILL", "s2")}
        li    a0, SYS_WAIT
        mv    a1, s2
        sys
        {exit_with("zero")}
"""
    short = f"""
        csrr  t0, time
        li    t1, 200000
        add   a1, t0, t1
        li    a2, 0
        li    a0, SYS_SLEEP
        sys
        {exit_with("zero")}
"""
    long = """
        li    a1, 1000000000000
        li    a2, 0
        li    a0, SYS_SLEEP
        sys
"""
    result = run(init, short, long, harts=1)
    assert result.code_of(1) == 0, result.console
    at = result.image.labels["nsleep"] + result.image.symbols["KOFF"]
    assert result.words([at]) == [1]


def test_sleep_waits_for_the_clock_and_is_not_a_deadlock():
    # The only process sleeps: nothing runs or waits for anything else,
    # which without sleep in the kernel's reckoning would read as stuck.
    program = """
        .gp   USER_GP
        csrr  s0, time
        li    t0, 200000
        add   s0, s0, t0
        mv    a1, s0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        mv    s1, a0
        csrr  t0, time
        li    s2, 1                    # s2: 1 if woken early, plus what
        blt   t0, s0, 1f               # the sleep returned
        li    s2, 0
1:      add   s2, s2, s1
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP            # a time gone by: at once
        li    a1, 0
        sys
        add   a1, s2, a0
        li    a0, SYS_EXIT
        sys
"""
    result = run(program)
    assert result.code_of(0) == 0
    assert "all processes exited" in result.console


def test_a_sleeper_can_be_killed():
    init = """
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s0, a0
        li    a0, SYS_YIELD            # let it fall asleep
        sys
        li    a0, SYS_KILL
        li    a3, SIGKILL
        mv    a1, s0
        li    a2, FOR_SELF
        sys
        li    a0, SYS_WAIT
        mv    a1, s0
        sys
        mv    a1, a0                   # how it ended
        li    a0, SYS_EXIT
        sys
"""
    sleeper = """
        li    a1, 1000000000
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        li    a1, 5
        li    a0, SYS_EXIT
        sys
"""
    result = run(init, sleeper)
    assert result.code_of(0) == L["WAIT_KILLED"]
    assert "process 1 killed" in result.console


def test_a_killed_sleepers_slot_leaves_the_sleepers_list_with_it():
    # Each child is killed asleep, so its record stays on the list until its
    # slot is taken again. More children than the table has slots: the list,
    # a word a slot with the run queue right after it, holds each slot once.
    init = f"""
        .gp   USER_GP
        li    s1, {L["NPROC"] + 5}
1:      li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s0, a0
        li    a0, SYS_YIELD            # let it fall asleep
        sys
        li    a0, SYS_KILL
        li    a3, SIGKILL
        mv    a1, s0
        li    a2, FOR_SELF
        sys
        li    a0, SYS_WAIT
        mv    a1, s0
        sys
        addi  s1, s1, -1
        bnez  s1, 1b
        li    a0, SYS_EXIT
        li    a1, 0
        sys
"""
    sleeper = """
        li    a1, 1000000000000
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
"""
    result = run(init, sleeper, harts=1, max_steps=60_000_000)
    assert result.code_of(0) == 0, result.console[-300:]
    at = result.image.labels["nsleep"] + result.image.symbols["KOFF"]
    assert result.words([at]) == [L["NPROC"] - 1]  # every slot but init's


# --- kill ----------------------------------------------------------------------


def test_kill_any_ends_a_process_that_is_not_its_child():
    # Program 2 ends program 1, its sibling, and may not end init.
    init = """
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        li    a0, SYS_WAIT
        li    a1, 2
        sys
        li    a0, SYS_WAIT
        li    a1, 1
        sys
        mv    a1, a0                   # how it ended
        li    a0, SYS_EXIT
        sys
"""
    waits = "li a0, SYS_RECV\n        sys\n        li a0, SYS_EXIT\n        sys"
    killer = report(
        *(
            f"""
        li    a0, SYS_KILL
        li    a3, SIGKILL
        li    a1, {pid}
        li    a2, KILL_ANY
        sys"""
            for pid in ("1", "0", "5", "-1")
        )
    )
    result = run(init, waits, killer)
    assert said(result)[:4] == [0, L["E_PERM"], L["E_NOPROC"], L["E_NOPROC"]]
    assert result.code_of(0) == L["WAIT_KILLED"]
    assert "process 1 killed" in result.console


def test_proc_refuses_the_numbers_past_either_end_of_the_table():
    pids = ["NPROC", "-1", "NPROC - 1", "1000000", "-1000000"]
    program = report(*map(proc, pids), data=WORDS)
    assert said(run(program)) == [L["E_NOPROC"]] * len(pids)


def test_procs_buffer_is_the_callers_to_its_last_tryte():
    # A word is addressed by its middle tryte. The page's last is V_USER + 9841.
    last = "V_USER + 9841 - PROCINFO + 2"
    program = report(proc("0", last), proc("0", f"{last} + 3"), data=WORDS)
    assert said(run(program)) == [0, L["E_FAULT"]]


def test_every_thread_of_a_stopped_process_is_stopped():
    child = f"""
        .gp   USER_GP
        {thread("c_spin")}
        mv    a2, a0
        li    a0, SYS_SEND
        li    a1, 0
        sys
c_spin: j     c_spin
"""
    program = report(
        SPAWN,
        RECV_WORD + "\n        mv    s3, a0",
        kill("SIGSTOP"),
        state("s1"),
        state("s3"),
        word("pinfo", "PI_PARENT"),  # the process's, not the thread's
        word("pinfo", "PI_PAGES"),
        data=WORDS,
    )
    result = run(program, child)
    assert said(result) == [
        1,
        2,
        L["KILL_STOPPED"],
        L["ST_STOPPED"],
        L["ST_STOPPED"],
        L["NO_PARENT"],
        L["PAGES_PER_PROCESS"],
    ], result.console


def test_proc_says_the_parent_and_the_pages_a_process_holds():
    # Its four and what brk adds; a thread's slot has none of its own, nor a
    # parent; an ended process holds none.
    parent, pages = word("pinfo", "PI_PARENT"), word("pinfo", "PI_PAGES")
    program = report(
        brk(f"{HEAP_START} + PAGE + 1") + "\n        li    a0, 0",
        proc("0"),
        pages,
        thread("t_spin"),
        proc("1"),
        parent,
        pages,
        SPAWN,
        "1:" + state("s1") + "\n        li    t0, ST_ZOMBIE\n        bne   a0, t0, 1b",
        parent,
        pages,
        data=WORDS + "t_spin: j t_spin\n",
    )
    own = L["PAGES_PER_PROCESS"]
    assert said(run(program, f"li a1, 0\n        {EXIT_A1}")) == [
        0,
        0,
        own + 2,
        1,
        0,
        L["NO_PARENT"],
        own,
        2,
        L["ST_ZOMBIE"],
        0,
        0,
    ]


def test_a_name_ends_with_its_page_and_leaves_nothing_of_the_last():
    # A name with no 0 before the end of its page, in each of two heap pages
    # that both start with an x: whichever lies after the other in memory,
    # the name does not run on into it.
    def name(at: str) -> str:
        return f"        li    a0, SYS_NAME\n        {at}\n        sys"

    def write(at: str, text: str) -> str:
        return f"        li    t0, {at}\n" + "".join(
            f"        li    t1, {ord(c)}\n        st    t1, {i}(t0)\n"
            for i, c in enumerate(text)
        )

    first, second = f"{HEAP_START} + PAGE - 5", f"{HEAP_START} + 2 * PAGE - 5"
    forget = "        la    t0, pinfo\n        li    t1, 7\n" + "".join(
        f"        st    t1, PI_NAME + {k}(t0)\n" for k in range(L["PROC_NAME"])
    )
    named = [word_at(k) for k in range(L["PROC_NAME"])]
    program = report(
        brk(f"{HEAP_START} + PAGE + 1") + "\n        li    a0, 0",
        write(HEAP_START, "x")
        + write(f"{HEAP_START} + PAGE", "x")
        + write(first, "vwxyz")
        + write(second, "abcde")
        + name("la a1, n_long"),
        name(f"li a1, {first}"),
        forget + proc("0"),
        *named,
        name("la a1, n_long"),
        name(f"li a1, {second}"),
        forget + proc("0"),
        *named,
        name("la a1, n_short"),
        proc("0"),
        *named,
        name("li a1, 0"),
        data=WORDS
        + 'n_long: .string "abcdefghijk"\nn_short: .string "ab"\n .string "cd/ef"\n',
    )
    padding = [0] * (L["PROC_NAME"] - 5)
    assert said(run(program)) == [
        *[0] * 4,
        *map(ord, "vwxyz"),
        *padding,
        *[0] * 3,
        *map(ord, "abcde"),
        *padding,
        *[0] * 2,
        *map(ord, "ab"),
        *[0] * (L["PROC_NAME"] - 2),
        L["E_FAULT"],
    ]


def word_at(k: int) -> str:
    return f"        la    t0, pinfo\n        lt    a0, PI_NAME + {k}(t0)"


def alarm(low: str, how: str) -> str:
    return (
        f"li a0, SYS_ALARM\n        li a1, {low}\n        li a2, 0\n"
        f"        li a3, {how}\n        sys"
    )


def test_an_alarm_is_a_notice_or_a_signal_and_a_time_of_zero_has_come():
    receive = "li a0, SYS_RECEIVE\n        sys"
    program = report(
        alarm("0", "2"),
        alarm("0", "-1"),
        alarm("0", "ALARM_NOTICE"),
        receive + "\n        mv    a0, a1",
        alarm("0", "ALARM_NOTICE") + "\n        " + alarm("-1", "2"),
        receive + "\n        mv    a0, a1",  # what is refused changes nothing
    )
    got = said(run(program))
    assert got == [L["E_INVAL"]] * 2 + [
        0,
        L["NOTE_ALARM"],
        L["E_INVAL"],
        L["NOTE_ALARM"],
    ]
