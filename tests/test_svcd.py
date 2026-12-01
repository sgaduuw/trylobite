"""svcd (sbin/svcd.rs): the services of /etc/svc.d, each started as its
own user with its own environment, a bad entry left out, a faulting one
started again until svcd gives up; and init ending svcd with its process
group, so that no service outlives it (user/init.s)."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, repository_services, run_image
from tools.fs import Filesystem

SVCWHO = ROOT / "tests" / "svcwho.rs"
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
        # There is no _nouser, so it has no group to be put in either.
        change=lambda fs: fs.write("etc/svc.d/nouser", "svc.cmd=/bin/svcwho nouser\n"),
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
        "bad": "svc.cmd=/bin/svcwho bad\nsvc.user=_httpd\n",
        "good": "svc.cmd=/bin/svcwho good\nsvc.user=_httpd\n",
    }
    console = boot(shell, services, change=change)
    assert (
        "svcd: /etc/svc.d/bad: not root's, in the service user's group, "
        "with mode 640 or less" in console
    ), console
    assert who(console, "bad") == []
    assert len(who(console, "good")) == 1  # the others still start


def test_a_faulting_service_is_started_again_until_svcd_gives_up(shell):
    console = boot(shell, {"dhcp": "svc.cmd=/bin/crash\n"})
    assert console.count(" faulted") == 4  # the first start and three more
    assert console.count("svcd: dhcp ended, starting it again\n") == 3
    assert console.count("svcd: dhcp ended too often, giving up on it\n") == 1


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


def test_the_repository_services_are_on_the_disk_as_svcd_takes_them():
    from tools.fs import L

    disk = bin_disk(services=repository_services())
    made = Filesystem.load(disk[0])
    groups = {n: node.gid for n, node in made.listdir("etc/svc.d")}
    assert groups == {"dhcp": DHCP, "httpd": HTTPD, "sshd": 0, "telnetd": 0}
    for name, node in made.listdir("etc/svc.d"):
        assert (node.uid, node.mode & 0o7777) == (L["ROOT_UID"], 0o640), name
