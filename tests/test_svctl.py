"""svctl (sbin/svctl/main.tst) and the `svc` name sbin/svcd/main.tst serves: what the
services are doing, from svcd, and which exist, from the files."""

import re
from pathlib import Path

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem, enable_text, put_shipped

SVCASK = ROOT / "tests" / "svcask.tst"
SVCWHO = ROOT / "tests" / "svcwho.tst"
SVCTERM = ROOT / "tests" / "svcterm.tst"
CRASH = ROOT / "tests" / "crash.s"
E_PERM, E_INVAL, E_NOENT, E_FAULT = -21, -10, -5, -12  # include/layout.s
ADA = "ada:x:1000:100:Ada:/etc:/bin/sh\n"
USERS_GROUP = "users:x:100:\n"
# svcd starts its services while the shell already reads its input, and
# registers `svc` after the first of them: wait for that (about 2,000,000
# steps with two spinners, as test_svcd's boot does).
SETTLE = "sleep 4000000\n"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def spinner(disabled: bool = False) -> str:
    """A service that runs until stopped: spin, as _dhcp."""
    return "svc.cmd=spin\nsvc.user=_dhcp\n" + ("svc.disabled=1\n" if disabled else "")


def boot(
    shell,
    services,
    typed,
    settle=SETTLE,
    etc_init="/sbin/svcd\n",
    shipped=None,
    **kwargs,
) -> tuple[str, Path]:
    """The console of shell.s on a disk whose /etc/init is etc_init, with
    these services (/etc/svc.d) and shipped ones (/usr/share/svc, off) and
    the user ada, after SETTLE and typed; and the disk file as the run left
    it, for Filesystem.load in a test of what the file verbs wrote."""
    disk = bin_disk(
        etc_init=etc_init,
        services=services,
        passwd=ADA,
        group=USERS_GROUP,
        **kwargs,
    )
    if shipped:
        made = Filesystem.load(disk[0])
        put_shipped(made, shipped, [])
        made.save(disk[0])
    result = run_image(
        shell, input=settle + typed + "exit\n", disk=disk, max_steps=80_000_000
    )
    assert result.exit_code == 0, result.console
    # The kernel's own lines come between a program's and the prompt.
    console = re.sub(r"trylobite: [^\n]*\n", "", result.console)
    return console, disk[0]


def session(shell, services, typed, **kwargs) -> str:
    """boot's console alone."""
    return boot(shell, services, typed, **kwargs)[0]


def output_of(console: str, command: str) -> str:
    """What the typed command printed: the text between its echoed line
    and the next prompt."""
    start = console.index(f"$ {command}\n") + len(f"$ {command}\n")
    return console[start : console.index("$ ", start)]


def outputs_of(console: str, command: str) -> list[str]:
    """What each run of the typed command printed, in order."""
    echoed = f"$ {command}\n"
    starts = [m.end() for m in re.finditer(re.escape(echoed), console)]
    return [console[at : console.index("$ ", at)] for at in starts]


def test_ls_started_and_check_as_root(shell):
    console = session(
        shell,
        {"a": spinner(), "b": spinner(disabled=True)},
        "svctl ls started\nsvctl check a\necho $?\nsvctl check b\necho $?\n",
    )
    assert output_of(console, "svctl ls started") == "a\n", console
    assert output_of(console, "svctl check a") == "a(ok)\n", console
    # The first echo is the status of the check just before it.
    first = console.index("$ echo $?\n")
    assert console[first:].split("\n")[1] == "0", console
    assert output_of(console, "svctl check b") == "b(failed)\nsh: exit 1\n", console
    second = console.rindex("$ echo $?\n")
    assert console[second:].split("\n")[1] == "1", console


def test_a_user_may_look(shell):
    console = session(
        shell,
        {"a": spinner(), "b": spinner(disabled=True)},
        'su -c "svctl ls started" ada\nsu -c "svctl check a" ada\n'
        'su -c "svctl ls on" ada\nsu -c "svctl ls off" ada\n',
    )
    assert output_of(console, 'su -c "svctl ls started" ada') == "a\n", console
    assert output_of(console, 'su -c "svctl check a" ada') == "a(ok)\n", console
    # The service files are root's and their user's alone to read, so
    # what is enabled comes from svcd for ada.
    assert output_of(console, 'su -c "svctl ls on" ada') == "a\n", console
    assert output_of(console, 'su -c "svctl ls off" ada') == "b\n", console


def test_a_short_status_buffer_is_retried(shell):
    # Failed services cost no process and no RAM: forty of them, whose
    # status lines together outgrow svctl's first buffer of 1,024 trytes.
    # Only svcd knows which failed, so a list cut at the buffer's end would
    # show.
    names = [f"service-number-{n:02}" for n in range(40)]
    services = {n: "svc.cmd=no-such-program\nsvc.user=_dhcp\n" for n in names}
    status = "".join(f"{n} failed on - 0 -\n" for n in names)
    assert len(status) > 1024, "the first buffer would hold it all"
    console = session(
        shell,
        services,
        "svctl ls failed\nsvctl ls all\n",
        settle="sleep 40000000\n",  # forty files to read
        blocks=243,
    )
    assert output_of(console, "svctl ls failed") == "".join(f"{n}\n" for n in names)
    # The programs of /etc/init are listed too, marked.
    assert output_of(console, "svctl ls all") == (
        "".join(f"{n}\n" for n in names) + "svcd (init)\n"
    )


