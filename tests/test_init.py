"""init (tryst/init): program 0 of shell.s, which starts the servers in order
and then the shell."""

import re

import pytest

from tests.kernel import (
    CHECKED,
    ROOT,
    _assemble,
    assemble_file,
    bin_disk,
    repository_services,
    run_image,
)
from tools.fs import Filesystem


def trouble(console: str) -> list[str]:
    """init's lines other than those it says as each server and the shell
    start (tests/test_boot.py)."""
    return [
        line
        for line in console.splitlines()
        if line.startswith("init:")
        and not line.startswith(("init: started ", "init: starting sh"))
    ]


def shell_build(**numbers: int):
    """shell.s with some of the program numbers init starts changed."""
    source = (ROOT / "shell.s").read_text()
    for name, number in numbers.items():
        line = next(s for s in source.splitlines() if f".equ  {name}," in s)
        source = source.replace(line, f"        .equ  {name}, {number}")
    return _assemble(["-"], stdin=source)


def test_init_starts_the_servers_before_the_shell_and_ends_after_it():
    result = run_image(
        assemble_file(ROOT / "shell.s"), input="ls\nexit\n", disk=bin_disk()
    )
    assert result.exit_code == 0, result.console
    # Every server is up by the shell's first prompt, so ls works at once.
    assert "$ ls\nbin/\ndev/\nsbin/\n$ exit\n" in result.console
    lines = result.console.splitlines()
    assert lines[-3:-1] == [
        "trylobite: process 8 exited with code 0",  # the shell,
        "trylobite: process 0 exited with code 0",  # then init
    ]
    # Only the boot lines (tests/test_boot.py): nothing went wrong.
    said = [line for line in lines if line.startswith("init:")]
    assert said == [
        "init: started console, process 1",
        "init: started disk, process 2",
        "init: started fs, process 3",
        "init: started pipe, process 4",
        "init: started net, process 5",
        "init: started ip, process 6",
        "init: starting sh",
    ]


def test_a_server_that_cannot_start_takes_what_needs_it_down():
    # No program 27: the disk server cannot start, so neither does the file
    # server, which needs it, nor the shell, which is a file: init gives up.
    result = run_image(shell_build(INIT_DISKD=27), input="ls\nhello\n", disk=bin_disk())
    assert result.exit_code == 0, result.console
    assert (
        "init: no server named disk\ninit: no server named fs\n"
        "init: started pipe, process 2\n"
        "init: started net, process 3\ninit: started ip, process 4\n"
        "init: starting sh\ninit: cannot start /bin/sh\n"
        "trylobite: process 0 exited with code 1\n" in result.console
    )


def test_a_server_init_does_not_need_can_be_missing():
    # Without the pipe server the rest still starts.
    result = run_image(shell_build(INIT_PIPED=27), input="ls\n", disk=bin_disk())
    assert trouble(result.console) == ["init: no server named pipe"]
    assert "init: started fs, process 3\n" in result.console
    assert "$ ls\nbin/\n" in result.console
    assert "init: no server named fs" not in result.console


def build_with(numbers: dict[str, int], *programs: str):
    """shell.s with some of init's program numbers changed, and more
    programs, numbered 10 on."""
    source = (ROOT / "shell.s").read_text()
    for name, number in numbers.items():
        line = next(s for s in source.splitlines() if f".equ  {name}," in s)
        source = source.replace(line, f"        .equ  {name}, {number}")
    source = source.replace(".equ  NPROG, 10", f".equ  NPROG, {10 + len(programs)}")
    shift = "FS_PAGES - 1 + IP_PAGES - 1"  # the servers' pages past one
    for number, body in enumerate(programs, 10):
        source += f"""
        .section prog{number}, (P_PROG0 + {number} + {shift}) * PAGE, V_USER
        .gp   USER_GP
{body}
"""
    return _assemble(["-"], stdin=source)


def failing_server(name: str, protocol: str) -> str:
    """A server that registers `name` and ends at the first call to it."""
    return f"""
        li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, {protocol}
        sys
1:      li    a0, SYS_RECEIVE
        sys
        bltz  a0, 1b                   # a notice: keep waiting
        li    a0, SYS_EXIT
        li    a1, 9
        sys
3:      .string "{name}"
"""


