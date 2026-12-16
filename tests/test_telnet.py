"""sbin/telnetd gives a TCP connection a login and then a shell, and
bin/telnet reaches it: both on one machine, over a loop link, telnetd
started by /etc/init."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, etc_init: str | None = None, **disk) -> str:
    """What the shell said to typed, the kernel's messages left out."""
    result = run_image(
        shell,
        input=typed,
        disk=bin_disk(etc_init=etc_init, **disk),
        link="loop",
        ram_pages=729,  # Rust programs beside the shell's
        max_steps=400_000_000,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


TELNETD = "pipe\nnet\nip\n/sbin/telnetd -n 1\n"


USERS = {
    "passwd": "ada:x:1000:100:Ada:/:/bin/sh\n",
    "group": "users:x:100:\n",
    "passwords": {"ada": "secret"},
}


def test_telnet_reaches_a_remote_shell(shell):
    out = session(
        shell,
        "telnet 10.0.0.2 < keys\nps\n",
        TELNETD,
        keys="ada\nsecret\nwhoami\necho hi | upper\n",
        **USERS,
    )
    assert out.startswith(
        "$ telnet 10.0.0.2 < keys\n"
        # login asks, not echoing the password; then the remote shell
        # echoes what it reads, prompts, and says hi.
        "login: ada\nPassword: \n$ whoami\nada\n$ echo hi | upper\nHI\n$ \n"
        "$ ps\n"
    ), out


def test_no_one_without_a_password_logs_in_remotely(shell):
    # Root has none on a new disk; ada gets three tries.
    out = session(
        shell,
        "telnet 10.0.0.2 < keys\n",
        TELNETD,
        keys="root\nada\nwrong\nnobody\nx\n",
        **USERS,
    )
    assert out == (
        "$ telnet 10.0.0.2 < keys\n"
        "login: root\nLogin incorrect\n"
        "login: ada\nPassword: \nLogin incorrect\n"
        "login: nobody\nPassword: \nLogin incorrect\n"
        "$ \n"
    ), out


def test_telnet_talks_to_any_tcp_service(shell):
    # The echo service on port 7 speaks no Telnet: line mode.
    out = session(
        shell,
        "echo hello | telnet 10.0.0.2 7\ntelnet 10.0.0.2 9\n"
        "telnet\ntelnet 10.0.0.2 0\n",
    )
    assert out == (
        "$ echo hello | telnet 10.0.0.2 7\nhello\n"
        "$ telnet 10.0.0.2 9\ntelnet: 10.0.0.2:9: connection refused\nsh: exit 1\n"
        "$ telnet\nusage: telnet HOST [PORT]\nsh: exit 2\n"
        "$ telnet 10.0.0.2 0\nusage: telnet HOST [PORT]\nsh: exit 2\n"
        "$ \n"
    )


def test_telnetd_says_how_to_use_it(shell):
    # A port or a count is 1 to 65,535.
    out = session(shell, "telnetd -x\ntelnetd -p\ntelnetd -p 0\ntelnetd -n 65536\n")
    usage = "usage: telnetd [-p PORT] [-n COUNT]\nsh: exit 2\n"
    assert out == (
        f"$ telnetd -x\n{usage}$ telnetd -p\n{usage}"
        f"$ telnetd -p 0\n{usage}$ telnetd -n 65536\n{usage}$ \n"
    )
