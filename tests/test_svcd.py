"""svcd (sbin/svcd/main.tst): the services of /etc/svc.d, each started as its
own user with its own environment, a bad entry left out, a faulting one
started again until svcd gives up; and init ending svcd with its process
group, so that no service outlives it (tryst/init)."""

import re
import shutil

import pytest

from tests.kernel import (
    ROOT,
    assemble_file,
    bin_disk,
    enabled_services,
    run_image,
)
from tools.fs import Filesystem, service_settings

SVCWHO = ROOT / "tests" / "svcwho.tst"
SVCPARSE = ROOT / "tests" / "svcparse.tst"
CRASH = ROOT / "tests" / "crash.s"
DHCP, HTTPD = 80, 81  # the repository's service users (etc/passwd)


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def boot(shell, services, typed="sleep 6000000\nexit\n", change=None, **kwargs):
    """shell.s on a disk whose /etc/init starts svcd alone, with these
    services; change, if given, is called with the disk's Filesystem
    before it boots."""
    disk = bin_disk(
        etc_init="/sbin/svcd\n",
        programs=(SVCWHO, CRASH),
        services=services,
        **kwargs,
    )
    if change:
        made = Filesystem.load(disk[0])
        change(made)
        made.save(disk[0])
    result = run_image(shell, input=typed, disk=disk, max_steps=60_000_000)
    assert result.exit_code == 0, result.console
    return result.console


def who(console: str, label: str) -> list[str]:
    """What each svcwho LABEL said, its fields after the label."""
    return re.findall(rf"svcwho {label} ([^\n]*)", console)


def nouser(fs: Filesystem) -> None:
    fs.write("etc/svc.d/nouser", "svc.cmd=/bin/svcwho nouser\n")
    fs.chmod("etc/svc.d/nouser", 0o640)


def test_a_service_user_and_its_groups_as_the_files_say(shell):
    # svcd reads /etc/passwd and /etc/group once and looks each service's
    # user up in what it read: the first line of a name, as user_by_name
    # finds it, and the groups that list it, in order, as groups_of gives
    # them, its own first.
    console = boot(
        shell,
        {"alpha": "svc.cmd=/bin/svcwho alpha\nsvc.user=_httpd\n"},
        passwd="_httpd:x:99:99::/var/empty:/sbin/nologin\n",
        group="web:x:90:_httpd\nnot:x:92:_dhcp\nlogs:x:91:ada,_httpd\n",
    )
    said = who(console, "alpha")
    assert len(said) == 1, console  # precondition: it started
    assert said[0].startswith(
        f"uid={HTTPD},{HTTPD},{HTTPD} gid={HTTPD},{HTTPD},{HTTPD} groups={HTTPD},90,91 "
    ), console


def test_a_service_runs_as_its_own_user_with_its_own_environment(shell):
    console = boot(
        shell,
        {
            "alpha": "svc.cmd=/bin/svcwho alpha\nsvc.user=_httpd\nCOLOUR=blue\n",
            # A bare command is looked for in /sbin, then /bin; a key of
            # svcd's it does not know is said and left out.
            "beta": "# the second\n\nsvc.cmd=svcwho beta\nsvc.user=_dhcp\n"
            "TASTE=salty\nsvc.colour=red\n",
            "dhcp": "svc.cmd=/bin/svcwho dhcp\n",  # _dhcp, by its name
        },
        # There is no _nouser, so the disk tool has no group to put it in:
        # root's, mode 640, so that it passes the checks made before its
        # user is looked up.
        change=nouser,
    )
    base = "PATH=/bin:/sbin;HOME=/var/empty"
    httpd = f"uid={HTTPD},{HTTPD},{HTTPD} gid={HTTPD},{HTTPD},{HTTPD} groups={HTTPD}"
    dhcp = f"uid={DHCP},{DHCP},{DHCP} gid={DHCP},{DHCP},{DHCP} groups={DHCP}"
    # All three ids its user's, so becoming root again is refused, and only
    # its own keys besides PATH and HOME: not another service's, nor svc. ones.
    assert who(console, "alpha") == [f"{httpd} root=refused env={base};COLOUR=blue"]
    assert who(console, "beta") == [f"{dhcp} root=refused env={base};TASTE=salty"]
    assert who(console, "dhcp") == [f"{dhcp} root=refused env={base}"]
    assert "svcd: /etc/svc.d/beta: svc.colour: not svcd's, left out" in console
    assert "svcd: /etc/svc.d/nouser: no such user" in console
    assert who(console, "nouser") == []
    # A service that exits is done: started once.
    assert console.count("svcd: started dhcp, process ") == 1