def calling_shell(name: str) -> str:
    """A shell that calls server `name` once and then waits to be ended;
    it exits, and init with it, once there is no such server."""
    return f"""
        li    a0, SYS_LOOKUP
        la    a1, 3f
        li    a2, LOOKUP_NOW
        sys
        bltz  a0, 2f
        mv    a1, a0
        li    a0, SYS_CALL
        li    a2, 0
        sys                            # the server ends rather than answer
1:      li    a0, SYS_RECV
        sys
        j     1b
2:      li    a0, SYS_EXIT
        li    a1, 0
        sys
3:      .string "{name}"
"""


def test_a_server_that_ends_is_started_again_until_init_gives_up():
    # The pipe server ends at each call: init starts it again, and the
    # shell, which needs it, three times, then gives up on it; the shell
    # then finds no pipe server and exits, and init with it.
    image = build_with(
        {"INIT_PIPED": 10, "INIT_SH": 11},
        failing_server("pipe", "PIPE_PROTOCOL"),
        calling_shell("pipe"),
    )
    result = run_image(image, max_steps=25_000_000)
    assert result.exit_code == 0, result.console
    assert trouble(result.console) == ["init: pipe ended, starting it again"] * 3 + [
        "init: pipe ended too often, giving up on it"
    ]
    assert result.console.count(" killed\n") == 4  # the shell, each time
    assert result.code_of(0) == 0


def test_what_needs_a_server_that_ends_is_started_again_with_it():
    # The disk server ends at its first call: the file server (process 3),
    # which needs it, and the shell are ended and started again too.
    image = build_with(
        {"INIT_DISKD": 10, "INIT_SH": 11},
        failing_server("disk", "DISK_PROTOCOL"),
        calling_shell("disk"),
    )
    result = run_image(image, disk=bin_disk(), max_steps=25_000_000)
    assert result.exit_code == 0, result.console
    console = result.console
    assert console.count("init: disk ended, starting it again\n") == 3
    assert "trylobite: process 3 killed\n" in console  # the file server
    # The shell, each time: the first start, three more, and one without it.
    assert console.count("init: starting sh\n") == 5
    # Given up on the disk server, init leaves the file server down too.
    assert trouble(console)[-2:] == [
        "init: disk ended too often, giving up on it",
        "init: no server named fs",
    ]


def test_a_server_that_ends_before_it_registers_is_started_again():
    # The disk server exits before it registers: init does not wait for
    # the name forever but starts it again, three times, then gives up on
    # it and on the file server, which needs it; with no file server
    # there is no /bin/sh to start, so init gives up (LOST).
    image = build_with(
        {"INIT_DISKD": 10},
        "li    a0, SYS_EXIT\n        li    a1, 3\n        sys",
    )
    result = run_image(image, input="ls\n", disk=bin_disk())
    assert result.exit_code == 0, result.console
    console = result.console
    assert "deadlock" not in console
    assert console.count(" exited with code 3\n") == 4  # the first start and
    # three more
    assert trouble(console) == ["init: disk ended, starting it again"] * 3 + [
        "init: disk ended too often, giving up on it",
        "init: no server named fs",
        "init: cannot start /bin/sh",
    ]
    assert result.code_of(0) == 1


def test_a_server_that_ends_once_before_it_registers_comes_up():
    # The pipe server's first start (process 4) exits before it registers;
    # the second, process 5, registers, and the rest comes up after it.
    image = build_with(
        {"INIT_PIPED": 10},
        """
        li    a0, SYS_GETPID
        sys
        li    t0, 4
        bne   a0, t0, 1f
        li    a0, SYS_EXIT
        li    a1, 3
        sys
1:      li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, PIPE_PROTOCOL
        sys
2:      li    a0, SYS_RECEIVE
        sys
        j     2b
3:      .string "pipe"
""",
    )
    result = run_image(image, input="ls\n", disk=bin_disk())
    assert result.exit_code == 0, result.console
    said = [line for line in result.console.splitlines() if line.startswith("init:")]
    assert said == [
        "init: started console, process 1",
        "init: started disk, process 2",
        "init: started fs, process 3",
        "init: pipe ended, starting it again",
        "init: started pipe, process 5",
        "init: started net, process 6",
        "init: started ip, process 7",
        "init: starting sh",
    ]
    assert "$ ls\nbin/\n" in result.console


