"""svctl (sbin/svctl.rs) and the `svc` name sbin/svcd.rs serves: what the
services are doing, from svcd, and which exist, from the files."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

SVCASK = ROOT / "tests" / "svcask.rs"
SVCWHO = ROOT / "tests" / "svcwho.rs"
SVCTERM = ROOT / "tests" / "svcterm.rs"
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


def session(
    shell, services, typed, settle=SETTLE, etc_init="/sbin/svcd\n", **kwargs
) -> str:
    """The console of shell.s on a disk whose /etc/init is etc_init, with
    these services and the user ada, after SETTLE and typed."""
    disk = bin_disk(
        etc_init=etc_init,
        services=services,
        passwd=ADA,
        group=USERS_GROUP,
        **kwargs,
    )
    result = run_image(
        shell, input=settle + typed + "exit\n", disk=disk, max_steps=80_000_000
    )
    assert result.exit_code == 0, result.console
    # The kernel's own lines come between a program's and the prompt.
    return re.sub(r"trylobite: [^\n]*\n", "", result.console)


def output_of(console: str, command: str) -> str:
    """What the typed command printed: the text between its echoed line
    and the next prompt."""
    start = console.index(f"$ {command}\n") + len(f"$ {command}\n")
    return console[start : console.index("$ ", start)]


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
    status = "".join(f"{n} failed - 0 -\n" for n in names)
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
        r"a running [1-9]\d* 0 -",
        r"b disabled - 0 -",
        r"crashy failed - 3 fault=\d+",
        r"w done - 0 exit=0",
        r"x failed - 0 -",
        r"y failed - 0 -",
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


def ignoring_term() -> str:
    """A service that ignores SIGTERM, so that only SIGKILL stops it."""
    return "svc.cmd=svcterm -i\nsvc.user=_dhcp\n"


def test_stop_is_not_restarted_and_start_brings_it_back(shell):
    console = session(
        shell,
        {"a": spinner()},
        "svctl stop a\necho $?\nsvctl check a\nsvcask 0 text\n"
        "svctl start a\nsvctl check a\nsvcask 0 text\n",
        programs=(SVCASK,),
    )
    # A stop is silent, waits until the service has ended, and exits 0.
    assert output_of(console, "svctl stop a") == "", console
    assert output_of(console, "echo $?") == "0\n", console
    assert output_of(console, "svctl check a") == "a(failed)\nsh: exit 1\n", console
    # SIGTERM (15) ended it, and svcd did not start it again.
    assert "a stopped - 0 signal=15" in console, console
    assert "starting it again" not in console, console
    # `start` brings it back, as a new process.
    assert "svcd: started a, process" in output_of(console, "svctl start a"), console
    assert console.count("svcd: started a, process") == 2, console
    after = console[console.index("$ svctl start a\n") :]
    assert output_of(after, "svctl check a") == "a(ok)\n", console
    # Running again: no starts again counted, its last end the one before.
    assert re.search(r"a running (?!7 )\d+ 0 signal=15", after), console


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
    assert "t stopped - 0 signal=9" in output_of(console, "svcask 0 text"), console
    assert "starting it again" not in console, console


def test_two_stops_end_it_once(shell):
    # A second stop of a service already stopping changes nothing about
    # that stop. A second timer, or a deadline pushed out by the second
    # call, would put the kill of a service ignoring SIGTERM past the first
    # deadline, and a status asked between the two would still say stopping.
    # The sleeps are in ticks, about the steps of the machine, commands
    # included: the status comes some 3,200,000 after the first stop, past
    # its deadline (3,000,000) and before the second stop's (1,600,000 and
    # a command later, plus 3,000,000).
    console = session(
        shell,
        {"t": ignoring_term()},
        "svcask 2 t\nsleep 1600000\nsvcask 2 t\nsleep 1600000\nsvcask 0 text\n",
        programs=(SVCASK, SVCTERM),
    )
    assert output_of(console, "svcask 2 t") == "svcask reply=0\n", console
    assert "t stopped - 0 signal=9" in output_of(console, "svcask 0 text"), console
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
    assert re.search(r"c failed - 3 fault=\d+", console), console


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
    assert re.search(r"a running [1-9]\d* 0 -", console), console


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
    assert re.search(r"a running [1-9]\d* 0 -", out), console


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
    assert re.search(r"a running [1-9]\d* 0 signal=15\n", status), console
    assert re.search(r"t running [1-9]\d* 0 signal=9\n", status), console
    assert "starting it again" not in console, console