def test_only_root_may_change_what_runs(shell):
    # Status is anyone's. Every other operation, a made-up one included,
    # is refused with E_PERM to a user, and judged on its merits for root
    # (an operation svcd does not know is E_INVAL).
    ops = [1, 2, 3, 4, 5, 9]
    typed = "".join(f'su -c "svcask {op}" ada\n' for op in ops)
    typed += 'svcask 9\nsu -c "svcask 0" ada\n'
    console = session(shell, {"a": spinner()}, typed, programs=(SVCASK,))
    for op in ops:
        reply = output_of(console, f'su -c "svcask {op}" ada')
        assert reply == f"svcask reply={E_PERM}\n", (op, console)
    assert output_of(console, "svcask 9") == f"svcask reply={E_INVAL}\n", console
    # With no buffer, the reply is still the text's length: a user may ask.
    status = output_of(console, 'su -c "svcask 0" ada')
    assert re.fullmatch(r"svcask reply=[1-9]\d*\n", status), console


def test_the_files_alone_say_what_exists_when_svcd_is_not_running(shell):
    # /etc/init has no svcd, only a program line of its own.
    console = session(
        shell,
        {"a": spinner(), "b": spinner(disabled=True)},
        "svctl ls all\nsvctl ls on\nsvctl ls off\nsvctl ls started\nsvctl check a\n",
        etc_init="/bin/echo hi\n",
    )
    assert output_of(console, "svctl ls all") == "a\nb\necho (init)\n", console
    assert output_of(console, "svctl ls on") == "a\n", console
    assert output_of(console, "svctl ls off") == "b\n", console
    # What runs is svcd's to say: nothing without it.
    refused = "svctl: svcd is not running\nsh: exit 1\n"
    assert output_of(console, "svctl ls started") == refused, console
    assert output_of(console, "svctl check a") == refused, console


def test_status_says_each_services_state_process_starts_and_last_end(shell):
    services = {
        "a": spinner(),
        "b": spinner(disabled=True),
        "crashy": "svc.cmd=/bin/crash\nsvc.user=_dhcp\n",
        "w": "svc.cmd=/bin/svcwho w\nsvc.user=_dhcp\n",
        "x": "svc.cmd=/bin/svcwho x\nsvc.user=_dhcp\nsvc.after=y\n",
        "y": "svc.cmd=/bin/svcwho y\nsvc.user=_dhcp\nsvc.after=x\n",
    }
    console = session(
        shell,
        services,
        "svcask 0 text\n",
        settle="sleep 8000000\n",  # crashy starts four times
        programs=(SVCASK, SVCWHO, CRASH),
    )
    lines = output_of(console, "svcask 0 text").splitlines()
    # RESTARTS counts the starts again that were done: crashy was started
    # again 3 times and its 4th end gave up. A cycle's services are failed
    # too, and never started: no restarts.
    expected = [
        r"a running on [1-9]\d* 0 -",
        r"b disabled off - 0 -",
        r"crashy failed on - 3 fault=\d+",
        r"w done on - 0 exit=0",
        r"x failed on - 0 -",
        r"y failed on - 0 -",
    ]
    assert re.fullmatch(r"svcask reply=\d+", lines[0]), console
    assert int(lines[0].split("=")[1]) == sum(len(m) + 1 for m in lines[1:]), console
    assert len(lines) == 1 + len(expected), console
    for line, pattern in zip(lines[1:], expected, strict=True):
        assert re.fullmatch(pattern, line), (line, console)


def test_a_user_without_svcd_is_not_told_an_enabled_service_is_off(shell):
    # The files are root's and their user's alone to read: without svcd to
    # say, ada cannot tell, and must be told so rather than that a (enabled)
    # is off. Nothing is listed as on or off, the failure is said, exit 1.
    console = session(
        shell,
        {"a": spinner(), "b": spinner(disabled=True)},
        'su -c "svctl ls on" ada\nsu -c "svctl ls off" ada\n'
        "su -c 'svctl ls on; echo $?' ada\n",
        etc_init="/bin/echo hi\n",
    )
    said = "svctl: cannot read /etc/svc.d/{}: permission denied\n"
    for which in ("on", "off"):
        out = output_of(console, f'su -c "svctl ls {which}" ada')
        assert "a" not in out.splitlines(), console
        assert said.format("a") in out and said.format("b") in out, console
        assert out.endswith("sh: exit 1\n"), console
    assert output_of(console, "su -c 'svctl ls on; echo $?' ada").endswith("\n1\n"), (
        console
    )


def test_ls_on_does_not_list_a_file_svcd_left_out(shell):
    # svcd refuses a service file that is not root's (mode 644 here): it
    # answered, and it does not know the name, so the file's word is not
    # taken for "on" (the start of it is refused as not a service).
    disk = bin_disk(
        etc_init="/sbin/svcd\n",
        services={"a": spinner(), "bad": spinner()},
        passwd=ADA,
        group=USERS_GROUP,
    )
    made = Filesystem.load(disk[0])
    made.chmod("etc/svc.d/bad", 0o644)
    made.save(disk[0])
    result = run_image(
        shell,
        input=SETTLE + "svctl ls on\nsvctl start bad\necho $?\nexit\n",
        disk=disk,
        max_steps=80_000_000,
    )
    console = re.sub(r"trylobite: [^\n]*\n", "", result.console)
    assert "svcd: /etc/svc.d/bad: not root's" in console, console
    assert "svctl: bad is not a service" in output_of(console, "svctl start bad")
    assert output_of(console, "svctl ls on") == "a\n", console


def ignoring_term() -> str:
    """A service that ignores SIGTERM, so that only SIGKILL stops it."""
    return "svc.cmd=svcterm -i\nsvc.user=_dhcp\n"


