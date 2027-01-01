"""Review tests for svcd (sbin/svcd/main.tst): a service user must not be able
to signal svcd, and svcd must put its own ids back after each start."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

SVCKILL = ROOT / "tests" / "svckill.tst"
SVCPARENT = ROOT / "tests" / "svcparent.tst"
SVCWHO = ROOT / "tests" / "svcwho.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def boot(shell, services, typed="sleep 6000000\nexit\n"):
    disk = bin_disk(
        etc_init="/sbin/svcd\n",
        programs=(SVCKILL, SVCPARENT, SVCWHO),
        services=services,
    )
    result = run_image(shell, input=typed, disk=disk, max_steps=60_000_000)
    assert result.exit_code == 0, result.console
    return result.console


def test_a_service_cannot_kill_svcd(shell):
    # a (svckill) runs as _dhcp and keeps trying to SIGKILL its parent, svcd,
    # from its first instruction; svcd then starts b and c, as _dhcp too. A
    # user signals only its own processes (docs/kernel.md, Users), and svcd
    # is root's, so it must stay up and start both. c lives on, so that
    # svckill sees svcd is past those starts and stops trying: only for
    # svcparent's sleep of 2,000,000 ticks, against a look every 64 tries
    # (tests/svckill.tst, TRIES), so the margin rests on that sleep.
    console = boot(
        shell,
        {
            "a": "svc.cmd=/bin/svckill\nsvc.user=_dhcp\n",
            "b": "svc.cmd=/bin/svcwho b\nsvc.user=_dhcp\n",
            "c": "svc.cmd=/bin/svcparent\nsvc.user=_dhcp\n",
        },
    )
    assert "svckill running" in console, console  # precondition: it tried
    assert "svckill killed" not in console, console
    assert "svckill refused" in console, console  # and kept on through the starts
    assert "init: /sbin/svcd ended" not in console, console
    assert len(re.findall(r"svcwho b ", console)) == 1, console
    said = re.findall(r"svcparent (uid=\S+ gid=\S+ groups=\d+)", console)
    assert said == ["uid=0,0,0 gid=0,0,0 groups=0"], console


def test_svcd_has_its_own_ids_back_after_starting_a_service(shell):
    console = boot(shell, {"p": "svc.cmd=/bin/svcparent\nsvc.user=_httpd\n"})
    said = re.findall(r"svcparent (uid=\S+ gid=\S+ groups=\d+)", console)
    assert len(said) == 1, console  # precondition: it ran and said once
    assert said == ["uid=0,0,0 gid=0,0,0 groups=0"], console
