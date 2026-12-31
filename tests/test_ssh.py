"""bin/ssh, sbin/sshd and bin/ssh-keygen (tryst/tryssh): a key made,
authorized, and used to reach a shell and run commands, both ends on one
machine over a loop link, sshd started by /etc/init; users of
/etc/passwd signing in by key or password and running as themselves."""

import base64
import hmac
import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


ADA = "ada:x:1000:100:Ada:/home/ada:/bin/sh\n"
USERS = "users:x:100:\n"
ADA_HOME = "mkdir /home\nmkdir /home/ada\nchown ada /home/ada\n"


def session(
    shell,
    typed: str,
    etc_init: str | None = None,
    blocks: int = 150,
    clock: int | None = None,
    data: dict[str, bytes] | None = None,
    **users,
) -> str:
    """What the shell said to typed, the kernel's messages left out. The
    disk has the repository's /etc/passwd, with sshd's users, and the files
    of data.

    150 blocks, bin_disk's default, whose system image the other tests
    build already. The file server keeps a reserve of min(27, blocks /
    27) free blocks that a write cannot take, and the host key, the keys
    and the home directories a session makes need between 9 and 10 of
    the ordinary ones (main's measurement, 2026-12-02). With svcd and
    nologin in /sbin this disk starts with 38 free, 5 of them the
    reserve, 33 usable; 128 would leave 16 free, 12 usable (measured
    2026-12-02)."""
    users.setdefault("users", True)
    disk = bin_disk(blocks, etc_init=etc_init, **users)
    if data:
        made = Filesystem.load(disk[0])
        for name, octets in data.items():
            made.write_trytes(name, list(octets))
        made.save(disk[0])
    result = run_image(
        shell,
        input=typed,
        disk=disk,
        link="loop",
        ram_pages=2187,  # three big programs beside the shell's
        max_steps=3_000_000_000,
        clock=clock,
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
        "ssh 10.0.0.2 'exit -5' < f\n"
        "cat /.ssh/known_hosts\n",
        sshd(3),
    )
    host = re.search(r"sshd: made host key (SHA256:\S+)", out).group(1)
    assert "Your identification has been saved in /.ssh/id_ed25519\n" in out
    assert out.count("Permanently added '10.0.0.2' (ED25519)") == 1
    assert f"Its key fingerprint is {host}." in out
    assert "SOME TEXT\nsh: exit 3\n" in out
    assert "$ ssh 10.0.0.2 echo again < f\nagain\n$ " in out
    # A negative code crosses as an i32's two's complement and back.
    assert "$ ssh 10.0.0.2 'exit -5' < f\nsh: exit -5\n$ " in out
    known = r"\$ cat /.ssh/known_hosts\n10\.0\.0\.2 ssh-ed25519 AAAA\S+\n"
    assert re.search(known, out)


def test_text_past_ascii_crosses_in_a_command_and_as_data(shell):
    # The Rust ssh ended with a panic on the first of these.
    out = session(
        shell,
        "ssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "echo caf\u00e9 > f\n"
        "ssh 10.0.0.2 'cat; echo th\u00e9' < f\n",
        sshd(1),
    )
    assert "\ncaf\u00e9\nth\u00e9\n$ " in out


def test_a_channel_carries_more_than_its_window(shell):
    # 1,100,000 octets, past the 1 MiB window tryssh gives (channel.tst,
    # WINDOW): ssh goes on sending only as sshd's window adjusts come
    # back. The file takes 56 blocks, so the disk has 250.
    out = session(
        shell,
        "ssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "ssh 10.0.0.2 wc < big\n",
        sshd(1),
        blocks=250,
        big=("x" * 99 + "\n") * 11_000,
    )
    assert "\n11000 11000 1100000\n$ " in out


