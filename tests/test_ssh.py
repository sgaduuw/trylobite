"""bin/ssh, bin/sshd and bin/ssh-keygen (lib/rust/tryssh): a key made,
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


SSHD = "pipe\nnet\nip\n/bin/sshd -n 1\n"


def test_ssh_runs_a_command_with_an_authorized_key(shell):
    out = session(
        shell,
        "ssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "ssh 10.0.0.2 'echo hi | upper; exit 3'\n"
        "cat /.ssh/known_hosts\n",
        SSHD,
    )
    print(out)
    assert 0