def test_stop_is_not_restarted_and_start_brings_it_back(shell):
    console = session(
        shell,
        {"a": spinner()},
        "svcask 0 text\nsvctl stop a\necho $?\nsvctl check a\nsvcask 0 text\n"
        "svctl start a\nsvctl check a\nsvcask 0 text\n",
        programs=(SVCASK,),
    )
    # A stop is silent, waits until the service has ended, and exits 0.
    assert output_of(console, "svctl stop a") == "", console
    assert output_of(console, "echo $?") == "0\n", console
    assert output_of(console, "svctl check a") == "a(failed)\nsh: exit 1\n", console
    # SIGTERM (15) ended it, and svcd did not start it again.
    assert "a stopped on - 0 signal=15" in console, console
    assert "starting it again" not in console, console
    # `start` brings it back, as a new process.
    assert "svcd: started a, process" in output_of(console, "svctl start a"), console
    assert console.count("svcd: started a, process") == 2, console
    after = console[console.index("$ svctl start a\n") :]
    assert output_of(after, "svctl check a") == "a(ok)\n", console
    # Running again as a new process: no starts again counted, its last end
    # the one before.
    first, _, last = outputs_of(console, "svcask 0 text")
    before = re.search(r"a running on (\d+) 0 -", first)
    again = re.search(r"a running on (\d+) 0 signal=15", last)
    assert before and again, console
    assert before[1] != again[1], console


def test_a_service_ignoring_term_is_killed_after_the_grace(shell):
    console = session(
        shell,
        {"t": ignoring_term()},
        "svctl check t\nsvctl stop t\necho $?\nsvctl ls stopped\nsvcask 0 text\n",
        programs=(SVCASK, SVCTERM),
    )
    # It was running, ignoring SIGTERM: only SIGKILL (9) can have ended it.
    assert output_of(console, "svctl check t") == "t(ok)\n", console
    assert output_of(console, "svctl stop t") == "", console
    assert output_of(console, "echo $?") == "0\n", console
    assert output_of(console, "svctl ls stopped") == "t\n", console
    assert "t stopped on - 0 signal=9" in output_of(console, "svcask 0 text"), console
    assert "starting it again" not in console, console


def test_two_stops_end_it_once(shell):
    # A second stop of a service already stopping changes nothing about
    # that stop. A second timer, or a deadline pushed out by the second
    # call, would put the kill of a service ignoring SIGTERM past the first
    # deadline, and a status asked between the two would still say stopping.
    # The sleeps are in ticks, and a command costs c more, starting a
    # program from the disk: about 1,300,000 on 2026-12-03 (printing
    # sys::ticks in svcask), 650,000 to 800,000 once copies were tmove
    # (2026-12-05: sleeps of 700,000 put the status before D, 1,000,000
    # after it). With D the first deadline, 3,000,000 after the first
    # stop, the second stop comes 1,300,000 + c after the first, before D,
    # and the status 1,300,000 + c after that: past D (so the service is
    # stopped) and short of the second stop's deadline, which a re-armed
    # one would have made it (so a service still stopping would show).
    # That holds for any c from about 250,000 to 1,600,000.
    console = session(
        shell,
        {"t": ignoring_term()},
        "svcask 2 t\nsleep 1300000\nsvcask 2 t\nsleep 1300000\nsvcask 0 text\n",
        programs=(SVCASK, SVCTERM),
    )
    assert outputs_of(console, "svcask 2 t") == ["svcask reply=0\n"] * 2, console
    assert "t stopped on - 0 signal=9" in output_of(console, "svcask 0 text"), console
    assert "starting it again" not in console, console
    assert console.count("svcd: started t, process") == 1, console


def test_reload_sends_hup(shell):
    console = session(
        shell,
        {"t": "svc.cmd=svcterm\nsvc.user=_dhcp\n", "b": spinner(disabled=True)},
        "svctl reload t\nsvctl reload t\nsvctl reload b\necho $?\nsvctl check t\n",
        programs=(SVCTERM,),
    )
    # It was signalled twice, and went on running.
    assert console.count("svcterm hup") == 2, console
    # Only a running service can be reloaded.
    refused = "svctl: b is not running\nsh: exit 1\n"
    assert output_of(console, "svctl reload b") == refused, console
    assert output_of(console, "svctl check t") == "t(ok)\n", console


def test_start_after_failed(shell):
    console = session(
        shell,
        {"c": "svc.cmd=/bin/crash\nsvc.user=_dhcp\n"},
        "svctl ls failed\nsvctl start c\nsleep 8000000\n"
        "svctl ls failed\nsvcask 0 text\n",
        settle="sleep 8000000\n",  # c starts four times
        programs=(SVCASK, CRASH),
    )
    assert output_of(console, "svctl ls failed").startswith("c\n"), console
    # Started by hand it gets its three starts again: a count that `start`
    # did not reset would give up at once, so 5 starts in all, not 8.
    assert console.count("svcd: started c, process") == 8, console
    assert console.count("ended too often, giving up on it") == 2, console
    assert re.search(r"c failed on - 3 fault=\d+", console), console


def test_a_user_may_not_change(shell):
    console = session(
        shell,
        {"a": spinner()},
        'su -c "svctl stop a" ada\nsu -c "svctl stop a; echo $?" ada\n'
        'su -c "svctl check a" ada\n',
    )
    refused = "svctl: not allowed\n"
    out = output_of(console, 'su -c "svctl stop a" ada')
    assert out == refused + "sh: exit 1\n", console
    out = output_of(console, 'su -c "svctl stop a; echo $?" ada')
    assert out == refused + "1\n", console
    assert output_of(console, 'su -c "svctl check a" ada') == "a(ok)\n", console