def test_a_shell_that_faults_is_started_again_until_init_gives_up():
    image = build_with({"INIT_SH": 10}, "lw    t0, 0(zero)  # nothing is there")
    result = run_image(image, disk=bin_disk())
    console = result.console
    assert console.count(" faulted") == 4  # the first start and three more
    assert console.count("init: sh ended, starting it again\n") == 3
    assert "init: sh ended too often, giving up on it\n" in console
    assert result.code_of(0) == 1  # LOST


def test_a_login_that_faults_is_said_by_its_name():
    image = build_with({"INIT_SH": 10}, "lw    t0, 0(zero)")
    result = run_image(image, disk=bin_disk(etc_init="login\n"))
    assert result.console.count("init: login ended, starting it again\n") == 3
    assert result.code_of(0) == 1  # LOST


def boot(etc_init: str, input: str = "exit\n", **kwargs):
    """shell.s on a disk whose /etc/init is etc_init."""
    disk = bin_disk(etc_init=etc_init, **kwargs)
    return run_image(assemble_file(ROOT / "shell.s"), input=input, disk=disk)


def said(console: str) -> list[str]:
    return [line for line in console.splitlines() if line.startswith("init:")]


def test_etc_init_says_which_servers_start_after_the_bootstrap_ones():
    # Comments, empty lines and spaces say nothing. Without net and ip the
    # shell is process 5.
    result = boot("# just pipes\n\n   pipe  \n", input="ls\nexit\n")
    assert result.exit_code == 0, result.console
    assert said(result.console) == [
        "init: started console, process 1",
        "init: started disk, process 2",
        "init: started fs, process 3",
        "init: started pipe, process 4",
        "init: starting sh",
    ]
    assert "$ ls\nbin/\ndev/\netc/\n" in result.console
    assert "trylobite: process 5 exited with code 0" in result.console


def test_a_server_in_etc_init_brings_what_it_needs():
    # ip needs net; init's order holds, whatever the file's.
    result = boot("ip\npipe\n")
    assert said(result.console)[3:] == [
        "init: started pipe, process 4",
        "init: started net, process 5",
        "init: started ip, process 6",
        "init: starting sh",
    ]


def test_an_empty_etc_init_starts_only_the_bootstrap_servers():
    result = boot("")
    assert result.exit_code == 0, result.console
    assert said(result.console)[3:] == ["init: starting sh"]


def test_etc_init_names_no_such_server():
    result = boot("pipe\nwhatever\n")
    assert trouble(result.console) == ["init: /etc/init: no server named whatever"]
    assert "init: started pipe, process 4" in result.console


def test_the_shell_is_started_by_its_name_alone():
    result = boot("pipe\n", input="echo $0\nexit\n")
    assert "$ echo $0\nsh\n" in result.console


def test_etc_init_whose_last_line_has_no_newline():
    result = boot("# just pipes\npipe")
    assert trouble(result.console) == []
    assert "init: started pipe, process 4" in result.console


def test_a_program_in_etc_init_starts_with_its_arguments_before_the_shell():
    # Once it has exited it is done, not started again. (Its words are
    # split at spaces, however many.) The shell sleeps until touch is
    # surely done, which on one hart can take a few slices.
    result = boot(
        "/bin/touch   /from-init  /made-by-init\n", input="sleep 2000000\nls\n"
    )
    assert result.exit_code == 0, result.console
    console = result.console
    assert said(console) == [
        "init: started console, process 1",
        "init: started disk, process 2",
        "init: started fs, process 3",
        "init: started /bin/touch, process 4",
        "init: starting sh",
    ]
    assert "trylobite: process 4 exited with code 0" in console
    listed = console.partition("$ ls\n")[2].splitlines()
    assert "0 from-init" in listed and "0 made-by-init" in listed  # empty