@pytest.mark.parametrize(
    "change",
    [
        lambda fs: fs.chmod("etc/svc.d/bad", 0o644),  # others may read it
        lambda fs: fs.chmod("etc/svc.d/bad", 0o660),  # its group may write it
        lambda fs: fs.chown("etc/svc.d/bad", 0, DHCP),  # another's group
        lambda fs: fs.chown("etc/svc.d/bad", HTTPD, HTTPD),  # not root's
    ],
    ids=["others-read", "group-write", "group", "owner"],
)
def test_an_entry_others_could_change_or_read_is_left_out(shell, change):
    services = {
        # svc.secret: nothing of a file left out is said on the console.
        "bad": "svc.cmd=/bin/svcwho bad\nsvc.user=_httpd\nsvc.secret=hunter2\n",
        "good": "svc.cmd=/bin/svcwho good\nsvc.user=_httpd\n",
    }
    console = boot(shell, services, change=change)
    assert (
        "svcd: /etc/svc.d/bad: not root's, in the service user's group, "
        "with mode 640 or less" in console
    ), console
    assert who(console, "bad") == []
    assert "hunter2" not in console and "svc.secret" not in console
    assert len(who(console, "good")) == 1  # the others still start


def test_a_faulting_service_is_started_again_until_svcd_gives_up(shell):
    console = boot(shell, {"dhcp": "svc.cmd=/bin/crash\n"})
    assert console.count(" faulted") == 4  # the first start and three more
    assert console.count("svcd: dhcp ended, starting it again\n") == 3
    assert console.count("svcd: dhcp ended too often, giving up on it\n") == 1


def test_svc_disabled_is_0_or_1(shell):
    services = {
        "on": "svc.cmd=/bin/svcwho on\nsvc.user=_dhcp\nsvc.disabled=0\n",
        "yes": "svc.cmd=/bin/svcwho yes\nsvc.user=_dhcp\nsvc.disabled=yes\n",
    }
    console = boot(shell, services)
    assert len(who(console, "on")) == 1, console
    assert "svcd: /etc/svc.d/yes: svc.disabled is neither 0 nor 1" in console
    assert who(console, "yes") == []


def test_services_start_in_after_order_and_a_disabled_one_not_at_all(shell):
    services = {
        "a": "svc.cmd=/bin/svcwho a\nsvc.user=_dhcp\nsvc.after=c b\n",
        "b": "svc.cmd=/bin/svcwho b\nsvc.user=_dhcp\n",
        "c": "svc.cmd=/bin/svcwho c\nsvc.user=_dhcp\nsvc.disabled=1\n",
        "x": "svc.cmd=/bin/svcwho x\nsvc.user=_dhcp\nsvc.after=y\n",
        "y": "svc.cmd=/bin/svcwho y\nsvc.user=_dhcp\nsvc.after=x\n",
    }
    console = boot(shell, services)
    started = re.findall(r"svcd: started (\w+), process", console)
    assert started == ["b", "a"], console  # a after b; c only orders
    assert "svcd: x: svc.after makes a cycle, not started" in console
    assert "svcd: y: svc.after makes a cycle, not started" in console


def spins(console: str) -> list[list[str]]:
    """For each listing ps gave, the users of the spin processes in it."""
    found = []
    for listing in console.split("  PID  PPID USER")[1:]:
        rows = re.findall(r"^ +\d+ +[-\d]+ +(\S+) .* (\S+)$", listing, re.MULTILINE)
        found.append([user for user, name in rows if name == "spin"])
    return found


def test_init_ends_svcd_with_its_services(shell):
    # Killed from the shell, svcd is started again by init, which ends its
    # group first: one spin, not two. At the shell's exit the same goes,
    # and the machine powers off cleanly.
    typed = "sleep 4000000\nps\nkill 4\nsleep 6000000\nps\nexit\n"
    console = boot(shell, {"dhcp": "svc.cmd=spin\n"}, typed=typed)
    assert "init: started /sbin/svcd, process 4" in console
    assert "init: /sbin/svcd ended, starting it again" in console
    assert console.count("svcd: started dhcp, process ") == 2
    assert spins(console) == [["_dhcp"], ["_dhcp"]], console
    lines = console.splitlines()
    assert lines[-1].startswith("trylobite: all processes exited")
    assert lines[-2] == "trylobite: process 0 exited with code 0"