BAD = ["../x", "''", "/sbin/ntpd", '"a b"', "a" * 61, ".hidden"]
BAD_NAME = "svctl: bad service name\nsh: exit 1\n"


@pytest.mark.parametrize("etc_init", ["/bin/echo hi\n", "/sbin/svcd\n/bin/echo hi\n"])
def test_bad_names_and_init_programs_are_refused(shell, etc_init):
    # svctl refuses by itself, before it calls svcd, so with svcd not
    # running the word is the same (and not "svcd is not running").
    typed = "".join(f"svctl stop {n}\n" for n in BAD)
    typed += "svctl restart echo\nsvctl start ''\nsvctl reload '..'\n"
    console = session(shell, {"a": spinner()}, typed, etc_init=etc_init)
    for name in BAD:
        assert output_of(console, f"svctl stop {name}") == BAD_NAME, (name, console)
    assert output_of(console, "svctl restart echo") == (
        "svctl: echo is init's\nsh: exit 1\n"
    ), console
    assert output_of(console, "svctl start ''") == BAD_NAME, console
    assert output_of(console, "svctl reload '..'") == BAD_NAME, console


def test_the_longest_name_is_a_name_and_not_a_service(shell):
    # 60 code points pass the check, so that the 61 above are bad for their
    # length alone: svcd is asked, and has no such service.
    name = "a" * 60
    console = session(shell, {"a": spinner()}, f"svctl stop {name}\n")
    out = output_of(console, f"svctl stop {name}")
    assert out == f"svctl: {name} is not a service\nsh: exit 1\n", console


def test_svcd_refuses_a_bad_name_from_any_caller(shell):
    # svctl checks first, but svcd must not trust it: a raw call is judged
    # on its own, so that no name reaches a path outside /etc/svc.d.
    names = ["..", "a/b", ".hidden", "a b", "", "a" * 61, "long"]
    ops = (1, 2, 3, 4)
    typed = "".join(f"svcask {op} '{n}'\n" for op in ops for n in names)
    typed += "svcask 2 nosuch\nsvcask 0 text\n"
    console = session(shell, {"a": spinner()}, typed, programs=(SVCASK,))
    for op in ops:
        for n in names:
            out = output_of(console, f"svcask {op} '{n}'")
            assert out == f"svcask reply={E_INVAL}\n", (op, n, console)
    assert output_of(console, "svcask 2 nosuch") == f"svcask reply={E_NOENT}\n"
    # Nothing it was given touched `a`.
    assert re.search(r"a running on [1-9]\d* 0 -", console), console


def test_status_into_an_unmapped_buffer_is_a_fault_and_svcd_goes_on(shell):
    console = session(
        shell,
        {"a": spinner()},
        "svcask 0 unmapped\nsvcask 0 text\n",
        programs=(SVCASK,),
    )
    out = output_of(console, "svcask 0 unmapped")
    assert out == f"svcask reply={E_FAULT}\n", console
    # A second status call is answered: svcd did not end with the first.
    out = output_of(console, "svcask 0 text")
    assert re.search(r"a running on [1-9]\d* 0 -", out), console


def test_restart_stops_a_service_and_starts_it_again(shell):
    # The second one only ends at SIGKILL, so its restart is the start a
    # stop that has to wait out the grace is followed by.
    console = session(
        shell,
        {"a": spinner(), "t": ignoring_term()},
        "svctl restart a\necho $?\nsvctl restart t\necho $?\nsvcask 0 text\n"
        "svctl restart a\n",
        programs=(SVCASK, SVCTERM),
    )
    assert console.count("svcd: started a, process") == 3, console
    assert console.count("svcd: started t, process") == 2, console
    assert console.count("$ echo $?\n0\n") == 2, console
    status = output_of(console, "svcask 0 text")
    assert re.search(r"a running on [1-9]\d* 0 signal=15\n", status), console
    assert re.search(r"t running on [1-9]\d* 0 signal=9\n", status), console
    assert "starting it again" not in console, console


def test_a_name_in_unmapped_memory_is_a_fault_and_svcd_goes_on(shell):
    # The name's trytes are copied in from the caller's memory, so a name
    # buffer outside it must fail that copy, not reach a match: of the
    # operations that take one, each is E_FAULT. The size (10) is a legal
    # one, or the call would be refused for its length instead.
    ops = (1, 2, 3, 4)
    typed = "".join(f"svcask {op} unmapped-name\n" for op in ops) + "svcask 0 text\n"
    console = session(shell, {"a": spinner()}, typed, programs=(SVCASK,))
    for op in ops:
        out = output_of(console, f"svcask {op} unmapped-name")
        assert out == f"svcask reply={E_FAULT}\n", (op, console)
    assert re.search(r"a running on [1-9]\d* 0 -", output_of(console, "svcask 0 text"))


# The shipped copy of a service svctl enables: off, with a CRLF line and no
# final newline, which `enable` must keep as the disk tool's enable_text does.
SHIPPED_T = "# shipped\nsvc.cmd=svcterm\r\nsvc.user=_dhcp\nsvc.disabled=1"
FILE_MODE = 0o640
DHCP_GID = 80  # etc/passwd
HTTPD_GID = 81


def files_of(path: Path) -> dict[str, tuple[str, int, int, int]]:
    """/etc/svc.d of the disk as a run left it, as name to (text, owner,
    group, mode): Filesystem.load checks the disk whole as it reads it."""
    made = Filesystem.load(path)
    return {
        name: (made.read(f"etc/svc.d/{name}"), n.uid, n.gid, n.mode & 0o7777)
        for name, n in made.listdir("etc/svc.d")
    }