def test_ssh_and_sshd_on_another_port(shell):
    out = session(
        shell,
        "ssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "touch e\n"
        "ssh -p 0 10.0.0.2 echo no < e\n"
        "ssh -p 65536 10.0.0.2 echo no < e\n"
        "ssh -p 65535x 10.0.0.2 echo no < e\n"
        "ssh -p 2222 10.0.0.2 echo far < e\n"
        "cat /.ssh/known_hosts\n",
        "pipe\nnet\nip\n/sbin/sshd -p 2222 -n 1\n",
    )
    usage = (
        "usage: ssh [-p PORT] [-i IDENTITY] [-l USER] [-T] [USER@]HOST [COMMAND...]\n"
        "sh: exit 255\n"
    )
    assert out.count(usage) == 3
    assert "\nfar\n$ " in out
    assert "$ cat /.ssh/known_hosts\n[10.0.0.2]:2222 ssh-ed25519 AAAA" in out


def test_a_client_that_does_not_sign_in_gives_its_place_back(shell):
    # Four that say nothing hold every connection the port may have
    # (LISTEN_DEFAULT), until SIGN_IN_LIMIT (sbin/sshd/main.tst) is over.
    # The session after them lasts longer than that itself: the limit is
    # for signing in alone. With a clock, real time is a microsecond a tick.
    out = session(
        shell,
        "ssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /.ssh/authorized_keys\nsleep 2000000\n"
        "touch e\n"
        + "sleep 900000000 | nc 10.0.0.2 22 > said &\n"
        * 4
        + "sleep 100000000\n"
        "ssh 10.0.0.2 echo too soon < e\n"
        "sleep 600000000\n"
        "ssh 10.0.0.2 'sleep 700000000; echo still here' < e\n",
        sshd(5),
        clock=0,
    )
    assert out.count("sshd: a client did not sign in in time\n") == 4
    assert "$ ssh 10.0.0.2 echo too soon < e\nssh: 10.0.0.2: timed out\n" in out
    assert "\nstill here\n" in out


def test_idle_ticks_do_not_use_up_the_time_to_sign_in(shell):
    # With no clock given real time is the host's, and idle ticks take none
    # of it: 700,000,000 go by at once, and the client that has said nothing
    # is still connected when nc closes, which sshd says.
    out = session(shell, "sleep 700000000 | nc 10.0.0.2 22 > said\ncat said\n", sshd(1))
    assert "SSH-2.0-" in out
    assert "sshd: key exchange: connection closed\n" in out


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


def test_a_user_signs_in_with_their_password(shell):
    out = session(
        shell,
        ADA_HOME + "sleep 60000000\n"
        "ssh ada@10.0.0.2\nwrong\nsecret\n"
        "id\npwd\necho $USER $HOME $SHELL\nexit 5\n",
        sshd(1),
        passwd=ADA,
        group=USERS,
        passwords={"ada": "secret"},
    )
    assert (
        "ada@10.0.0.2's password: \nPermission denied, please try again.\n"
        "ada@10.0.0.2's password: \n"
    ) in out
    assert "uid=1000(ada) gid=100(users) groups=100(users)\n" in out
    assert "pwd\n/home/ada\n" in out
    assert "ada /home/ada /bin/sh\n" in out
    assert out.endswith("sh: exit 5\n$ \n")


def test_a_user_with_no_password_cannot_sign_in_with_one(shell):
    # passwd -d empties ada's hash, as an account with no password has
    # it. Her old password, an empty one and a guess all fail as a wrong
    # password does; at the console the name alone would be enough.
    out = session(
        shell,
        ADA_HOME + "passwd -d ada\nsleep 60000000\nssh ada@10.0.0.2\nsecret\n\nx\nid\n",
        sshd(1),
        passwd=ADA,
        group=USERS,
        passwords={"ada": "secret"},
    )
    assert "passwd: password changed\n" in out
    # If ada got in, her shell would answer id, not the console's.
    assert "uid=1000" not in out
    assert out.count("Permission denied, please try again.\n") == 3
    assert "ssh: 10.0.0.2: permission denied\nsh: exit 255\n" in out
    assert "$ id\nuid=0(root)" in out


SSHUNIMP = ROOT / "tests" / "sshunimp.tst"