def test_a_program_in_etc_init_that_faults_is_started_again_until_init_gives_up():
    # The shell sleeps so as not to exit, and end init, before then.
    result = boot(
        "/bin/crash\n", "sleep 3000000\nexit\n", programs=(ROOT / "tests" / "crash.s",)
    )
    assert result.exit_code == 0, result.console
    console = result.console
    assert console.count(" faulted") == 4  # the first start and three more
    # Counted, not listed: what the shell echoes may land inside a line.
    assert console.count("init: /bin/crash ended, starting it again\n") == 3
    assert console.count("init: /bin/crash ended too often, giving up on it\n") == 1


def test_a_program_in_etc_init_that_cannot_start_is_said():
    result = boot("/bin/nothing\npipe\n", input="ls\n")
    assert trouble(result.console) == ["init: cannot start /bin/nothing"]
    assert "$ ls\nbin/\ndev/\netc/\n" in result.console


def test_init_ends_the_programs_when_the_shell_exits():
    # spin never ends by itself: init ends it, so the machine powers off.
    result = boot("/bin/spin\n")
    assert result.exit_code == 0, result.console
    lines = result.console.splitlines()
    assert "init: started /bin/spin, process 4" in lines
    assert lines[-4:-1] == [
        "trylobite: process 5 exited with code 0",  # the shell,
        "trylobite: process 4 killed",  # spin,
        "trylobite: process 0 exited with code 0",  # then init
    ]


def test_init_ends_a_program_with_its_group():
    # sh -c runs spin as its child, in sh's group, which init made sh's own:
    # ending the group ends both, so the machine powers off. Ending sh alone
    # left spin running for ever (sbin/svcd's services, the same way).
    result = boot("/bin/sh -c spin\n", input="sleep 2000000\nps\nexit\n")
    assert result.exit_code == 0, result.console
    assert "init: started /bin/sh, process 4" in result.console
    spin = re.search(r"^ +(\d+) +4 +\S+ .* spin$", result.console, re.MULTILINE)
    assert spin, result.console  # spin is sh's child
    lines = result.console.splitlines()
    assert f"trylobite: process {spin.group(1)} killed" in lines
    assert lines[-2] == "trylobite: process 0 exited with code 0"
    assert lines[-1].startswith("trylobite: all processes exited")


def test_init_ends_the_programs_last_named_first():
    result = boot("/bin/spin\n/bin/spin\n/bin/spin\n")
    assert result.exit_code == 0, result.console
    killed = re.findall(r"process (\d+) killed\n", result.console)
    assert killed == ["6", "5", "4"]


# More steps than these runs take, unless init waits out the whole time it
# gives a program to end (sys.tst, NAPS): 2.2 million with it, at most 1.5
# without (2026-12-25). It is asleep for most of that time, so most of the steps
# are those of the two calls it makes between naps. Measured 2026-12-28 in the
# vi test (#234, B4c-2b-1; detrytus 2828e87): at most 1,919,713 (checks, one
# hart); svcterm's, where init waits, at least 2,597,772 (no checks).
# Measured 2026-12-28 with every write to a record asserting its lock in
# checked builds (#234, B4c-3): the vi test at most 1,607,030, and 2,704,017
# with checks; svcterm's at least 2,594,789, and 3,796,789 with checks; and
# the vi test with init waiting out NAPS at least 3,077,402 and 4,697,924. A
# bound for each build, between its two.
WAITED = 3_250_000 if CHECKED else 2_250_000


def test_init_kills_a_program_that_ignores_sigterm():
    # Ready before the shell exits: until then SIGTERM would end it.
    programs = (ROOT / "tests" / "svcterm.tst",)
    result = boot("/bin/svcterm -i\n", input="sleep 2000000\nexit\n", programs=programs)
    assert result.exit_code == 0, result.console
    assert "trylobite: process 4 killed\n" in result.console
    assert result.steps > WAITED


def test_a_program_in_a_group_may_save_after_the_leader_has_ended():
    # The script's shell ends at SIGTERM; vi, in its group, saves its text.
    disk = bin_disk(
        etc_init="pipe\n/bin/sh /script\n",
        script="sh -c 'echo dd; sleep 9000000' | vi /notes\n",
        notes="one\ntwo\n",
    )
    image = assemble_file(ROOT / "shell.s")
    result = run_image(image, input="sleep 2000000\nexit\n", disk=disk)
    assert result.exit_code == 0, result.console
    assert "vi: input ended, changes saved in /notes.save\n" in result.console
    assert Filesystem.load(disk[0]).read("notes.save") == "two\n"
    assert result.steps < WAITED