def test_enable_copies_from_share_and_start_starts_it(shell):
    console, disk = boot(
        shell,
        {"a": spinner()},
        "svctl ls off\nsvctl enable t\necho $?\nsvctl ls on\nsvctl check t\n"
        "svctl start t\nsvctl check t\n",
        programs=(SVCTERM,),
        shipped={"t": SHIPPED_T},
    )
    assert output_of(console, "svctl ls off") == "t\n", console
    # Silent, and it does not start it.
    assert output_of(console, "svctl enable t") == "", console
    assert output_of(console, "echo $?") == "0\n", console
    assert output_of(console, "svctl ls on") == "a\nt\n", console
    assert outputs_of(console, "svctl check t")[0] == "t(failed)\nsh: exit 1\n"
    assert "svcd: started t" not in console.split("$ svctl start t\n")[0], console
    assert outputs_of(console, "svctl check t")[1] == "t(ok)\n", console
    # Root's, in the group of the user it names, mode 640, and the text the
    # disk tool leaves when it enables a shipped service.
    text, uid, gid, mode = files_of(disk)["t"]
    assert text == enable_text(SHIPPED_T), text
    assert (uid, gid, mode) == (0, DHCP_GID, FILE_MODE)


def test_disable_leaves_it_running_as_rogue(shell):
    console, disk = boot(
        shell,
        {"a": spinner()},
        "svctl disable a\necho $?\nsvctl ls rogue\nsvctl ls on\nsvctl ls off\n"
        "svctl check a\nsvctl stop a\nsvctl ls rogue\nsvctl ls started\n"
        "svctl ls stopped\nsvctl ls off\nsvcask 0 text\n",
        programs=(SVCASK,),
    )
    assert output_of(console, "svctl disable a") == "", console
    assert output_of(console, "echo $?") == "0\n", console
    # Running, not enabled: rogue, and so off, but still running.
    assert outputs_of(console, "svctl ls rogue")[0] == "a\n", console
    assert output_of(console, "svctl ls on") == "", console
    assert output_of(console, "svctl ls off") == "a\n", console
    assert output_of(console, "svctl check a") == "a(ok)\n", console
    # Once it has ended it is no one's problem, and not started again.
    assert outputs_of(console, "svctl ls rogue")[1] == "", console
    assert output_of(console, "svctl ls started") == "", console
    # What the process did and what the file says are two words: it was
    # stopped, and it is off.
    assert output_of(console, "svctl ls stopped") == "a\n", console
    assert outputs_of(console, "svctl ls off")[1] == "a\n", console
    assert "a stopped off - 0 signal=15" in output_of(console, "svcask 0 text"), console
    assert "starting it again" not in console, console
    text, uid, gid, mode = files_of(disk)["a"]
    assert text == spinner() + "svc.disabled=1\n", text
    assert (uid, gid, mode) == (0, DHCP_GID, FILE_MODE)


def test_disable_of_a_shipped_only_service_is_already_off(shell):
    # It has no file in /etc/svc.d, so it is off already: said, exit 0,
    # nothing written. A name nothing has is still an error.
    console, disk = boot(
        shell,
        {"a": spinner()},
        "svctl disable t\necho $?\nsvctl disable nosuch\nsvctl ls off\n",
        shipped={"t": SHIPPED_T},
    )
    assert output_of(console, "svctl disable t") == "t is already off\n", console
    assert output_of(console, "echo $?") == "0\n", console
    out = output_of(console, "svctl disable nosuch")
    assert out == "svctl: no service nosuch\nsh: exit 1\n", console
    assert output_of(console, "svctl ls off") == "t\n", console
    assert sorted(files_of(disk)) == ["a"]


def test_reread_adds_and_drops(shell):
    # n comes with `enable`'s reread: listed, not started. b's file moved
    # away while it runs, then a reread of its own (svcask 5): b is kept
    # while it runs, rogue, and gone once it ends, from svcd's list and so
    # from `ls all`, since no file names it.
    console = session(
        shell,
        {"a": spinner(), "b": spinner()},
        "svctl enable n\nsvctl ls on\nsvctl check n\nmv /etc/svc.d/b /b.old\n"
        "svcask 5\nsvctl ls rogue\nsvctl check b\nsvcask 0 text\n"
        "svctl stop b\necho $?\nsvctl ls rogue\nsvctl ls all\nsvcask 0 text\n",
        programs=(SVCASK,),
        shipped={"n": "svc.cmd=spin\nsvc.user=_dhcp\nsvc.disabled=1\n"},
    )
    assert output_of(console, "svctl ls on") == "a\nb\nn\n", console
    assert output_of(console, "svctl check n") == "n(failed)\nsh: exit 1\n", console
    assert output_of(console, "svcask 5") == "svcask reply=0\n", console
    assert output_of(console, "svctl ls rogue") == "b\n", console
    assert output_of(console, "svctl check b") == "b(ok)\n", console
    before, after = outputs_of(console, "svcask 0 text")
    assert re.search(r"^b running gone [1-9]\d* 0 -$", before, re.M), console
    assert re.search(r"^n waiting on - 0 -$", before, re.M), console
    assert "svcd: started n" not in console, console
    # Stopping a rogue is silent, and it is gone when svctl has waited.
    assert output_of(console, "svctl stop b") == "", console
    assert output_of(console, "echo $?") == "0\n", console
    # Ended, b is not listed at all.
    assert outputs_of(console, "svctl ls rogue")[1] == "", console
    assert output_of(console, "svctl ls all") == "a\nn\nsvcd (init)\n", console
    assert not re.search(r"^b ", after, re.M), console
    assert re.search(r"^a running on [1-9]\d* 0 -$", after, re.M), console
    assert "starting it again" not in console, console


