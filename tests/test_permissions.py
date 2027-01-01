"""Permissions: the file server checks each call against the mode, owner
and group of what it touches (servers/fsd, docs/filesystem.md), for
the user the calling process runs as (tests/asuser.tst makes one that is
not root)."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem

ASUSER = ROOT / "tests" / "asuser.tst"
MKMODE = ROOT / "tests" / "mkmode.tst"
SUBSTGRAB = ROOT / "tests" / "substgrab.tst"
MODEGRAB = ROOT / "tests" / "modegrab.tst"
DIRGRAB = ROOT / "tests" / "dirgrab.tst"
DROPWRITE = ROOT / "tests" / "dropwrite.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, max_steps: int = 40_000_000, **disk) -> str:
    result = run_image(
        shell,
        input=typed,
        disk=bin_disk(
            programs=(ASUSER, MKMODE, SUBSTGRAB, MODEGRAB, DIRGRAB, DROPWRITE),
            users=True,
            **disk,
        ),
        max_steps=max_steps,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    return re.sub(r"\d{4}-\d\d-\d\d \d\d:\d\d ", "", out)  # ls -l's times


def test_reading_and_writing_follow_the_mode(shell):
    out = said(
        shell,
        "echo secret > /s\nchmod 600 /s\nasuser 7 7 head /s\n"
        "chmod 644 /s\nasuser 7 7 head /s\nasuser 7 7 touch /s\n"
        "chmod 666 /s\nasuser 7 7 touch /s\nhead /s\n",
    )
    assert out == (
        "$ echo secret > /s\n$ chmod 600 /s\n"
        "$ asuser 7 7 head /s\nhead: /s: permission denied\nsh: exit 1\n"
        "$ chmod 644 /s\n$ asuser 7 7 head /s\nsecret\n"
        "$ asuser 7 7 touch /s\ntouch: /s: permission denied\nsh: exit 1\n"
        "$ chmod 666 /s\n$ asuser 7 7 touch /s\n"
        "$ head /s\nsecret\n$ \n"  # root reads whatever the mode
    ), out


def test_names_come_and_go_where_a_directory_lets_them(shell):
    out = said(
        shell,
        "asuser 7 7 touch /new\nmkdir /home\nchown 7:7 /home\n"
        "asuser 7 7 touch /home/mine\nasuser 7 7 sh -c 'mkdir /home/d'\nls -l /home\n"
        "asuser 8 8 sh -c 'rm /home/mine'\nasuser 7 7 sh -c 'rm /home/mine'\n"
        "asuser 7 7 mv /home/d /d\n",
    )
    assert out == (
        "$ asuser 7 7 touch /new\ntouch: /new: permission denied\nsh: exit 1\n"
        "$ mkdir /home\n$ chown 7:7 /home\n"
        "$ asuser 7 7 touch /home/mine\n$ asuser 7 7 sh -c 'mkdir /home/d'\n"
        "$ ls -l /home\n"
        "drwxr-xr-x  2    7    7       2 d/\n"  # the maker's
        "-rw-r--r--  1    7    7       0 mine\n"
        "$ asuser 8 8 sh -c 'rm /home/mine'\nsh: /home/mine: permission denied\n"
        "sh: exit 1\n"
        "$ asuser 7 7 sh -c 'rm /home/mine'\n"
        "$ asuser 7 7 mv /home/d /d\nmv: /home/d: permission denied\nsh: exit 1\n"
        "$ \n"
    ), out


def test_a_directory_without_search_permission_hides_its_files(shell):
    out = said(
        shell,
        "mkdir /d\necho x > /d/f\nchmod 700 /d\nasuser 7 7 head /d/f\n"
        "asuser 7 7 ls /d\nasuser 7 7 stat /d/f\nchmod 711 /d\n"
        "asuser 7 7 head /d/f\nasuser 7 7 ls /d\n",
    )
    assert out == (
        "$ mkdir /d\n$ echo x > /d/f\n$ chmod 700 /d\n"
        "$ asuser 7 7 head /d/f\nhead: /d/f: permission denied\nsh: exit 1\n"
        "$ asuser 7 7 ls /d\nls: /d: permission denied\nsh: exit 1\n"
        "$ asuser 7 7 stat /d/f\nstat: /d/f: permission denied\nsh: exit 1\n"
        "$ chmod 711 /d\n"
        "$ asuser 7 7 head /d/f\nx\n"  # search, without read: by name only
        "$ asuser 7 7 ls /d\nls: /d: permission denied\nsh: exit 1\n"
        "$ \n"
    ), out


def test_only_the_owner_changes_the_mode_and_only_root_gives_a_file_away(shell):
    out = said(
        shell,
        "mkdir /home\nchown 7 /home\nasuser 7 7 touch /home/f\n"
        "asuser 8 8 chmod 600 /home/f\nasuser 7 7 chmod 4755 /home/f\n"
        "asuser 7 7 chown 7:7 /home/f\nasuser 7 7 chown 8 /home/f\n"
        "asuser 7 7 chown :0 /home/f\nchown 9:9 /home/f\nls -l /home\n",
    )
    assert out == (
        "$ mkdir /home\n$ chown 7 /home\n$ asuser 7 7 touch /home/f\n"
        "$ asuser 8 8 chmod 600 /home/f\nchmod: /home/f: not allowed\nsh: exit 1\n"
        "$ asuser 7 7 chmod 4755 /home/f\n"
        "$ asuser 7 7 chown 7:7 /home/f\n"  # to its own group: and setuid goes
        "$ asuser 7 7 chown 8 /home/f\nchown: /home/f: not allowed\nsh: exit 1\n"
        "$ asuser 7 7 chown :0 /home/f\nchown: /home/f: not allowed\nsh: exit 1\n"
        "$ chown 9:9 /home/f\n$ ls -l /home\n"
        "-rwxr-xr-x  1    9    9       0 f\n$ \n"  # the owner's chown took setuid away
    ), out


def test_a_program_runs_only_with_an_x_and_a_setuid_one_as_its_owner(shell):
    out = said(
        shell,
        "cp /bin/id /myid\nchmod 644 /myid\n/myid\nchmod 755 /myid\n"
        "asuser 7 7 /myid\nchmod 4755 /myid\nasuser 7 7 /myid\nls -l /myid\n"
        "chown 7 /myid\nasuser 8 8 /myid\n",
    )
    assert out.startswith(
        "$ cp /bin/id /myid\n$ chmod 644 /myid\n"
        "$ /myid\nsh: /myid: permission denied\n"
        "$ chmod 755 /myid\n"
        "$ asuser 7 7 /myid\nuid=7 gid=7 groups=7\n"
        "$ chmod 4755 /myid\n"
        "$ asuser 7 7 /myid\nuid=7 gid=7 euid=0(root) groups=7\n"
        "$ ls -l /myid\n-rwsr-xr-x  1    0    0"
    ), out
    assert out.endswith(
        "$ chown 7 /myid\n$ asuser 8 8 /myid\nuid=8 gid=8 euid=7 groups=8\n$ \n"
    ), out


def test_a_setgid_program_runs_in_its_files_group_for_someone_who_is_not_root(shell):
    out = said(
        shell,
        "cp /bin/id /myid\nchmod 755 /myid\nchown 0:5 /myid\nasuser 7 7 /myid\n"
        "chmod 2755 /myid\nasuser 7 7 /myid\nls -l /myid\n"
        "chmod 6755 /myid\nasuser 7 7 /myid\n"
        "chmod 2644 /myid\nasuser 7 7 /myid\n",
    )
    assert "$ asuser 7 7 /myid\nuid=7 gid=7 groups=7\n$ chmod 2755 /myid\n" in out, out
    assert "$ asuser 7 7 /myid\nuid=7 gid=7 egid=5 groups=7\n$ ls -l /myid\n" in out, (
        out
    )
    assert "$ ls -l /myid\n-rwxr-sr-x  1    0    5" in out, out
    assert "$ asuser 7 7 /myid\nuid=7 gid=7 euid=0(root) egid=5 groups=7\n" in out, out
    assert out.endswith(
        "$ chmod 2644 /myid\n$ asuser 7 7 /myid\n"
        # asuser is the program that spawns, so it is the one that complains
        "asuser: /myid: permission denied\nsh: exit 127\n$ \n"
    ), out


def test_a_name_made_in_a_setgid_directory_takes_its_group(shell):
    out = said(
        shell,
        "mkdir /pub\nchown 0:5 /pub\nchmod 2777 /pub\nmkdir /plain\nchmod 777 /plain\n"
        "ls -l /\n"
        "asuser 7 7 touch /pub/f\nasuser 7 7 sh -c 'mkdir /pub/d'\n"
        "asuser 7 7 sh -c 'mkdir /pub/d/e'\ntouch /pub/r\n"
        "asuser 7 7 touch /plain/f\n"
        "ls -l /pub\nls -l /pub/d\nls -l /plain\n",
    )
    # The fixture built what the test is about: a setgid directory.
    assert re.search(r"^drwxrwsrwx .* pub/$", out, re.M), out
    assert "$ ls -l /pub\n" in out, out
    assert "drwxr-sr-x  3    7    5       3 d/\n" in out, out
    assert "-rw-r--r--  1    7    5       0 f\n" in out, out
    assert "-rw-r--r--  1    0    5       0 r\n" in out, out
    assert "drwxr-sr-x  2    7    5       2 e/\n" in out, out
    assert "-rw-r--r--  1    7    7       0 f\n" in out, out


def test_a_creator_outside_the_group_cannot_make_a_setgid_file(shell):
    out = said(
        shell,
        "mkdir /pub\nchown 0:5 /pub\nchmod 2777 /pub\nmkdir /plain\nchmod 777 /plain\n"
        "asuser 7 7 mkmode 2755 /pub/p\nmkmode 2755 /pub/q\n"
        "asuser 7 7 mkmode 2755 /plain/r\nasuser 7 7 mkmode -d 2755 /pub/dd\n"
        "asuser 7 5 mkmode 2755 /pub/s\n"
        "ls -l /pub\nls -l /plain\n",
    )
    # Five creations ran, none refused.
    assert "mkmode:" not in out, out
    assert "-rwxr-xr-x  1    7    5       0 p\n" in out, out  # not in group 5
    assert "-rwxr-sr-x  1    0    5       0 q\n" in out, out  # root keeps it
    assert "-rwxr-sr-x  1    7    7       0 r\n" in out, out  # its own group
    assert "drwxr-sr-x  2    7    5       2 dd/\n" in out, out  # a directory keeps it
    assert "-rwxr-sr-x  1    7    5       0 s\n" in out, out  # a member keeps it


def test_chmod_by_an_owner_outside_the_group_clears_setgid_on_a_file(shell):
    out = said(
        shell,
        "mkdir /home\nchown 7 /home\ntouch /home/f\nchown 7:5 /home/f\n"
        "asuser 7 7 chmod 2755 /home/f\ntouch /home/g\nchown 7:7 /home/g\n"
        "asuser 7 7 chmod 2755 /home/g\ntouch /home/h\nchown 7:5 /home/h\n"
        "chmod 2755 /home/h\nmkdir /home/dd\nchown 7:5 /home/dd\n"
        "asuser 7 7 chmod 2775 /home/dd\nls -l /home\n",
    )
    assert "chmod:" not in out, out
    assert "-rwxr-xr-x  1    7    5" in out, out  # f: owner not in group 5
    assert "-rwxr-sr-x  1    7    7" in out, out  # g: its own group
    assert "-rwxr-sr-x  1    7    5" in out, out  # h: root keeps it
    assert "drwxrwsr-x  2    7    5" in out, out  # dd: a directory keeps it


def _program_after(shell, mode: str, caller: str, command: str) -> tuple[str, str]:
    """`ls -l /prog` before and after `caller` runs `command` on a copy of
    /bin/id of the given mode (a program anyone may write)."""
    out = said(
        shell,
        f"cp /bin/id /prog\nchmod {mode} /prog\nls -l /prog\n"
        f"{caller}sh -c '{command}'\nls -l /prog\n",
    )
    assert "sh:" not in out and "denied" not in out, out
    rows = re.findall(r"^(-[-rwxsStT]{9}) ", out, re.M)
    assert len(rows) == 2, out
    return rows[0], rows[1]


def test_a_write_by_someone_who_is_not_root_clears_setuid(shell):
    before, after = _program_after(shell, "4777", "asuser 7 7 ", "echo x >> /prog")
    assert before == "-rwsrwxrwx"  # the fixture built what the test is about
    assert after == "-rwxrwxrwx"


def test_a_write_by_someone_who_is_not_root_clears_setgid(shell):
    before, after = _program_after(shell, "2777", "asuser 7 7 ", "echo x >> /prog")
    assert before == "-rwxrwsrwx"
    assert after == "-rwxrwxrwx"


def test_a_truncate_by_someone_who_is_not_root_clears_both(shell):
    before, after = _program_after(shell, "6777", "asuser 7 7 ", ": > /prog")
    assert before == "-rwsrwsrwx"
    assert after == "-rwxrwxrwx"


def test_a_write_by_root_keeps_setuid_and_setgid(shell):
    before, after = _program_after(shell, "6777", "", "echo x >> /prog")
    assert before == "-rwsrwsrwx"
    assert after == "-rwsrwsrwx"
    before, after = _program_after(shell, "6777", "", ": > /prog")
    assert after == "-rwsrwsrwx"


def test_a_write_to_a_file_with_neither_bit_changes_no_other_bit(shell):
    before, after = _program_after(shell, "1777", "asuser 7 7 ", "echo x >> /prog")
    assert before == "-rwxrwxrwt"
    assert after == "-rwxrwxrwt"


def modes(out: str) -> list[str]:
    return re.findall(r"^(-[-rwxsStT]{9}) ", out, re.M)


def test_a_write_after_root_drops_privilege_clears_setuid(shell):
    # The descriptor was opened as root; the write is the dropped process's.
    out = said(
        shell,
        "cp /bin/id /prog\nchmod 4777 /prog\nls -l /prog\n"
        "dropwrite drop /prog\nls -l /prog\n",
    )
    assert "sh:" not in out, out
    assert modes(out) == ["-rwsrwxrwx", "-rwxrwxrwx"], out


def test_a_write_by_root_keeps_setuid_whoever_called_the_server_last(shell):
    # Another call as uid 7 comes between root's open and root's write.
    out = said(
        shell,
        "cp /bin/id /prog\nchmod 4777 /prog\nls -l /prog\n"
        "dropwrite bounce /prog\nls -l /prog\n",
    )
    assert "sh:" not in out, out
    assert modes(out) == ["-rwsrwxrwx", "-rwsrwxrwx"], out


def test_a_copy_keeps_the_permissions_so_a_program_stays_one(shell):
    out = said(shell, "cp /bin/echo /e\n/e hi\nls -l /e\n")
    assert "$ /e hi\nhi\n$ ls -l /e\n-rwxr-xr-x " in out, out


def test_in_a_sticky_directory_only_the_owner_removes_a_file(shell):
    out = said(
        shell,
        "mkdir /tmp\nchmod 1777 /tmp\nasuser 7 7 touch /tmp/a\n"
        "asuser 8 8 sh -c 'rm /tmp/a'\nasuser 8 8 mv /tmp/a /tmp/b\n"
        "ls -l /\nasuser 7 7 sh -c 'rm /tmp/a'\n",
    )
    assert (
        "$ asuser 8 8 sh -c 'rm /tmp/a'\nsh: /tmp/a: not allowed\nsh: exit 1\n" in out
    )
    assert "$ asuser 8 8 mv /tmp/a /tmp/b\nmv: /tmp/a: not allowed\nsh: exit 1\n" in out
    assert "drwxrwxrwt " in out, out
    assert out.endswith("$ asuser 7 7 sh -c 'rm /tmp/a'\n$ \n"), out


def test_umask_shows_sets_and_reaches_what_the_shell_starts(shell):
    out = said(
        shell,
        "mkdir /w\ncd /w\numask\numask 077\numask\necho x > f\nmkdir d\ntouch g\n"
        "mkmode 4755 s\nls -l\nasuser 7 7 sh -c umask\n",
    )
    assert out == (
        "$ mkdir /w\n$ cd /w\n$ umask\n0022\n$ umask 077\n$ umask\n0077\n"
        "$ echo x > f\n$ mkdir d\n$ touch g\n$ mkmode 4755 s\n$ ls -l\n"
        "drwx------  2    0    0       2 d/\n"
        "-rw-------  1    0    0       2 f\n"
        "-rw-------  1    0    0       0 g\n"
        "-rws------  1    0    0       0 s\n"
        "$ asuser 7 7 sh -c umask\n0077\n$ \n"
    ), out


def test_umask_refuses_what_is_not_a_mode(shell):
    # A built-in's failure is not reported as "sh: exit N" (only a
    # program's is), so $? is what reads the status back.
    out = said(
        shell,
        "umask 999\necho $?\numask 1000\necho $?\numask 777\necho $?\numask\n"
        "umask 0\numask\numask 22\numask\n",
    )
    assert out == (
        "$ umask 999\nsh: umask: not a mode: 999\n$ echo $?\n2\n"
        "$ umask 1000\nsh: umask: not a mode: 1000\n$ echo $?\n2\n"
        "$ umask 777\n$ echo $?\n0\n$ umask\n0777\n"  # the largest mode
        "$ umask 0\n$ umask\n0000\n$ umask 22\n$ umask\n0022\n$ \n"
    ), out


def test_a_substitutions_output_is_never_another_users_to_write(shell):
    # The shell keeps $(...)'s output in a file and reads it back, so with
    # the default mode less a umask of 0 another user could rewrite it
    # while the command runs: injection into whatever the shell runs next.
    out = said(
        shell,
        "umask 0\nasuser 7 7 substgrab &\necho got $(echo real; sleep 30000000)\n"
        "touch /done\nwait\n",
        max_steps=2_000_000_000,
    )
    assert "got real\n" in out, out  # the precondition: the substitution ran
    assert "substgrab: refused\n" in out, out
    assert "got evil" not in out, out


SECRET = "private key\n" * 3000  # 36,000 bytes: a long copy is a wide window


def grabbed(shell, make: str, path: str, check: str) -> str:
    """What happens to another user's attempt to open path while root, at
    umask 0, makes it from a private /secret by make; check ends the run
    with what shows the copy was made."""
    return said(
        shell,
        f"umask 0\nchmod 600 secret\n{make[0]}asuser 7 7 modegrab {path} &\n"
        f"{make[1]}\ntouch /done\nwait\n{check}\n",
        max_steps=2_000_000_000,
        blocks=400,
        secret=SECRET,
    )


def test_cp_makes_a_private_file_private_from_the_start(shell):
    # cp used to create the copy at the default mode and chmod it to the
    # original's afterwards, so at umask 0 anyone could write it, or read it,
    # while the data went in. A race, though the long copy loses it on
    # [1hart] too.
    out = grabbed(
        shell, ("", "cp secret copy"), "/copy", "ls -l copy\ndiff secret copy"
    )
    assert out.endswith(
        "-rw-------  1    0    0   36000 copy\n$ diff secret copy\n$ \n"
    ), out
    assert "modegrab: held\n" not in out, out
    # The precondition: it saw the file while it was only part written.
    least = re.search(r"modegrab: refused, least (\d+)\n", out)
    assert least and 0 <= int(least[1]) < len(SECRET), out


def test_tar_x_makes_a_private_file_private_from_the_start(shell):
    # The same of tar x, which gave the file its member's mode after it.
    out = grabbed(
        shell,
        ("tar cf a.tar secret\nmv secret keep\n", "tar xf a.tar"),
        "/secret",
        "ls -l secret\ndiff keep secret",
    )
    assert out.endswith(
        "-rw-------  1    0    0   36000 secret\n$ diff keep secret\n$ \n"
    ), out
    assert "modegrab: held\n" not in out, out
    # The precondition: it saw the file while it was only part written.
    least = re.search(r"modegrab: refused, least (\d+)\n", out)
    assert least and 0 <= int(least[1]) < len(SECRET), out


def test_tar_x_never_lets_another_user_plant_a_file_in_a_private_directory(shell):
    # tar x made a directory at the default mode and chmodded it after, so
    # at umask 0 another user could make a file in it in the gap and keep
    # the descriptor: tar then wrote the private member into their file.
    # The gap is one instant per directory, so there are 30 of them.
    names = [f"d{n}" for n in range(30)]
    make = "".join(
        f"mkmode -d 700 {d}\necho key > {d}/s\nchmod 600 {d}/s\n" for d in names
    )
    out = said(
        shell,
        f"umask 0\n{make}tar cf a.tar {' '.join(names)}\nmkdir x\n"
        "asuser 7 7 dirgrab /x/d 30 s &\n"
        "cd x\ntar xf ../a.tar\ncd ..\ntouch /done\nwait\nls -l x/d0\n",
        max_steps=2_000_000_000,
        # 60 directories, their files and the archive: the default 150
        # blocks ran out (no space left) once dropwrite joined the disk.
        blocks=200,
    )
    assert "dirgrab: read" not in out, out
    tries = re.search(r"dirgrab: refused, tries (\d+)\n", out)
    assert tries and int(tries[1]) > 0, out  # it tried while the directories were there
    assert out.endswith("-rw-------  1    0    0       4 s\n$ \n"), out


# --- the names of users and groups --------------------------------------------

# After the lines every disk has: a line of each kind that is left out, and a
# name and an id given twice, whose first counts.
ODD_PASSWD = """
# ada:x:1:1::/:
short:x:5
badid:x:5x:5::/:
badgid:x:5:x::/:
minus:x:-5:5::/:
large:x:4294967296:5::/:
ada:x:1000:100:Ada:/:/bin/sh
ada:x:1001:101:another:/:/bin/sh
other:x:1000:102::/:
most:x:4294967295:100
long_name_here:x:1002:100::/:/bin/sh:more:fields
last:x:1003:7::/:"""
ODD_GROUP = """
#staff:x:1:ada
none:x
users:x:100:
adas:x:100:ada
staff:x:50:bob,ada
almost:x:51:adam,bada
wide:x:52:,ada,
last:x:53:ada"""


def named(shell, typed: str, **options) -> str:
    return said(shell, typed, passwd=ODD_PASSWD, group=ODD_GROUP, **options)


def test_id_reads_the_files_as_unix_does(shell):
    names = "ada most long_name_here last short badid badgid minus large other"
    out = named(shell, "".join(f"id {n}\n" for n in names.split()) + "id ''\n")
    known = {
        "ada": "uid=1000(ada) gid=100(users) "
        "groups=100(users),50(staff),52(wide),53(last)",
        "most": "uid=4294967295(most) gid=100(users) groups=100(users)",
        "long_name_here": "uid=1002(long_name_here) gid=100(users) groups=100(users)",
        "last": "uid=1003(last) gid=7 groups=7",
        "other": "uid=1000(other) gid=102 groups=102",
    }
    want = "".join(
        f"$ id {n}\n" + (known.get(n) or f"id: {n}: no such user\nsh: exit 1") + "\n"
        for n in names.split()
    )
    assert out == want + "$ id ''\nid: : no such user\nsh: exit 1\n$ \n"


def test_id_and_whoami_say_who_runs_them(shell):
    # Setuid and setgid: the effective ids are not the real ones.
    typed = (
        "cp /bin/id /myid\nchmod 755 /myid\nchown 1003:53 /myid\nchmod 6755 /myid\n"
        "asuser 1000 100 /myid\nasuser 1000 7 id\nasuser 9 50 id\n"
        "asuser 1000 100 whoami\nasuser 9 9 whoami\nid ada x\n"
    )
    out = named(shell, typed).split("$ chmod 6755 /myid\n")[1]
    assert out == (
        "$ asuser 1000 100 /myid\nuid=1000(ada) gid=100(users) euid=1003(last) "
        "egid=53(last) groups=100(users)\n"
        "$ asuser 1000 7 id\nuid=1000(ada) gid=7 groups=7\n"
        "$ asuser 9 50 id\nuid=9 gid=50(staff) groups=50(staff)\n"
        "$ asuser 1000 100 whoami\nada\n"
        "$ asuser 9 9 whoami\nwhoami: cannot find name for user ID 9\nsh: exit 1\n"
        "$ id ada x\nusage: id [USER]\nsh: exit 2\n$ \n"
    )


def test_chown_takes_names_and_numbers(shell):
    # Each on a file of 5:6, so that what is left alone shows.
    specs = {
        "ada": (1000, 6),
        "ada:staff": (1000, 50),
        ":staff": (5, 50),
        "ada:": (1000, 6),
        "7": (7, 6),
        "7:9": (7, 9),
        "4294967295:4294967295": (4294967295, 4294967295),
        "+7:007": (7, 7),
        "last:last": (1003, 53),
        "last:53": (1003, 53),
    }
    typed = "".join(
        f"touch /f{i}\nchown 5:6 /f{i}\nchown {spec} /f{i}\n"
        for i, spec in enumerate(specs)
    )
    disk = bin_disk(users=True, passwd=ODD_PASSWD, group=ODD_GROUP)
    result = run_image(shell, input=typed, disk=disk, max_steps=40_000_000)
    assert result.exit_code == 0 and "chown:" not in result.console, result.console
    made = Filesystem.load(disk[0])
    owners = [made.stat(f"f{i}") for i in range(len(specs))]
    assert [(s.uid, s.gid) for s in owners] == list(specs.values())


def test_what_chown_cannot_do_it_says(shell):
    usage = "usage: chown OWNER[:GROUP] FILE... | chown :GROUP FILE...\nsh: exit 2\n"
    said_of = {
        "chown": usage,
        "chown ada": usage,
        "chown '' /f": usage,
        "chown : /f": usage,
        "chown nemo /f": "chown: no such user: nemo\nsh: exit 2\n",
        "chown -1 /f": "chown: no such user: -1\nsh: exit 2\n",
        "chown 4294967296 /f": "chown: no such user: 4294967296\nsh: exit 2\n",
        "chown ada:nemo /f": "chown: no such group: nemo\nsh: exit 2\n",
        "chown ada:1:2 /f": "chown: no such group: 1:2\nsh: exit 2\n",
        "chown 8:9 /nope /f": "chown: /nope: no such file or directory\nsh: exit 1\n",
        "ls -l /f": "-rw-r--r--  1    8    9       0 /f\n",
    }
    out = named(shell, "touch /f\n" + "".join(f"{c}\n" for c in said_of))
    want = "".join(f"$ {c}\n{o}" for c, o in said_of.items())
    assert out == "$ touch /f\n" + want + "$ \n"


def test_ps_names_users_and_pads_them(shell):
    typed = (
        "asuser 1002 100 sleep 3s &\nasuser 1000 100 sleep 3s &\n"
        "asuser 4294967295 100 sleep 3s &\nasuser 12 100 sleep 3s &\n"
        "sleep 1s\nps\nwait\n"
    )
    out = named(shell, typed, max_steps=400_000_000)
    rows = [r for r in out.splitlines() if r.endswith(" sleep") and r[:1] == " "]
    # The user and its padding, up to the state: a sleep may be caught
    # ready or running as ps samples it, which is not what this tests.
    parts = [
        re.fullmatch(r" +\d+ +\d+ (.*? )[a-z]+ +\d+ +\d+ sleep", r)[1] for r in rows
    ]
    assert sorted(parts) == [
        "12       ",
        "ada      ",
        "long_name_here ",
        "most     ",
    ], out


ADA = "ada:x:1000:100::/:/bin/sh\n"


def test_whoami_says_the_effective_user(shell):
    typed = "cp /bin/whoami /who\nchown ada /who\nchmod 4755 /who\nasuser 7 7 /who\n"
    out = said(shell, typed, passwd=ADA)
    assert "$ asuser 7 7 /who\nada\n$ \n" in out, out


def test_ps_says_the_effective_user_in_its_columns(shell):
    typed = "cp /bin/ps /myps\nchown ada /myps\nchmod 4755 /myps\nasuser 7 7 /myps\n"
    out = said(shell, typed, passwd=ADA)
    rows = [r for r in out.splitlines() if r.endswith(" myps") and r[:1] == " "]
    assert len(rows) == 1, out
    row = r" {3}\d\d {4}\d\d ada      run {9}\d {3,10}\d+ myps"
    assert re.fullmatch(row, rows[0]) and len(rows[0]) == 50, rows


def test_a_number_is_an_id_before_it_is_a_name(shell):
    typed = "touch /f\nchown 77:78 /f\nls -l /f\n"
    out = said(shell, typed, passwd="77:x:5:5::/:\n", group="78:x:6:\n")
    assert re.search(r"  1   77   78 ", out), out


def test_an_empty_name_is_no_member(shell):
    group = "z:x:90:,\ny:x:91:a,,b\n"
    out = said(shell, "id ''\n", passwd=":x:9:7::/:\n", group=group)
    assert out == "$ id ''\nuid=9() gid=7 groups=7\n$ \n"


def ps_among(shell, uid: int) -> tuple[str, int]:
    """ps with nine jobs of user uid, two processes each, and 100 users
    added, numbered from 2000: the console, and the steps ps took. Nine
    leave ps the memory it needs: ten did until the kernel's stacks took a
    page (kernel/data.s), and with ten the machine's 243 pages leave ps
    out of memory."""
    passwd = "".join(f"user{i}:x:{2000 + i}:7::/:/bin/sh\n" for i in range(100))
    jobs = f"asuser {uid} 7 sleep 9s &\n" * 9 + "sleep 4s\n"
    runs = [
        run_image(
            shell,
            input=jobs + last,
            disk=bin_disk(200, programs=(ASUSER,), users=True, passwd=passwd),
            clock=1_800_000_000,
            harts=1,
            seed=1,
            max_steps=400_000_000,
        )
        for last in ("", "ps\n")
    ]
    assert all(r.exit_code == 0 for r in runs), runs[1].console
    return runs[1].console, runs[1].steps - runs[0].steps


@pytest.mark.parametrize("harts", [1], indirect=True)
def test_ps_reads_the_users_once(shell):
    first_console, first = ps_among(shell, 2000)
    console, last = ps_among(shell, 2099)
    for text, name in ((first_console, "user0"), (console, "user99")):
        pids = re.findall(rf"(?m)^ +(\d+) +\d+ {name} .* sleep$", text)
        assert pids and int(pids[-1]) > 20, text
    assert last < 1.5 * first, (first, last)


def test_ps_writes_each_row_whole(shell):
    # Several write to the console at once: a row in two writes would have
    # another's in it.
    typed = "sleep 3s &\n" * 6 + "ps & ps & ps & ps\nwait\n"
    out = said(shell, typed, max_steps=400_000_000)
    rows = [r for r in out.split("$ ps & ps")[1].splitlines() if "root" in r]
    row = r" +\d+ +[-\d]+ root     \w+ +\d+ +\d+ \w+"
    assert len(rows) > 4 * 14, out
    assert all(re.fullmatch(row, r) for r in rows), out