def test_programs_start_again_with_a_server_that_ends():
    # Killing the file server from the shell ends spin too, and both start
    # again.
    result = boot("/bin/spin\n", input="kill 3\nexit\n")
    console = result.console
    assert "init: fs ended, starting it again" in console
    assert console.count("init: started /bin/spin, process ") == 2


def test_a_long_etc_init_is_read_to_its_end():
    # Comments and empty lines take no room, however long: the repository's
    # etc/init, its first 729 characters cut off before, is read whole.
    text = "pipe\n" + ("#" * 800 + "\n\n") * 3 + "net\n" + "# " + "x" * 300
    result = boot(text)
    assert result.exit_code == 0, result.console
    assert trouble(result.console) == []
    assert "init: started pipe, process 4" in result.console
    assert "init: started net, process 5" in result.console


def test_the_repository_etc_init_is_read_whole():
    # Its last line, named here, lies past what one read takes.
    etc = (ROOT / "etc" / "init").read_text()
    assert etc.rstrip().endswith("/sbin/svcd") and len(etc) > 243  # CHUNK
    result = boot(etc.replace("/sbin/svcd", "/bin/spin"))
    assert trouble(result.console) == []
    assert "init: started /bin/spin, process " in result.console


def test_the_repository_daemons_start_sshd_and_not_httpd():
    # init starts ntpd and svcd; svcd starts dhcp and sshd, and not
    # httpd, which is off.
    result = boot(
        (ROOT / "etc" / "init").read_text(),
        input="sleep 6000000\nexit\n",  # until svcd has started them
        services=repository_services(),
    )
    assert result.exit_code == 0, result.console
    assert trouble(result.console) == []
    assert "init: started /sbin/ntpd, process " in result.console
    assert "init: started /sbin/svcd, process " in result.console
    assert "svcd: started dhcp, process " in result.console
    assert "svcd: started sshd, process " in result.console
    assert "httpd" not in result.console


# Steps the session below takes on its disk (the repository's /etc/init,
# its two enabled services in /etc/svc.d, bin_disk's 150 blocks), by
# detrytus --stats, 2026-12-03 on the svctl branch rebased onto main's
# 71ffdff (small files inline): 10,974,487 on one hart, 9,256,094 on
# three, the same to a few dozen steps run to run. Main alone, with the
# four service files its /etc/svc.d had (two of them off), takes
# 11,599,756 on one hart, and this branch on the same four 11,796,329, so
# its control channel and reread cost about 197,000 steps; the rest of
# the drop is two files fewer for svcd to list, stat and read
# (docs/decisions/2026-12-03-svctl-and-svcds-control-channel.md).
# svcd's boot is most of what is over the old 10 million: a first
# read of a service file measured about 274,000 steps, its access-time
# commit most of that, a stat about 90,000.
# The budget is 18% over the one-hart figure (main's own was 12% over),
# and far under the 60 million a host key made at boot would add, which
# is what the test is for.
SESSION_STEPS = 13_000_000


def test_sshd_makes_its_host_key_for_its_first_client_not_at_boot():
    # Making one takes some 60 million steps: at boot, a scripted session
    # on a new disk ran out of detrytus run's default 10 million.
    disk = bin_disk(
        etc_init=(ROOT / "etc" / "init").read_text(), services=repository_services()
    )
    shell = assemble_file(ROOT / "shell.s")
    typed = "ls\nhello | upper | wc\necho done\nexit\n"
    result = run_image(shell, input=typed, disk=disk, max_steps=SESSION_STEPS)
    assert result.exit_code == 0, result.console
    assert "1 5 38\n" in result.console
    assert "made host key" not in result.console
    assert Filesystem.load(disk[0]).lookup("etc/ssh") is None


def test_etc_init_with_more_words_than_init_keeps():
    # Each line's words fill the table (table::MOST, 729 trytes): the line
    # that does not fit, and the rest, are left out and said.
    # Eight lines of 81 trytes each (9 + 1 + 70 + 1) leave 81: not enough.
    lines = [f"/bin/spin {'a' * 70}" for _ in range(8)]
    lines += [f"/bin/spin {'a' * 75}", "/bin/touch /made"]
    result = boot("\n".join(lines) + "\n")
    assert trouble(result.console) == [
        "init: /etc/init: too long, leaving out the rest from /bin/spin"
    ]
    assert result.console.count("init: started /bin/spin, process ") == 8
    assert "started /bin/touch" not in result.console