def test_reread_mid_stop_changes_nothing_about_the_stop(shell):
    # The service ignores SIGTERM, so it stays stopping until svcd's
    # SIGKILL: a reread in that window must keep its process, state and
    # deadline, not replace it with a fresh entry that reads as waiting.
    console = session(
        shell,
        {"t": ignoring_term()},
        "svcask 2 t\nsvcask 5\nsvcask 0 text\nsleep 4000000\nsvcask 0 text\n",
        programs=(SVCASK, SVCTERM),
    )
    assert output_of(console, "svcask 5") == "svcask reply=0\n", console
    during, after = outputs_of(console, "svcask 0 text")
    assert re.search(r"^t stopping on [1-9]\d* 0 -$", during, re.M), console
    assert re.search(r"^t stopped on - 0 signal=9$", after, re.M), console
    assert console.count("svcd: started t, process") == 1, console
    assert "starting it again" not in console, console


def test_set_and_get(shell):
    # A file with a repeated key, comments, and no final newline.
    text = (
        "# a comment\nsvc.cmd=svcwho a\nsvc.user=_dhcp\nURL=old\n# mid\n"
        "URL=older\n# tail"
    )
    console, disk = boot(
        shell,
        {"a": text},
        "svctl set a URL http://x/?a=b\nsvctl set a URL http://x/?a=b\n"
        "svctl get a URL\nsvctl get a\nsvctl get a NOPE\necho $?\n"
        "svctl set a LAST 1\nsvctl start a\n",
        programs=(SVCWHO,),
    )
    assert outputs_of(console, "svctl set a URL http://x/?a=b") == ["", ""], console
    assert output_of(console, "svctl get a URL") == "http://x/?a=b\n", console
    # One line of that key, where the first was, comments kept.
    shown = output_of(console, "svctl get a")
    assert shown.rstrip("\n") == (
        "# a comment\nsvc.cmd=svcwho a\nsvc.user=_dhcp\nURL=http://x/?a=b\n"
        "# mid\n# tail"
    ), console
    assert (
        output_of(console, "svctl get a NOPE") == "svctl: a has no NOPE\nsh: exit 1\n"
    )
    # A line with no newline before it gets one.
    assert files_of(disk)["a"][0] == (
        "# a comment\nsvc.cmd=svcwho a\nsvc.user=_dhcp\nURL=http://x/?a=b\n"
        "# mid\n# tail\nLAST=1\n"
    )
    # Started again, it has the new value (the last of the old, before).
    first, second = re.findall(r"svcwho a [^\n]*", console)
    assert re.search(r"URL=older(;|$)", first), console
    assert first.count("URL=") == 1, console  # one value, the last
    assert re.search(r"URL=http://x/\?a=b;LAST=1$", second), console


def test_set_user_regroups_the_file_and_a_missing_user_is_refused(shell):
    console, disk = boot(
        shell,
        {"a": "svc.cmd=svcterm\nsvc.user=_dhcp\nsvc.disabled=1\n"},
        "svctl set a svc.user nosuch\necho $?\nsvctl set a svc.user _httpd\n"
        "svctl start a\nsvctl check a\n",
        programs=(SVCTERM,),
    )
    refused = output_of(console, "svctl set a svc.user nosuch")
    assert refused == "svctl: no such user nosuch\nsh: exit 1\n", console
    # Its file, regrouped, is one svcd takes: it can start the service.
    assert output_of(console, "svctl check a") == "a(ok)\n", console
    text, uid, gid, mode = files_of(disk)["a"]
    assert "svc.user=_httpd\n" in text and "nosuch" not in text, text
    assert (uid, gid, mode) == (0, HTTPD_GID, FILE_MODE)


def test_the_file_verbs_work_without_svcd(shell):
    console, disk = boot(
        shell,
        {"a": spinner(disabled=True)},
        "svctl enable t\necho $?\nsvctl set t K V\nsvctl disable a\nsvctl get t K\n",
        etc_init="/bin/echo hi\n",
        shipped={"t": SHIPPED_T},
    )
    skipped = "svctl: svcd is not running, so nothing was read again\n"
    assert output_of(console, "svctl enable t") == skipped, console
    assert output_of(console, "echo $?") == "0\n", console
    assert output_of(console, "svctl set t K V") == skipped, console
    assert output_of(console, "svctl get t K") == "V\n", console
    files = files_of(disk)
    assert files["t"][0] == enable_text(SHIPPED_T) + "K=V\n", files
    assert "svc.disabled=1\n" in files["a"][0], files


def test_a_user_may_not_get_or_set(shell):
    typed = (
        'su -c "svctl get a" ada\nsu -c "svctl set a K V" ada\n'
        'su -c "svctl disable a" ada\nsu -c "svctl enable t" ada\n'
        "su -c 'svctl enable a; echo $?' ada\n"
    )
    console, disk = boot(shell, {"a": spinner()}, typed, shipped={"t": SHIPPED_T})
    denied = r"svctl: /etc/svc\.d/(a|\.svctl\.\d+): permission denied\n"
    for command in ("get a", "set a K V", "disable a", "enable t"):
        out = output_of(console, f'su -c "svctl {command}" ada')
        assert re.fullmatch(denied + r"sh: exit 1\n", out), (command, out)
    out = output_of(console, "su -c 'svctl enable a; echo $?' ada")
    assert re.fullmatch(denied + r"1\n", out), out
    # Nothing was written, and no half-made file is left.
    files = files_of(disk)
    assert files == {"a": (spinner(), 0, DHCP_GID, FILE_MODE)}, files