def test_the_repository_services_are_on_the_disk_as_svcd_takes_them(tmp_path):
    from tools.fs import L, enable_text, main

    # What make does: the three ship in /usr/share/svc, each off, and the
    # build enables the Makefile's ENABLED ones in /etc/svc.d.
    enabled = enabled_services()
    assert enabled == ["dhcp", "sshd"]
    image = tmp_path / "disk.img"
    shutil.copy(bin_disk(users=True)[0], image)
    share = ROOT / "usr" / "share" / "svc"
    assert main(["services", str(image), str(share), *enabled]) == 0
    made = Filesystem.load(image)
    shipped = dict(made.listdir("usr/share/svc"))
    assert sorted(shipped) == ["dhcp", "httpd", "sshd"]
    for name, node in shipped.items():
        text = made.read(f"usr/share/svc/{name}")
        assert "svc.disabled=1\n" in text.splitlines(keepends=True), name
        assert (node.uid, node.gid, node.mode & 0o7777) == (0, 0, 0o644), name
    on = dict(made.listdir("etc/svc.d"))
    assert sorted(on) == ["dhcp", "sshd"]
    assert {n: node.gid for n, node in on.items()} == {"dhcp": DHCP, "sshd": 0}
    for name, node in on.items():
        assert (node.uid, node.mode & 0o7777) == (L["ROOT_UID"], 0o640), name
        text = made.read(f"etc/svc.d/{name}")
        assert "svc.disabled" not in text, name
        assert text == enable_text(made.read(f"usr/share/svc/{name}")), name


def test_enable_text_drops_the_disabled_lines_and_nothing_else():
    from tools.fs import enable_text

    text = "# off\nsvc.disabled=1\nsvc.cmd=x\n  svc.disabled=1\nsvc.disabled=0\n"
    assert enable_text(text) == "# off\nsvc.cmd=x\n  svc.disabled=1\n"
    assert enable_text("a\nsvc.disabled=1") == "a\n"
    assert enable_text("svc.cmd=x\r\n") == "svc.cmd=x\r\n"


def test_the_disk_tool_finds_the_service_user_as_trystd_does():
    # A line whose ids do not read as a u32 is no user (trystd::users), so
    # the next one with the name is; lines end at \n, a \r before it
    # dropped, and \v splits nothing.
    from tools.fs import put_services

    passwd = (
        "# users\nzed:x:1:1:\v_web:x:5:5:/:/x\n_web:x: 7:7:a:/:/x\n"
        "_web:x:8:-8:b:/:/x\r\n_web:x:9:+34:c:/:/x\r\n"
    )
    made = Filesystem.new(8)
    made.mkdir("etc")
    made.write("etc/passwd", passwd)
    put_services(made, {"web": "svc.user=_web\r\n", "zed": "svc.user=zed\n"})
    groups = {n: node.gid for n, node in made.listdir("etc/svc.d")}
    assert groups == {"web": 34, "zed": 1}