# What init does that its own lines do not say, asked by programs of the
# image in the shell's place (INIT_SH), so that nothing waits on typing.

STAY = """
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""


def killing_shell(server: str, first: int, before: str = "", after: str = "") -> str:
    """A shell that kills `server`, process `first`, and waits to be ended;
    started again beside the new one, it runs `after` and exits."""
    return f"""
        li    a0, SYS_LOOKUP
        la    a1, 90f
        li    a2, LOOKUP_NOW
        sys
        li    t0, {first}
        bne   a0, t0, 80f
        {before}
        li    a0, SYS_KILL
        li    a1, {first}
        li    a2, KILL_ANY
        li    a3, SIGKILL
        sys
70:     li    a0, SYS_RECV
        sys
        j     70b
80:     {after}
        li    a0, SYS_EXIT
        li    a1, 0
        sys
90:     .string "{server}"
"""


def puts(label: int) -> str:
    """Print the string at numeric label `label`, below."""
    return f"""
        li    a0, SYS_PUTS
        la    a1, {label}f
        sys
"""


def test_init_refuses_a_call_and_ignores_a_notify():
    # The second call is answered only if the notify did not pass for the
    # end of the shell, whose number it carries.
    call = """
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 1
        sys
        li    t0, E_INVAL
        bne   a0, t0, 1f
"""
    body = f"""
        {call}
        li    a0, SYS_NOTIFY
        li    a1, 0
        sys
        bnez  a0, 1f
        {call}
        {puts(2)}
1:      li    a0, SYS_EXIT
        li    a1, 0
        sys
2:      .string "refused twice\\n"
"""
    result = run_image(build_with({"INIT_SH": 10}, body), disk=bin_disk())
    assert result.exit_code == 0, result.console
    assert "refused twice\n" in result.console
    assert trouble(result.console) == []


def test_init_reaps_every_server_that_ends_and_the_shell():
    # The pipe server's first start, process 4, exits before it registers;
    # the shell then kills the disk server, with which the file server and
    # the shell go. The next shell finds no zombie.
    pipe = f"""
        li    a0, SYS_GETPID
        sys
        li    t0, 4
        bne   a0, t0, 2f
        li    a0, SYS_EXIT
        li    a1, 3
        sys
2:      li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, PIPE_PROTOCOL
        sys
{STAY}
3:      .string "pipe"
"""
    scan = f"""
        addi  sp, sp, -81
        li    s0, 0                    # each process number
        li    s1, 0                    # how many processes there are
1:      li    a0, SYS_PROC
        mv    a1, s0
        mv    a2, sp
        sys
        bnez  a0, 2f
        addi  s1, s1, 1
        lw    t0, PI_STATE(sp)
        li    t1, ST_ZOMBIE
        bne   t0, t1, 2f
        {puts(91)}
2:      addi  s0, s0, 1
        li    t0, 40
        blt   s0, t0, 1b
        li    t0, 9                    # init, six servers, ipd's sender, this shell
        bne   s1, t0, 3f
        {puts(92)}
3:
"""
    shell = killing_shell("disk", 2, after=scan)
    shell += """
91:     .string "a zombie\\n"
92:     .string "nine processes\\n"
"""
    image = build_with({"INIT_PIPED": 10, "INIT_SH": 11}, pipe, shell)
    result = run_image(image, disk=bin_disk())
    assert result.exit_code == 0, result.console
    assert trouble(result.console) == [
        "init: pipe ended, starting it again",
        "init: disk ended, starting it again",
    ]
    assert "a zombie\n" not in result.console
    assert "nine processes\n" in result.console


def test_what_is_done_or_given_up_on_stays_so_when_a_server_ends():
    # touch, process 4, has exited and been reaped before the shell kills
    # the disk server: it is not run again, the pipe server and the program
    # that could not start are not tried again.
    reaped = """
        addi  sp, sp, -81