BAD_VERBS = [
    "enable ../../etc/passwd",
    "enable ''",
    "disable .x",
    "set .x K V",
    "set 'a b' K V",
    "get ../x",
    "get '' K",
]


def test_bad_names_for_file_verbs(shell):
    # Refused before anything is read or written: no file appears and
    # /etc/passwd stays as it was, which a name taken as a path would not.
    typed = "".join(f"svctl {c}\n" for c in BAD_VERBS)
    # Init's own programs are refused as `stop` refuses them; a name no
    # service has, or a key, or a value, svctl cannot write, is too.
    typed += (
        "svctl enable echo\nsvctl set echo K V\nsvctl enable nosuch\n"
        "svctl set a K=V x\nsvctl set a '' x\nsvctl set a '#' x\n"
        "svctl set a svc.disabled 2\nsvctl disable nosuch\nsvctl get nosuch\n"
        "svctl set a K\nsvctl enable\n"
    )
    console, disk = boot(
        shell, {"a": spinner()}, typed, etc_init="/sbin/svcd\n/bin/echo hi\n"
    )
    for command in BAD_VERBS:
        out = output_of(console, f"svctl {command}")
        assert out == BAD_NAME, (command, console)
    init = "svctl: echo is init's\nsh: exit 1\n"
    assert output_of(console, "svctl enable echo") == init, console
    assert output_of(console, "svctl set echo K V") == init, console
    for command in ("enable nosuch", "disable nosuch", "get nosuch"):
        out = output_of(console, f"svctl {command}")
        assert out == "svctl: no service nosuch\nsh: exit 1\n", (command, console)
    for command in ("set a K=V x", "set a '' x", "set a '#' x"):
        out = output_of(console, f"svctl {command}")
        assert out == "svctl: bad key\nsh: exit 1\n", (command, console)
    refused = output_of(console, "svctl set a svc.disabled 2")
    assert refused == "svctl: a: svc.disabled is neither 0 nor 1\nsh: exit 1\n"
    assert output_of(console, "svctl set a K").startswith("usage: svctl"), console
    assert output_of(console, "svctl enable").startswith("usage: svctl"), console
    assert files_of(disk) == {"a": (spinner(), 0, DHCP_GID, FILE_MODE)}
    made = Filesystem.load(disk)
    passwd = (ROOT / "etc" / "passwd").read_text() + ADA
    assert made.read("etc/passwd") == passwd


def test_enable_refuses_a_service_whose_user_does_not_exist(shell):
    # A file svcd would leave out is never written.
    console, disk = boot(
        shell,
        {"a": spinner()},
        "svctl enable w\necho $?\nsvctl enable x\n",
        shipped={
            "w": "svc.user=_nobody_here\nsvc.disabled=1\n",
            "x": "this line has no equals\n",
        },
    )
    out = output_of(console, "svctl enable w")
    assert out == "svctl: no such user _nobody_here\nsh: exit 1\n", console
    out = output_of(console, "svctl enable x")
    assert out == "svctl: x: a line with no =\nsh: exit 1\n", console
    assert sorted(files_of(disk)) == ["a"]


def test_restart_of_a_disabled_service_started_by_hand_starts_it_again(shell):
    console = session(
        shell,
        # No log: there is no logd here, which svcd would say.
        {"b": spinner(disabled=True) + "log.disabled=1\n"},
        "svctl start b\nsvctl restart b\necho $?\nsvctl check b\n",
        programs=(SVCASK,),
    )
    # svcd says the start it does when the stop has ended, and nothing more.
    said = output_of(console, "svctl restart b")
    assert re.fullmatch(r"svcd: started b, process \d+\n", said), console
    assert output_of(console, "echo $?") == "0\n", console
    assert output_of(console, "svctl check b") == "b(ok)\n", console
    assert console.count("svcd: started b, process") == 2, console


def test_a_reread_mid_restart_still_starts_it_again(shell):
    # t ignores SIGTERM, so the restart's stop lasts the grace; a disable
    # (and its reread) inside that window must not cancel the start again.
    # `svctl disable` costs about the grace (a program started from the
    # disk, a file written, a reread), so a status asked after it would be
    # too late to show t still stopping. What shows the reread was inside
    # the window is the order: the start again is said after the prompt
    # that follows the disable, which comes once svctl has exited.
    console = session(
        shell,
        {"t": ignoring_term()},
        "svcask 3 t\nsvctl disable t\nsleep 4000000\nsvcask 0 text\n",
        programs=(SVCASK, SVCTERM),
    )
    assert output_of(console, "svcask 3 t") == "svcask reply=0\n", console
    asked = console.index("$ svctl disable t\n") + len("$ svctl disable t\n")
    prompt = console.index("$ ", asked)
    starts = [m.start() for m in re.finditer("svcd: started t, process", console)]
    assert len(starts) == 2, console
    assert starts[1] > prompt, console
    # Started again, and not enabled: running, which svctl calls rogue.
    status = output_of(console, "svcask 0 text")
    assert re.search(r"^t running off [1-9]\d* 0 signal=9$", status, re.M), console