def test_sshd_answers_an_unknown_message_with_its_sequence_number(shell):
    # RFC 4253 11.4: SSH_MSG_UNIMPLEMENTED names the sequence number of
    # the packet it refuses, not its message type (#259). sshunimp signs
    # in with a password, then sends types 199 and 198. Its packets since
    # NEWKEYS, from 0 (strict key exchange restarts the numbers): the
    # service request, the password, then those two, so 2 and 3.
    out = session(
        shell,
        ADA_HOME + "sleep 60000000\nsshunimp ada secret\n",
        sshd(1),
        passwd=ADA,
        group=USERS,
        passwords={"ada": "secret"},
        programs=(SSHUNIMP,),
    )
    assert "type 199 unimplemented 2\ntype 198 unimplemented 3\n" in out, out
    # Then a program, with no channel open: CHANNEL_FAILURE, 100.
    assert "early exec answered 100\n" in out, out


def test_each_user_has_their_own_authorized_keys(shell):
    out = session(
        shell,
        ADA_HOME + "mkdir /home/ada/.ssh\nssh-keygen -C test\n"
        "cp /.ssh/id_ed25519.pub /home/ada/.ssh/authorized_keys\n"
        "sleep 2000000\ntouch e\n"
        "ssh ada@10.0.0.2 'whoami; pwd; touch made; ls -l made' < e\n"
        "ssh 10.0.0.2 echo root < e\n"
        "chmod 666 /home/ada/.ssh/authorized_keys\n"
        "ssh ada@10.0.0.2 echo writable < e\n",
        sshd(3),
        passwd=ADA,
        group=USERS,
    )
    assert re.search(r"ada\n/home/ada\n-rw-r--r-- +1 +1000 +100 ", out), out
    # Root has no authorized_keys; one anyone may write to is not trusted.
    assert out.count("ssh: 10.0.0.2: permission denied\nsh: exit 255\n") == 2
    assert "\nroot\n" not in out and "\nwritable\n" not in out
    assert "/home/ada/.ssh/authorized_keys: not trusted" in out


def with_options(*lines: str) -> tuple[str, dict[str, str]]:
    """What to type to make root's authorized_keys of these lines, each
    without its newline, with KEY for the key made, and the disk's files it
    takes."""
    files = {}
    typed = "ssh-keygen -C test\ntouch e\n"
    for i, line in enumerate(lines):
        before, after = line.split("KEY")
        assert not after
        files[f"line{i}"] = before
        typed += f"cp line{i} keys{i}\ncat /.ssh/id_ed25519.pub >> keys{i}\n"
    return typed, files


def test_a_keys_command_runs_in_place_of_what_is_asked(shell):
    # The type's name in the quotes is not where the key is.
    typed, files = with_options(
        'command="echo asked: $SSH_ORIGINAL_COMMAND; echo \\"ssh-ed25519  x\\"" KEY',
        'command="" KEY',
    )
    out = session(
        shell,
        typed + "cp keys0 /.ssh/authorized_keys\nsleep 2000000\n"
        "ssh 10.0.0.2 'echo in; whoami' < e\nssh -T 10.0.0.2 < e\n"
        # One that is nothing is still a command.
        "cp keys1 /.ssh/authorized_keys\nssh 10.0.0.2 echo in < e\n"
        "echo whoami > w\nssh -T 10.0.0.2 < w\necho end\n"
        # And with a terminal, which takes what is typed ahead.
        "cp keys0 /.ssh/authorized_keys\nssh 10.0.0.2\n",
        sshd(5),
        **files,
    )
    assert "\nasked: echo in; whoami\nssh-ed25519  x\n$ " in out, out
    assert len(re.findall(r"\nasked: *\r?\nssh-ed25519  x\r?\n", out)) == 2, out
    assert "\nend\n" in out, out
    assert "\nin\n" not in out and "\nroot\n" not in out, out


def test_a_key_is_used_only_from_where_its_options_say(shell):
    # Over the loop link the client is at 10.0.0.2 too. A line that does not
    # let it in leaves it to the next.
    typed, files = with_options(
        'from="10.0.0.0/8" KEY', 'from="192.168.0.0/16,!10.0.0.2" KEY'
    )
    out = session(
        shell,
        typed + "cp keys0 /.ssh/authorized_keys\nsleep 2000000\n"
        "ssh 10.0.0.2 echo in one < e\n"
        "cp keys1 /.ssh/authorized_keys\nssh 10.0.0.2 echo in two < e\n"
        "cat keys0 >> /.ssh/authorized_keys\nssh 10.0.0.2 echo in both < e\n",
        sshd(3),
        **files,
    )
    assert re.findall(r"^in .*", out, re.M) == ["in one", "in both"], out
    assert "/.ssh/authorized_keys: key not used: not from this address\n" in out