def test_trystd_and_the_disk_tool_read_a_service_file_alike(shell):
    # svcd and svctl read a file with trystd::service, the disk tool with
    # tools/fs.py: they must agree on the user and on svc.disabled, and
    # trystd refuses what svcd said it refused.
    files = {
        "t0": "svc.cmd=dhcp -d\n",
        "t1": "# c\n\nsvc.user=root\nsvc.disabled=1\n",
        "t2": "svc.disabled=2\n",
        "t3": "novalue\n",
        "t4": "KEY=a=b\n",
        "t5": "=x\n",
        # The last of a repeated key wins, on both readers.
        "t6": "svc.user=root\nsvc.user=_dhcp\n",
        "t7": "svc.disabled=1\nsvc.disabled=0\n",
        "t8": "log.size=9\nlog.size=8\nlog.keep=x\nlog.age=0\n"
        "log.console=1\nlog.disabled=1\n",
        "t9": "log.console=2\n",
        "u0": "log.disabled=\n",
        # A return before a newline is not part of the line.
        "u1": "svc.user=root\r\n\r\nKEY=1\r\n",
    }
    disk = bin_disk(etc_init="\n", programs=(SVCPARSE,), **files)
    typed = "".join(f"svcparse /{n}\n" for n in files) + "exit\n"
    result = run_image(shell, input=typed, disk=disk, max_steps=60_000_000)
    assert result.exit_code == 0, result.console
    said = re.findall(r"^svcparse ((?:user|error)=[^\n]*)", result.console, re.M)
    errors = {
        "t2": "svc.disabled is neither 0 nor 1",
        "t3": "a line with no =",
        "t5": "a line with no key",
        "t9": "log.console is neither 0 nor 1",
        "u0": "log.disabled is neither 0 nor 1",
    }
    # Every file was read: a missing line would let the loop below pass
    # on fewer than it should.
    assert len(said) == len(files), result.console
    for (name, text), line in zip(files.items(), said, strict=True):
        if name in errors:
            assert line == f"error={errors[name]}", result.console
            continue
        user, disabled = service_settings(text)
        own = {
            "t4": " own=KEY:a=b",
            "u1": " own=KEY:1",
            "t8": " log=size:8 log=keep:x log=age:0 log=console:1 log=disabled:1",
        }.get(name, "")
        assert line == f"user={user or '-'} disabled={int(disabled)}{own}", (
            result.console
        )
    assert said[6] == "user=_dhcp disabled=0", result.console
    assert said[7] == "user=- disabled=0", result.console


def test_a_file_that_is_no_service_name_is_said_and_left_out(shell):
    # A leading dot is how a writer's half-made .svctl.<pid> stays out of
    # the list; service::valid_name decides, so svcd and svctl agree.
    def hidden(fs: Filesystem) -> None:
        fs.write("etc/svc.d/.half", "svc.cmd=/bin/svcwho half\nsvc.user=_dhcp\n")
        fs.chmod("etc/svc.d/.half", 0o640)
        fs.chown("etc/svc.d/.half", 0, DHCP)

    console = boot(
        shell,
        {"good": "svc.cmd=/bin/svcwho good\nsvc.user=_dhcp\n"},
        change=hidden,
    )
    assert len(who(console, "good")) == 1, console  # precondition: svcd ran
    assert who(console, "half") == [], console
    assert "svcd: /etc/svc.d/.half: not a name for a service, left out" in console


def test_a_reread_does_not_pay_for_comments_many_times_over(shell):
    # A service file is mostly comments (usr/share/svc/httpd is 1,467
    # trytes, 1,400 of them comments), and svcd answers no one while it
    # reads them: a tryte of comment is to cost a few steps, not a hundred.
    # The ticks are svcd's own, from ps, over one svctl enable's reread.
    def reread(comment: int) -> int:
        text = "# " + "c" * comment + "\nsvc.cmd=spin\nsvc.user=_dhcp\nsvc.disabled=1\n"
        disk = bin_disk(
            etc_init="/sbin/svcd\n", services={n: text for n in ("a", "b", "c")}
        )
        typed = "sleep 6000000\nps\nsvctl disable a\nps\nexit\n"
        run = run_image(shell, input=typed, disk=disk, max_steps=80_000_000)
        assert run.exit_code == 0, run.console
        ticks = [int(t) for t in re.findall(r" (\d+) svcd\n", run.console)]
        assert len(ticks) == 2, run.console
        return ticks[1] - ticks[0]

    more = 1800
    each = (reread(more) - reread(0)) / (3 * more)
    print("steps a tryte", each)
    assert each < 40, f"{each:.0f} steps for each tryte of comment"


def test_svcd_says_a_service_has_no_log_when_its_environment_is_too_big_too(shell):
    big = "svc.cmd=/bin/echo x\nsvc.user=_dhcp\n" + "".join(
        f"K{i}={'x' * 2000}\n" for i in range(31)
    )
    disk = bin_disk(blocks=300, etc_init="/sbin/svcd\n", services={"big": big})
    run = run_image(
        shell, input="sleep 150000000\nexit\n", disk=disk, max_steps=400_000_000
    )
    assert "svcd: big: its environment is too big\n" in run.console, run.console
    assert "svcd: big: no log, its output is on the console: " in run.console