def test_a_disabled_service_started_by_hand_that_faults_is_started_again(shell):
    # Only a stop asked for is the admin's word that it should not come
    # back: an end nobody asked for follows the usual rules, RETRIES of
    # them. Once svcd gives up it is failed, and still off: its file says so.
    console = session(
        shell,
        {"c": "svc.cmd=/bin/crash\nsvc.user=_dhcp\nsvc.disabled=1\n"},
        "svctl start c\nsleep 8000000\nsvcask 0 text\nsvctl ls failed\n"
        "svctl ls off\nsvctl ls on\n",
        programs=(SVCASK, CRASH),
    )
    assert console.count("svcd: started c, process") == 4, console
    assert console.count("ended too often, giving up on it") == 1, console
    status = output_of(console, "svcask 0 text")
    assert re.search(r"^c failed off - 3 fault=\d+$", status, re.M), console
    assert output_of(console, "svctl ls failed") == "c\n", console
    assert output_of(console, "svctl ls off") == "c\n", console
    assert output_of(console, "svctl ls on") == "", console


def test_a_disabled_service_that_cannot_start_is_failed_and_off(shell):
    # Its state is how the process fared, not what its file says, so a start
    # that fails does not make a disabled service enabled.
    console = session(
        shell,
        {"d": "svc.cmd=no-such-program\nsvc.user=_dhcp\nsvc.disabled=1\n"},
        "svctl start d\nsvctl ls failed\nsvctl ls off\nsvctl ls on\n",
    )
    assert "svcd: d: cannot start" in console, console
    assert output_of(console, "svctl ls failed") == "d\n", console
    assert output_of(console, "svctl ls off") == "d\n", console
    assert output_of(console, "svctl ls on") == "", console


def test_a_start_that_fails_says_so_and_exits_1(shell):
    console = session(
        shell,
        {"d": "svc.cmd=no-such-program\nsvc.user=_dhcp\nsvc.disabled=1\n"},
        "svctl start d\necho $?\nsvctl check d\n",
    )
    assert "svcd: d: cannot start" in console, console
    assert output_of(console, "svctl check d").startswith("d(failed)\n"), console
    assert output_of(console, "echo $?") == "1\n", console
    # svcd's reply is the spawn's error, so that svctl says why. A missing
    # program is E_NOENT to the spawn, which svcd also answers for a name
    # that is no service: the two must not read alike.
    said = "svctl: d did not start: no such file or directory\n"
    assert said in output_of(console, "svctl start d"), console


def test_start_of_a_stopping_service_says_so_and_exits_1(shell):
    # `svcask 2` stops it and returns at once, SIGTERM ignored, so the
    # service is stopping for the grace, which a start must not be taken
    # for success on: it would end stopped all the same.
    console = session(
        shell,
        {"t": ignoring_term()},
        "svcask 2 t\nsvctl start t\necho $?\nsleep 4000000\nsvcask 0 text\n",
        programs=(SVCASK, SVCTERM),
    )
    assert output_of(console, "svctl start t") == (
        "svctl: t is stopping\nsh: exit 1\n"
    ), console
    assert output_of(console, "echo $?") == "1\n", console
    assert "t stopped on - 0 signal=9" in output_of(console, "svcask 0 text"), console
    assert console.count("svcd: started t, process") == 1, console


def test_set_refuses_a_cmd_that_names_no_program(shell):
    # svcd leaves such a file out, so svctl must not write it: one
    # predicate, trystd::service's, for what a file says.
    console, disk = boot(
        shell,
        {"a": spinner()},
        "svctl set a svc.cmd ''\necho $?\nsvctl set a svc.cmd '  '\necho $?\n"
        "svcask 0 text\n",
        programs=(SVCASK,),
    )
    assert console.count("$ echo $?\n1\n") == 2, console
    said = "svctl: a: svc.cmd names no program\nsh: exit 1\n"
    assert output_of(console, "svctl set a svc.cmd ''") == said, console
    assert files_of(disk) == {"a": (spinner(), 0, DHCP_GID, FILE_MODE)}, console
    status = output_of(console, "svcask 0 text")
    assert re.search(r"^a running on [1-9]\d* 0 -$", status, re.M), console


def test_the_longest_name_can_be_edited(shell):
    # A temporary file with the service's name in it would be 5 code points
    # past the limit for a name of 60, which `valid_name` allows.
    name = "n" * 60
    console, disk = boot(
        shell,
        {name: spinner(disabled=True)},
        f"svctl enable {name}\necho $?\nsvctl disable {name}\necho $?\n"
        f"svctl set {name} K V\necho $?\n",
    )
    assert console.count("$ echo $?\n0\n") == 3, console
    text, uid, gid, mode = files_of(disk)[name]
    assert text == spinner() + "svc.disabled=1\nK=V\n", text
    assert (uid, gid, mode) == (0, DHCP_GID, FILE_MODE)


def test_a_leftover_temporary_file_does_not_touch_an_edit(shell):
    # A temporary name shared by every svctl lets one root's edit clobber
    # another's, so each run writes to a name of its own (its process
    # number) and neither takes nor removes one it did not make. 9999 is
    # past the table's 243 slots, so no run is that process; the old fixed
    # name stands for a file left by an earlier svctl.
    other = {
        ".svctl.9999": "svc.cmd=leftover\nsvc.user=_dhcp\n",
        ".svctl.new": "svc.cmd=older\nsvc.user=_dhcp\n",
    }
    console, disk = boot(
        shell,
        {"a": spinner(), **other},
        "svctl set a K V\necho $?\nsvctl disable a\necho $?\n",
    )
    assert console.count("$ echo $?\n0\n") == 2, console
    files = files_of(disk)
    # The precondition: both leftovers were on the disk, and are still.
    for name, text in other.items():
        assert files[name][0] == text, files
    assert files["a"][0] == spinner() + "K=V\nsvc.disabled=1\n", files
    assert set(files) == {"a", *other}, files
