"""svcd's logs (sbin/svcd/log.tst, #333): what a service writes goes to
/var/log/<service>/current, as its file's `log.` keys say, and to the
console where there is no log. The files are read from the disk once the
machine has stopped."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_logd import LINE, NOON
from tools.fs import Filesystem, L

SVCSAY = ROOT / "tests" / "svcsay.tst"
SVCSET = ROOT / "tests" / "svcset.tst"
LOGD = "device log /sbin/logd\n"
SVCD = "/sbin/svcd\n"
# Idle time for the services to end and logd's writer to be done.
SETTLE = "sleep 5000000\n"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def boot(shell, services: dict[str, str], init=LOGD + SVCD, typed=""):
    """The console after the boot, without the kernel's lines, and the disk.
    Each service is its words for svcsay, then lines of its file."""
    made = {}
    for name, text in services.items():
        words, _, rest = text.partition("\n")
        cmd = words if words == "svcset" else f"svcsay {words}"
        made[name] = f"svc.cmd=/bin/{cmd}\nsvc.user=_httpd\n{rest}"
    disk = bin_disk(etc_init=init, programs=(SVCSAY, SVCSET), services=made)
    result = run_image(
        shell,
        input=SETTLE + typed + "exit\n",
        disk=disk,
        clock=NOON,
        max_steps=200_000_000,
    )
    assert result.exit_code == 0, result.console
    fs = Filesystem.load(disk[0])
    fs.check()
    return re.sub(r"trylobite: [^\n]*\n", "", result.console), fs


def logs(fs) -> list[str]:
    try:
        return sorted(n for n, _ in fs.listdir("var/log") if n != "logd")
    except Exception:  # no directory: no log at all
        return []


def log(fs, name: str, file: str = "current") -> list[tuple[str, str]]:
    """The process and the text of each line."""
    found = [LINE.fullmatch(t) for t in fs.read(f"var/log/{name}/{file}").splitlines()]
    assert all(found), fs.read(f"var/log/{name}/{file}")
    return [(m[2], m[4]) for m in found]


def texts(fs, name: str, file: str = "current") -> list[str]:
    return [text for _, text in log(fs, name, file)]


def started(console: str, name: str) -> list[str]:
    """The process numbers svcd says it started `name` as."""
    return re.findall(rf"svcd: started {name}, process (\d+)", console)


def test_both_outputs_go_to_the_log_and_nothing_else_does(shell):
    console, fs = boot(
        shell,
        {
            "alpha": "out:first err:second fds env\nCOLOUR=blue\nlog.keep=2\n",
            "beta": "err:other",
        },
    )
    [alpha], [beta] = started(console, "alpha"), started(console, "beta")
    assert log(fs, "alpha") == [
        (alpha, "first"),
        (alpha, "second"),
        # Its log as 1 and 2 and no more: svcd's own descriptors for it,
        # and for the console, are kept from it.
        (alpha, "fds 1 2"),
        (alpha, "env PATH=/bin:/sbin HOME=/var/empty COLOUR=blue"),
    ]
    assert log(fs, "beta") == [(beta, "other")]
    # What svcd says after a start is on the console still, and in no log.
    assert "first" not in console and "other" not in console, console
    assert logs(fs) == ["alpha", "beta"]


def test_the_rules_and_the_console_copy(shell):
    console, fs = boot(
        shell,
        {
            # 100 lines of 47 or so with the stamp: over 1 KiB four times.
            "small": "many:100\nlog.size=1\nlog.keep=2\n",
            "loud": "out:seen err:twice\nlog.console=1\n",
            "quiet": "err:hidden\nlog.console=0\n",
        },
    )
    assert sorted(n for n, _ in fs.listdir("var/log/small")) == ["1", "2", "current"]
    assert texts(fs, "small")[-1].startswith("line 100.")
    # Exactly as written on the console, stamped in the file.
    said = console.splitlines()
    assert "seen" in said and "twice" in said, console
    assert texts(fs, "loud") == ["seen", "twice"]
    assert texts(fs, "quiet") == ["hidden"] and "hidden" not in console


def test_no_log_is_the_console(shell):
    console, fs = boot(
        shell,
        {
            "off": "out:plain\nlog.disabled=1\n",
            "Upper.Case": "err:unnamed",
            "typo": "err:kept\nlog.size=big\nlog.colour=red\n",
            "past": "err:far\nlog.keep=99999999999999999999\n",
            "bad": "err:never\nlog.console=yes\n",
        },
    )
    said = console.splitlines()
    assert "plain" in said and "unnamed" in said, console
    assert logs(fs) == ["past", "typo"]
    assert texts(fs, "typo") == ["kept"] and texts(fs, "past") == ["far"]
    at = "svcd: /etc/svc.d/"
    assert (
        f"{at}Upper.Case: no log can have this name, its output is on the console"
        in said
    )
    assert f"{at}typo: log.size: not a number, the default is used" in said
    assert f"{at}typo: log.colour: not svcd's, left out" in said
    assert f"{at}bad: log.console is neither 0 nor 1" in said
    # A range is logd's to hold.
    assert "logd: past: log.keep is out of range: the default is used" in said
    assert not started(console, "bad") and "off:" not in console


def test_logd_may_come_later(shell):
    console, fs = boot(shell, {"alpha": "err:waited"}, init=SVCD + LOGD)
    assert texts(fs, "alpha") == ["waited"], console
    assert "waited" not in console


def test_without_logd_the_console_after_a_bounded_wait(shell):
    # Two services and a start by hand: one wait in all.
    console, fs = boot(
        shell,
        {"alpha": "err:one", "beta": "err:two"},
        init=SVCD,
        typed="svctl start alpha\nsleep 1000000\n",
    )
    said = console.splitlines()
    assert said.count("one") == 2 and said.count("two") == 1, console
    why = "no log, its output is on the console: no such file or directory"
    assert said.count(f"svcd: alpha: {why}") == 2, console
    assert said.count(f"svcd: beta: {why}") == 1, console
    assert logs(fs) == []


def test_one_log_over_starts(shell):
    console, fs = boot(
        shell,
        {
            "again": "err:up crash",
            "held": "err:held sleep:600000000",
            "gone": "x",
        },
        # `gone` cannot be spawned: svcd's own output must survive that.
        typed=(
            "svctl set gone svc.cmd /bin/nothing\nsvctl reread\nsvctl start gone\n"
            "svctl set held log.console 1\nsvctl reread\nsvctl restart held\n"
            "sleep 4000000\n"
        ),
    )
    ups = started(console, "again")
    assert len(ups) == 4  # the first and RETRIES more
    assert log(fs, "again") == [(pid, "up") for pid in ups]
    first, second = started(console, "held")
    assert log(fs, "held") == [(first, "held"), (second, "held")]
    assert console.splitlines().count("held") == 1, console  # the new rule
    assert "svcd: gone: cannot start: no such file or directory" in console


def test_a_service_cannot_change_its_logs_rules(shell):
    # It holds the descriptor svcd set them on.
    console, fs = boot(shell, {"sly": "svcset\nlog.size=1\nlog.keep=99\n"})
    full = len(fs.listdir("var/log/sly")) - 1
    assert full > 1  # still 1 KiB a file, and all of them kept
    oldest = texts(fs, "sly", str(full))
    assert oldest[:2] == [f"set {L['E_INVAL']}", "a line of the service's, 1"]
    assert texts(fs, "sly")[-1] == "a line of the service's, 100"
    assert "a line of the service's" not in console


def test_a_service_called_logd_does_not_write_logds_own_log(shell):
    console, fs = boot(shell, {"logd": "err:mine"})
    assert started(console, "logd") and "mine" in console.splitlines(), console
    assert "no log can have this name, its output is on the console" in console
    assert fs.lookup("var/log/logd/current") is None


def test_the_wait_is_bounded_and_once(shell):
    # svcd has waited its 2 s and registered by 3 s, and no later start
    # waits: six commands and three starts in less than two waits.
    again = "svctl stop alpha\nsvctl start alpha\n" * 3
    disk = bin_disk(
        etc_init=SVCD,
        programs=(SVCSAY,),
        services={"alpha": "svc.cmd=svcsay sleep:900000000\nsvc.user=_httpd\n"},
    )
    typed = f"sleep 3000000\nsvctl check alpha\ndate\n{again}date\nexit\n"
    result = run_image(shell, input=typed, disk=disk, clock=NOON, max_steps=200_000_000)
    assert "alpha(ok)" in result.console, result.console
    assert len(started(result.console, "alpha")) == 4, result.console
    times = re.findall(r"(\d\d):(\d\d):(\d\d)", result.console)[-2:]
    first, last = (int(h) * 3600 + int(m) * 60 + int(s) for h, m, s in times)
    assert last - first <= 4, result.console