def test_a_line_that_is_not_understood_or_over_lets_nobody_in(shell):
    lines = {
        'expiry-time="20200101" KEY': "expired",
        "cert-authority KEY": "certificates are not supported",
        "no-such-option\x1b[2J KEY": "option no-such-option?[2j is not known",
        "ssh-rsa AAAAB3NzaC1yc2E KEY": None,  # in the comment of another's
    }
    typed, files = with_options(*lines)
    out = session(
        shell,
        typed
        + "sleep 2000000\n"
        + "".join(
            f"cp keys{i} /.ssh/authorized_keys\nssh 10.0.0.2 echo in {i} < e\n"
            for i in range(4)
        ),
        sshd(4),
        **files,
    )
    assert not re.search(r"^in ", out, re.M), out
    assert out.count("ssh: 10.0.0.2: permission denied\n") == 4, out
    why = re.findall(r"^sshd: /.ssh/authorized_keys: key not used: (.*)", out, re.M)
    assert why == [said for said in lines.values() if said], out


def test_a_key_without_a_terminal_is_refused_one(shell):
    typed, files = with_options("restrict KEY")
    out = session(
        shell,
        typed + "cp keys0 /.ssh/authorized_keys\nsleep 2000000\n"
        "ssh 10.0.0.2\necho far away\nexit 4\n",
        sshd(1),
        **files,
    )
    assert "PTY allocation request failed\n" in out, out


def test_root_and_strangers_cannot_sign_in_with_a_password(shell):
    out = session(
        shell,
        "sleep 60000000\n"  # sshd makes its host key first
        "ssh 10.0.0.2\ntoor\ntoor\ntoor\n"
        "ssh zed@10.0.0.2\nx\nx\nx\n"
        "echo done\n",
        sshd(2),
        passwd="",
        group="",
        passwords={"root": "toor"},
    )
    # Root signs in by key only; zed is no user. Both fail as a wrong
    # password does.
    assert out.count("Permission denied, please try again.\n") == 6
    assert out.count("ssh: 10.0.0.2: permission denied\nsh: exit 255\n") == 2
    assert "$ echo done\ndone\n" in out


# A key that is no one's here.
OTHER_KEY = "AAAAC3NzaC1lZDI1NTE5AAAAIBK0PlHQ1nKSNPNo2MZ8xwMbwXGCxnPAKrAcVV0kq3aB"


def test_a_new_host_does_not_damage_the_last_line_of_known_hosts(shell):
    # The last line has no newline, as an editor may leave it. It pins port
    # 2222 to a key that is not sshd's, so that is to be refused, before and
    # after another host is added.
    out = session(
        shell,
        "ssh-keygen -C test\ncp /.ssh/id_ed25519.pub /.ssh/authorized_keys\n"
        "cp known /.ssh/known_hosts\ntouch e\nsshd -p 2222 -n 2 &\n"
        "sleep 2000000\n"
        "ssh -p 2222 10.0.0.2 echo one < e\n"
        "ssh 10.0.0.2 echo two < e\n"
        "ssh -p 2222 10.0.0.2 echo three < e\n",
        sshd(1),
        known=f"[10.0.0.2]:2222 ssh-ed25519 {OTHER_KEY}",
    )
    assert "\ntwo\n" in out, out
    assert out.count("the key of [10.0.0.2]:2222 has changed") == 2, out


def test_a_damaged_key_in_known_hosts_is_not_a_new_host(shell):
    out = session(
        shell,
        "ssh-keygen -C test\ncp /.ssh/id_ed25519.pub /.ssh/authorized_keys\n"
        "cp octet /.ssh/known_hosts\ntouch e\nsleep 2000000\n"
        "ssh 10.0.0.2 echo in < e\ncp short /.ssh/known_hosts\n"
        "ssh 10.0.0.2 echo in < e\ncp none /.ssh/known_hosts\n"
        "ssh 10.0.0.2 echo in < e\n",
        sshd(3),
        octet=f"10.0.0.2 ssh-ed25519 {OTHER_KEY[:-10]}\u022b{OTHER_KEY[-9:]}\n",
        short=f"10.0.0.2 ssh-ed25519 {OTHER_KEY[:-4]}\n",
        none="10.0.0.2 ssh-ed25519\n",
    )
    assert out.count("the key of 10.0.0.2 has changed") == 3, out
    assert "\nin\n" not in out, out


