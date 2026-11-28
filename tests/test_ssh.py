"""bin/ssh, sbin/sshd and bin/ssh-keygen (lib/rust/tryssh): a key made,
authorized, and used to reach a shell and run commands, both ends on one
machine over a loop link, sshd started by /etc/init."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, etc_init: str | None = None, blocks: int = 120) -> str:
    """What the shell said to typed, the kernel's messages left out."""
    result = run_image(
        shell,
        input=typed,
        disk=bin_disk(blocks, etc_init=etc_init),
        link="loop",
        ram_pages=2187,  # three Rust programs with big stacks beside the shell's
        max_steps=3_000_000_000,
    )
    assert result.exit_code == 0, result.console
    print(result.console)
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def sshd(connections: int) -> str:
    """An /etc/init with sshd serving that many connections and then
    stopping, so that the machine can power off."""
    return f"pipe\nnet\nip\n/sbin/sshd -n {connections}\n"


def test_ssh_runs_a_command_with_an_authorized_key(shell):
    out = session(
        shell,
        "ssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "echo some text > f\n"
        "ssh 10.0.0.2 'upper; exit 3' < f\n"
        "ssh 10.0.0.2 echo again < f\n"
        "cat /.ssh/known_hosts\n",
        sshd(2),
    )
    host = re.search(r"sshd: made host key (SHA256:\S+)", out).group(1)
    assert "Your identification has been saved in /.ssh/id_ed25519\n" in out
    assert out.count("Permanently added '10.0.0.2' (ED25519)") == 1
    assert f"Its key fingerprint is {host}." in out
    assert "SOME TEXT\nsh: exit 3\n" in out
    assert "$ ssh 10.0.0.2 echo again < f\nagain\n$ " in out
    known = r"\$ cat /.ssh/known_hosts\n10\.0\.0\.2 ssh-ed25519 AAAA\S+\n"
    assert re.search(known, out)


def test_sshd_refuses_a_key_it_does_not_know(shell):
    out = session(
        shell,
        "ssh-keygen -C test\nssh-keygen -f other -C other\n"
        "cp other.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "touch e\nssh 10.0.0.2 echo in < e\n"
        "ssh -i other 10.0.0.2 echo in < e\n",
        sshd(2),
    )
    assert "ssh: 10.0.0.2: permission denied\nsh: exit 255\n" in out
    assert out.count("\nin\n") == 1


def test_ssh_gives_a_shell_on_a_terminal(shell):
    out = session(
        shell,
        "ssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "ssh 10.0.0.2\n"
        "echo far away\nexit 4\n",
        sshd(1),
    )
    assert "far away\n" in out
    assert out.endswith("sh: exit 4\n$ \n")