60:     li    a0, SYS_PROC
        li    a1, 4
        mv    a2, sp
        sys
        beqz  a0, 60b
"""
    image = build_with(
        {"INIT_PIPED": 27, "INIT_SH": 10}, killing_shell("disk", 2, before=reaped)
    )
    etc = "pipe\n/bin/touch /made\n/bin/spin\n/bin/nothing\n"
    result = run_image(image, disk=bin_disk(etc_init=etc))
    assert result.exit_code == 0, result.console
    console = result.console
    assert trouble(console) == [
        "init: no server named pipe",
        "init: cannot start /bin/nothing",
        "init: disk ended, starting it again",
    ]
    assert console.count("init: started /bin/touch, ") == 1
    assert console.count("init: started /bin/spin, ") == 2


def fd_probe(*names: str) -> str:
    """Say each descriptor of `names` that this program holds."""
    return "".join(
        f"""
        li    a0, SYS_FDFLAGS
        li    a1, {name}
        li    a2, 0
        sys
        li    t0, E_BADF
        beq   a0, t0, {10 + i}f
        {puts(30 + i)}
{10 + i}:
"""
        for i, name in enumerate(names)
    )


def fd_names(*names: str) -> str:
    return "".join(
        f'{30 + i}:     .string "holds {name}\\n"\n' for i, name in enumerate(names)
    )


KEPT = ("STDIN", "STDOUT", "STDERR", "DISK_FD", "NET_FD", "DEV_FD", "DEVICES_FD")


@pytest.mark.parametrize("servers", ["net\n", "net\nip\n"])
def test_the_shell_gets_no_descriptor_of_inits_and_inits_group(servers):
    # init holds the disk's, the network's and the devices' descriptors,
    # and while it starts programs the console's and a device's grant.
    body = f"""
        {fd_probe(*KEPT)}
        li    a0, SYS_GETPGRP
        li    a1, FOR_SELF
        sys
        mv    s0, a0
        li    a0, SYS_GETPGRP
        li    a1, 0
        sys
        bne   a0, s0, 1f
        {puts(2)}
1:      li    a0, SYS_EXIT
        li    a1, 0
        sys
2:      .string "init's group\\n"
{fd_names(*KEPT)}
"""
    etc = servers + "device null /sbin/nulld\n"
    result = run_image(build_with({"INIT_SH": 10}, body), disk=bin_disk(etc_init=etc))
    assert result.exit_code == 0, result.console
    assert "init: started /sbin/nulld, process " in result.console
    assert "holds" not in result.console, result.console
    assert "init's group\n" in result.console


@pytest.mark.parametrize(
    "etc_init, says",
    [
        ("device null /bin/devprobe\n", "holds a grant\n"),
        ("device null /sbin/nulld\n/bin/devprobe\n", "no grant\n"),
    ],
)
def test_a_devices_grant_is_for_its_own_program(etc_init, says):
    programs = (ROOT / "tests" / "devprobe.s",)
    result = boot(etc_init, input="sleep 2000000\nexit\n", programs=programs)
    assert re.findall(r"(?:holds a|no) grant\n", result.console) == [says]


def test_a_program_that_init_ends_itself_uses_up_no_start():
    # Each shell kills the pipe server, with which init ends the program
    # and the shell, until init gives up on it, at its fourth end.
    shell = """
        li    a0, SYS_LOOKUP
        la    a1, 90f
        li    a2, LOOKUP_NOW
        sys
        bltz  a0, 80f
        mv    a1, a0
        li    a0, SYS_KILL
        li    a2, KILL_ANY
        li    a3, SIGKILL
        sys
70:     li    a0, SYS_RECV
        sys
        j     70b
80:     li    a0, SYS_EXIT
        li    a1, 0
        sys