def test_a_comment_in_known_hosts_is_not_a_key(shell):
    # The names are the first word, and the key's type the one after them.
    out = session(
        shell,
        "ssh-keygen -C test\ncp /.ssh/id_ed25519.pub /.ssh/authorized_keys\n"
        "cp known /.ssh/known_hosts\ntouch e\nsleep 2000000\n"
        "ssh 10.0.0.2 echo in < e\n",
        sshd(1),
        known="10.0.0.3,box ssh-rsa AAAAB3NzaC1yc2E= 10.0.0.2 ssh-ed25519\n",
    )
    assert "\nin\n" in out, out


# What to type first: root's key made and let in, and after a first sign-in
# the host's line of known_hosts kept in first, and its key in key.
KNOW_HOST = (
    "ssh-keygen -C test\ncp /.ssh/id_ed25519.pub /.ssh/authorized_keys\n"
    "touch e\nsleep 2000000\nssh 10.0.0.2 echo in first < e\n"
    "cp /.ssh/known_hosts first\n"
    "ssh-keygen -y -f /etc/ssh/ssh_host_ed25519_key > key\n"
)


def try_with(name: str, *parts: str) -> str:
    """What to type to sign in with those files' text as known_hosts."""
    known = "/.ssh/known_hosts"
    more = "".join(f"cat {part} >> {known}\n" for part in parts[1:])
    return f"cp {parts[0]} {known}\n{more}ssh 10.0.0.2 echo in {name} < e\n"


def hashed(name: str) -> str:
    """name as ssh-keygen -H writes it."""
    salt = bytes(range(20))
    parts = salt, hmac.digest(salt, name.encode(), "sha1")
    return "|1|" + "|".join(base64.b64encode(part).decode() for part in parts)


def test_a_hashed_name_in_known_hosts_is_the_hosts(shell):
    out = session(
        shell,
        KNOW_HOST
        + try_with("hashed", "hashed", "key")
        + try_with("other", "other")
        + try_with("stranger", "stranger"),
        sshd(4),
        hashed=hashed("10.0.0.2") + " ",
        other=f"{hashed('10.0.0.2')} ssh-ed25519 {OTHER_KEY}\n",
        stranger=f"{hashed('10.0.0.3')} ssh-ed25519 {OTHER_KEY}\n",
    )
    assert re.findall("^in .*", out, re.M) == ["in first", "in hashed", "in stranger"]
    assert out.count("the key of 10.0.0.2 has changed") == 1, out
    assert out.count("Permanently added") == 2, out  # the first and the stranger's


def test_a_revoked_key_is_taken_from_no_host_it_names(shell):
    out = session(
        shell,
        KNOW_HOST
        # A line that has the key as good, before or after, changes nothing.
        + try_with("revoked", "first", "revoked", "key")
        + try_with("again", "revoked", "key", "first")
        + try_with("other", "other", "first"),
        sshd(4),
        revoked="@revoked * ",
        other=f"@revoked * ssh-ed25519 {OTHER_KEY}\n",
    )
    assert re.findall("^in .*", out, re.M) == ["in first", "in other"], out
    assert len(re.findall("the key of 10.0.0.2, SHA256:.*, is revoked in", out)) == 2
    assert out.count("Permanently added") == 1, out


def test_a_key_is_revoked_on_every_port_and_when_damaged(shell):
    out = session(
        shell,
        KNOW_HOST
        + try_with("damaged", "damaged", "first")
        + "sshd -p 2222 -n 1 &\nsleep 2000000\n"
        + "cp revoked /.ssh/known_hosts\ncat key >> /.ssh/known_hosts\n"
        + "ssh -p 2222 10.0.0.2 echo in port < e\n",
        sshd(2),
        damaged="\t@revoked\t10.0.0.2 ssh-ed25519 AAAA\n",
        revoked="@revoked 10.0.0.2 ",
    )
    assert re.findall("^in .*", out, re.M) == ["in first"], out
    assert len(re.findall("^ssh: the key of .* is revoked in", out, re.M)) == 2, out


