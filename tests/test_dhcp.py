"""sbin/dhcp takes the machine's address from a DHCP server, through the
IP server's broadcasts. tests/dhcpsd.rs is the server, on the machine
itself over a loop link, so that runs repeat exactly; detrytus' own
server (--net user) answers the same way on a live machine."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_clock import NOW

DHCPSD = ROOT / "tests" / "dhcpsd.rs"
ODD = ROOT / "tests" / "tstdhcp.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, etc_init: str | None = None, **machine) -> str:
    """What the shell said to typed, the kernel's messages left out."""
    result = run_image(
        shell,
        input=typed,
        disk=bin_disk(programs=(DHCPSD, ODD), etc_init=etc_init),
        link="loop",
        ram_pages=729,  # Rust programs beside the shell's
        max_steps=300_000_000,
        **machine,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_dhcp_sets_the_address_the_server_gives(shell):
    out = session(
        shell,
        "dhcpsd 10.0.0.42 | dhcp -n\n"
        "ifconfig\n"
        "dhcpsd 10.0.0.42 | dhcp\n"
        "ifconfig\n"
        "dhcpsd 10.0.0.42 nak | dhcp\n"
        "dhcp\n"
        "dhcp -x\n",
    )
    assert out == (
        "$ dhcpsd 10.0.0.42 | dhcp -n\n"
        "inet 10.0.0.42/24 gateway 10.0.0.1 nameserver 10.0.0.9 lease 7200 s\n"
        # -n sets nothing.
        "$ ifconfig\ninet 10.0.0.2/24 gateway 10.0.0.1 nameserver 10.0.0.3\n"
        "$ dhcpsd 10.0.0.42 | dhcp\n"
        "inet 10.0.0.42/24 gateway 10.0.0.1 nameserver 10.0.0.9 lease 7200 s\n"
        "$ ifconfig\ninet 10.0.0.42/24 gateway 10.0.0.1 nameserver 10.0.0.9\n"
        "$ dhcpsd 10.0.0.42 nak | dhcp\n"
        "dhcp: the DHCP server refused\nsh: exit 1\n"
        "$ dhcp\ndhcp: no DHCP server answered\nsh: exit 1\n"
        "$ dhcp -x\nusage: dhcp [-d] [-n]\nsh: exit 2\n"
        "$ \n"
    )


def test_dhcp_from_etc_init_keeps_the_lease(shell):
    etc_init = "pipe\nnet\nip\n/bin/dhcpsd 10.0.0.42\n/sbin/dhcp -d\n"
    out = session(shell, "sleep 3000000\nifconfig\nps\n", etc_init)
    assert (
        "dhcp: inet 10.0.0.42/24 gateway 10.0.0.1 nameserver 10.0.0.9 lease 7200 s\n"
        in out
    )
    assert "$ ifconfig\ninet 10.0.0.42/24 gateway 10.0.0.1 nameserver 10.0.0.9\n" in out
    assert re.search(r"\d+ +\S+ +dhcp\n", out), out


def answered(shell, *answers: str) -> list[str]:
    """What `dhcp -n` says to each of the answers tstdhcp is to give."""
    typed = [f"tstdhcp {a} | dhcp -n" for a in answers]
    out = session(shell, "\n".join(typed) + "\n")
    return re.sub(r"^\$ .*\n", "\0", out, flags=re.M).split("\0")[1:-1]


# Router, name server and lease, as options: an octet a word.
REST = "3 4 10 0 0 1 6 4 10 0 0 9 51 4 0 0 28 32"


def test_dhcp_reads_an_answers_options_and_no_further(shell):
    plain = "inet 10.0.0.42/24 gateway none nameserver none lease 0 s\n"
    full = "inet 10.0.0.42/22 gateway 10.0.0.1 nameserver 10.0.0.9 lease 7200 s\n"
    mask = "1 4 255 255 252 0"
    cases = {
        f"t {mask} {REST} 255": full,
        # In any order, padded, with no end, and with one it does not know.
        f"0 0 {REST} 0 200 5 1 2 3 4 5 {mask} t": full,
        # Nothing after the end.
        f"t 255 {mask} {REST}": plain,
        # Cut in an option: before its length, and within it.
        "t 3": plain,
        "t 3 4 10 0 0": plain,
        # Too short to be an address, and empty.
        "t 3 3 1 2 3 6 0": plain,
        # The first of several.
        "t 3 8 1 2 3 4 5 6 7 8 6 8 9 9 9 9 8 8 8 8": (
            "inet 10.0.0.42/24 gateway 1.2.3.4 nameserver 9.9.9.9 lease 0 s\n"
        ),
        "t 1 4 0 0 0 0 51 4 255 255 255 255": (
            "inet 10.0.0.42/0 gateway none nameserver none lease 4294967295 s\n"
        ),
    }
    said = answered(shell, *(f"- 10.0.0.42 {options}" for options in cases))
    assert said == list(cases.values())


NOBODY = "dhcp: no DHCP server answered\nsh: exit 1\n"


@pytest.mark.parametrize(
    "answers",
    [
        # To another transaction, to another machine, without the cookie.
        [f"{flag} 10.0.0.42 t {REST}" for flag in "xmc"],
        # A request, one cut short, from another port.
        [f"{flag} 10.0.0.42 t {REST}" for flag in "rsp"],
        # Of no address, and of no type.
        [f"- 0.0.0.0 t {REST}", f"- 10.0.0.42 {REST}"],
    ],
)
def test_dhcp_takes_no_answer_that_is_not_its_own(shell, answers):
    assert answered(shell, *answers) == [NOBODY] * len(answers)


ASKED = re.compile(
    r"asked 300 (\S+) (\d+) 1 1 6 128 0 2 0 0 0 0 1 : (.*) 55 3 1 3 6 255\n"
)


def kept(shell, flags: str, lease: int, ticks: int) -> tuple[list, list, str]:
    """What dhcp -d asks for `ticks` after boot, of a server that gives a
    lease of `lease` s: from where, and with which options; the numbers of
    those messages; and all there is on the console."""
    server = f"tstdhcp v{flags} 10.0.0.42 t 54 4 10 0 0 7 51 4 0 0 0 {lease}"
    etc_init = f"pipe\nnet\nip\n/bin/{server}\n/sbin/dhcp -d\n"
    # In ticks, as dhcp waits: seconds are of a clock of the host's here.
    out = session(shell, f"sleep {ticks}\n", etc_init)
    asked = ASKED.findall(out)
    assert len(asked) == out.count("asked "), out
    return [(a, o) for a, _, o in asked], [int(n) for _, n, _ in asked], out


FIRST = [
    ("0.0.0.0", "53 1 1"),
    ("0.0.0.0", "53 1 3 50 4 10 0 0 42 54 4 10 0 0 7"),
]
RENEWAL = ("10.0.0.42", "53 1 3")


def test_dhcp_asks_as_rfc_2131_says_and_renews_from_its_address(shell):
    # A lease of 30 s: asked again after a minute, the least dhcp waits.
    asked, numbers, out = kept(shell, "", 30, 65_000_000)
    assert asked == [*FIRST, RENEWAL]
    # One number for a DISCOVER and its REQUEST, the next to renew.
    assert numbers == [numbers[0], numbers[0], numbers[0] + 1]
    # The same address again is not worth a line.
    assert out.count("dhcp: inet 10.0.0.42/24 ") == 1, out


@pytest.mark.parametrize("ticks, renewals", [(110_000_000, 0), (125_000_000, 1)])
def test_dhcp_renews_at_half_its_lease(shell, ticks, renewals):
    asked, _, _ = kept(shell, "", 240, ticks)
    assert asked == [*FIRST, *renewals * [RENEWAL]]


def test_dhcp_starts_over_when_it_may_not_renew(shell):
    asked, _, out = kept(shell, "n", 30, 65_000_000)
    assert asked == [
        *FIRST,
        RENEWAL,
        ("0.0.0.0", "53 1 1"),
        ("0.0.0.0", "53 1 3 50 4 10 0 0 43 54 4 10 0 0 7"),
    ]
    # Another address is worth a line.
    assert re.findall(r"dhcp: inet (\S+)", out) == ["10.0.0.42/24", "10.0.0.43/24"]


def test_dhcp_keeps_the_name_server_when_it_is_given_none(shell):
    out = session(shell, "tstdhcp - 10.0.0.42 t | dhcp\nifconfig\n")
    want = "$ ifconfig\ninet 10.0.0.42/24 gateway none nameserver 10.0.0.3\n"
    assert want in out, out


@pytest.mark.parametrize(
    "ticks, lines", [(150_000_000, 0), (180_000_000, 1), (600_000_000, 1)]
)
def test_dhcp_d_says_once_that_nobody_answers(shell, ticks, lines):
    # At the end of the third round: each takes 15 s, a minute apart.
    out = session(shell, f"sleep {ticks}\n", "pipe\nnet\nip\n/sbin/dhcp -d\n")
    assert out.count("dhcp: no DHCP server answered\n") == lines, out


def test_dhcp_waits_twice_as_long_each_time(shell):
    # 1, 2, 4 and 8 s, for four questions.
    out = session(shell, "date +%s\ndhcp\ndate +%s\n", clock=NOW)
    before, after = map(int, re.findall(r"^\d+$", out, re.M))
    assert 15 <= after - before <= 17, out


def test_dhcp_ignores_a_mask_or_lease_of_another_length(shell):
    out = answered(shell, "- 10.0.0.42 t 1 5 255 0 0 0 0 51 5 0 0 0 9 9")
    assert out == ["inet 10.0.0.42/24 gateway none nameserver none lease 0 s\n"]


def test_dhcp_ignores_a_server_of_another_length(shell):
    out = session(shell, "tstdhcp v 10.0.0.42 t 54 5 10 0 0 7 9 | dhcp -n\n")
    asked = [options for _, _, options in ASKED.findall(out)]
    assert asked[1] == "53 1 3 50 4 10 0 0 42 54 4 0 0 0 0", out