90:     .string "pipe"
"""
    disk = bin_disk(etc_init="pipe\n/bin/spin\n")
    result = run_image(build_with({"INIT_SH": 10}, shell), disk=disk)
    assert result.exit_code == 0, result.console
    assert "init: pipe ended too often, giving up on it\n" in result.console
    assert result.console.count("init: started /bin/spin, ") == 5


def test_a_server_started_again_does_not_get_the_devices():
    # The pipe server's second start is after init has the network's
    # descriptor, which is the IP server's alone.
    names = ("DISK_FD", "NET_FD", "DEVICES_FD")
    pipe = f"""
        {fd_probe(*names)}
        li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, PIPE_PROTOCOL
        sys
{STAY}
3:      .string "pipe"
{fd_names(*names)}
"""
    image = build_with(
        {"INIT_PIPED": 10, "INIT_SH": 11}, pipe, killing_shell("pipe", 4)
    )
    result = run_image(image, disk=bin_disk())
    assert result.exit_code == 0, result.console
    assert trouble(result.console) == ["init: pipe ended, starting it again"]
    assert "holds" not in result.console, result.console


def test_a_server_of_another_protocol_version_is_left_down():
    pipe = f"""
        li    a0, SYS_REGISTER
        la    a1, 3f
        li    a2, PIPE_PROTOCOL + 1
        sys
{STAY}
3:      .string "pipe"
"""
    result = run_image(
        build_with({"INIT_PIPED": 10}, pipe), input="exit\n", disk=bin_disk()
    )
    assert result.exit_code == 0, result.console
    assert trouble(result.console) == ["init: no server named pipe"]
    assert "init: started pipe" not in result.console


def test_init_ends_an_orphan_in_a_programs_group():
    # Program 11 spins, no longer init's descendant: the machine powers off
    # only if init ends it with the group.
    image = build_with(
        {},
        """
        li    a0, SYS_SPAWN
        li    a1, 11
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
""",
        "1:      j     1b",
    )
    disk = bin_disk(
        etc_init="/bin/orphaner\n", programs=(ROOT / "tests" / "orphaner.s",)
    )
    result = run_image(image, input="sleep 2000000\nexit\n", disk=disk)
    assert result.exit_code == 0, result.console
    # The program and program 11, whose parent had exited before.
    assert result.console.count(" killed\n") == 2, result.console


def test_init_ends_a_program_that_has_left_its_group():
    image = build_with({}, STAY)
    disk = bin_disk(etc_init="/bin/leaver\n", programs=(ROOT / "tests" / "leaver.s",))
    result = run_image(image, input="sleep 2000000\nexit\n", disk=disk)
    assert result.exit_code == 0, result.console
    assert trouble(result.console) == []
    assert "trylobite: process 4 killed\n" in result.console
    assert result.steps < WAITED  # asked by its number, it ended at once
    assert result.code_of(0) == 0


def test_a_space_after_a_programs_last_argument_adds_none():
    # touch would be given an empty name, and fail.
    result = boot("/bin/touch /made \n", input="sleep 2000000\nexit\n")
    assert "trylobite: process 4 exited with code 0\n" in result.console


@pytest.mark.parametrize("line", ["device", "device x", "device x nulld"])
def test_a_device_line_without_a_name_or_a_path_is_said(line):
    result = boot(f"{line}\npipe\n")
    assert trouble(result.console) == [
        "init: /etc/init: device needs a name and a program's path"
    ]
    assert "init: started pipe, process 4" in result.console


def test_etc_init_with_more_programs_than_init_keeps():
    lines = [f"/bin/touch /made{n}\n" for n in range(9)]
    result = boot("".join(lines) + "/bin/spin\npipe\n")
    assert trouble(result.console) == [
        "init: /etc/init: too many programs, leaving out /bin/spin"
    ]
    assert result.console.count("init: started /bin/touch, process ") == 9
    assert "init: started pipe, process 4" in result.console


@pytest.mark.parametrize("last, started", [(70, 9), (71, 8)])
def test_etc_init_with_as_many_words_as_init_keeps(last, started):
    # Nine lines of 81 trytes are all 729 (table::MOST); one more is too many.
    lines = [f"/bin/spin {'a' * 70}\n" for _ in range(8)]
    result = boot("".join(lines) + f"/bin/spin {'a' * last}\n")
    assert result.console.count("init: started /bin/spin, process ") == started
    assert len(trouble(result.console)) == 9 - started


def test_a_line_too_long_to_say_is_cut_short():
    result = boot("x" * 200 + "\n")
    line = "init: /etc/init: no server named " + "x" * 200
    assert trouble(result.console) == [line[:79]]
    assert "$ exit\n" in result.console