def test_a_host_known_by_another_type_of_key_is_not_new(shell):
    out = session(
        shell,
        KNOW_HOST
        + try_with("rsa", "rsa")
        + try_with("both", "rsa", "first")
        + try_with("revoked", "revoked", "first"),
        sshd(4),
        rsa="10.0.0.2 ssh-rsa AAAAB3NzaC1yc2E=\n",
        revoked="@revoked * ssh-rsa AAAAB3NzaC1yc2E=\n10.0.0.2 1024 35 123\n",
    )
    assert re.findall("^in .*", out, re.M) == ["in first", "in both", "in revoked"]
    assert out.count("the key of 10.0.0.2 has changed") == 1, out


# What a name server answers after the query's number: 10.0.0.2, for a second.
HERE = bytes.fromhex(
    "8180 0001 0001 0000 0000 0161 00 0001 0001 c00c 0001 0001 00000001 0004 0a000002"
)


def test_a_host_is_the_same_however_its_name_is_written(shell):
    # A quote is no quote in names, and a line may end in a carriage return.
    out = session(
        shell,
        KNOW_HOST + "cp other /.ssh/known_hosts\nssh 010.0.00.2 echo in zeros < e\n"
        "ifconfig nameserver 10.0.0.2\ntstname here | ssh Box.Example. echo in\n"
        "ssh '*.a'\nssh 'a,b'\nssh 'a\nb'\n",
        sshd(3),
        programs=(ROOT / "tests" / "tstname.tst",),
        data={"here": HERE},
        other=f'a",10.0.0.2,BOX.example\tssh-ed25519\t{OTHER_KEY}\r\n',
    )
    assert re.findall("^in .*", out, re.M) == ["in first"], out
    assert out.count("the key of 10.0.0.2 has changed") == 1, out
    assert out.count("the key of box.example has changed") == 1, out
    assert "ssh: *.a: not a host name\n" in out, out
    assert "ssh: a,b: not a host name\n" in out, out
    assert "ssh: a\nb: not a host name\n" in out, out


def test_names_in_known_hosts_may_be_patterns(shell):
    out = session(
        shell,
        KNOW_HOST
        + try_with("like", "like")
        + try_with("not", "not")
        + try_with("authority", "authority"),
        sshd(4),
        like=f"a.example,10.0.?.* ssh-ed25519 {OTHER_KEY}\n",
        **{"not": f"*,!10.0.0.2 ssh-ed25519 {OTHER_KEY}\n"},
        authority=f"@cert-authority * ssh-ed25519 {OTHER_KEY}\n",
    )
    assert re.findall("^in .*", out, re.M) == ["in first", "in not", "in authority"]
    assert out.count("the key of 10.0.0.2 has changed") == 1, out


def test_known_hosts_that_cannot_be_read_trusts_no_host(shell):
    out = session(
        shell,
        "ssh-keygen -C test\ncp /.ssh/id_ed25519.pub /.ssh/authorized_keys\n"
        "mkdir /.ssh/known_hosts\ntouch e\nsleep 2000000\n"
        "ssh 10.0.0.2 echo in < e\n",
        sshd(1),
    )
    assert "ssh: /.ssh/known_hosts: " in out, out
    assert "\nin\n" not in out, out


def test_a_key_that_is_not_base64_is_no_key(shell):
    # U+022B is a tryte past an octet, which base64ct's u8 arithmetic takes
    # for an A when it is handed one.
    out = session(
        shell,
        "ssh-keygen -l -f good\nssh-keygen -l -f bad\n",
        good=f"ssh-ed25519 {OTHER_KEY} good\n",
        bad=f"ssh-ed25519 {OTHER_KEY[:-10]}\u022b{OTHER_KEY[-9:]} bad\n",
    )
    assert out.count("SHA256:") == 1, out
    assert "ssh-keygen: bad: not an ssh-ed25519 key" in out
