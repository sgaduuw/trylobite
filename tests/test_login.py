"""Logging in: bin/login at the console (an /etc/init line `login`),
passwords in /etc/shadow as PBKDF2 hashes (trycrypto::password), and
the setuid programs that change them and change user: bin/passwd and
bin/su."""

import base64
import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem, password_hash

ADA = "ada:x:1000:100:Ada:/etc:/bin/sh\n"
USERS_GROUP = "users:x:100:\nstaff:x:50:ada\n"
SHADOWGRAB = ROOT / "tests" / "shadowgrab.tst"
REGAIN = ROOT / "tests" / "regain.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def console(shell, typed: str, etc_init: str = "login\n", disk=None, **users) -> str:
    """What the console said to typed, the kernel's messages left out;
    on disk if given, else on a disk of its own."""
    users.setdefault("passwd", ADA)
    users.setdefault("group", USERS_GROUP)
    result = run_image(
        shell,
        input=typed,
        disk=disk or bin_disk(etc_init=etc_init, users=True, **users),
        ram_pages=729,
        max_steps=2_000_000_000,  # about 100,000,000 a password checked
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_root_logs_in_at_the_console_without_a_password(shell):
    out = console(shell, "root\nid\nexit\n")
    # After the shell, login asks again; the end of input ends it.
    assert out == (
        "login: root\n$ id\nuid=0(root) gid=0(root) groups=0(root)\n$ exit\nlogin: \n"
    ), out


def test_a_user_logs_in_with_their_password(shell):
    out = console(
        shell,
        "ada\nwrong\nada\nsecret\nid\npwd\necho $USER $HOME $SHELL\n"
        "head /etc/shadow\nexit\n",
        passwords={"ada": "secret"},
    )
    assert out == (
        "login: ada\nPassword: \nLogin incorrect\n"  # the password not echoed
        "login: ada\nPassword: \n"
        "$ id\nuid=1000(ada) gid=100(users) groups=100(users),50(staff)\n"
        "$ pwd\n/etc\n"
        "$ echo $USER $HOME $SHELL\nada /etc /bin/sh\n"
        "$ head /etc/shadow\nhead: /etc/shadow: permission denied\nsh: exit 1\n"
        "$ exit\nlogin: \n"
    ), out


def test_no_such_user_is_asked_for_a_password_all_the_same(shell):
    out = console(shell, "nobody\n\nzed\nx\n")
    assert out == (
        "login: nobody\nPassword: \nLogin incorrect\n"  # locked: *
        "login: zed\nPassword: \nLogin incorrect\nlogin: \n"
    ), out


def test_passwd_changes_your_own_password(shell):
    on = bin_disk(
        etc_init="login\n",
        users=True,
        passwd=ADA,
        group=USERS_GROUP,
        passwords={"ada": "secret"},
    )
    out = console(
        shell,
        "ada\nsecret\npasswd\nsecret\nnew one\nnew one\nexit\n"
        "ada\nsecret\nada\nnew one\nwhoami\nls -l /etc/shadow\nexit\n",
        disk=on,
    )
    assert out.startswith(
        "login: ada\nPassword: \n"
        "$ passwd\nChanging password for ada\nCurrent password: \nNew password: \n"
        "Retype new password: \npasswd: password changed\n"
        "$ exit\n"
        "login: ada\nPassword: \nLogin incorrect\n"
        "login: ada\nPassword: \n$ whoami\nada\n"
        "$ ls -l /etc/shadow\n-rw-------  1    0    0 "  # still root's, 600
    ), out
    # The hash written is the host's for the same salt, rounds included
    # (trycrypto::password::hash_with writes the rounds in decimal).
    (line,) = [
        x
        for x in Filesystem.load(on[0]).read("etc/shadow").splitlines()
        if x.startswith("ada:")
    ]
    written = line.split(":")[1]
    salt = written.split("$")[3]
    salt = base64.b64decode(salt.replace(".", "+") + "=" * (-len(salt) % 4))
    assert written == password_hash("new one", salt=salt, rounds=2000), written


def test_a_caller_with_umask_0_never_holds_the_new_shadow(shell):
    # passwd runs with its caller's umask, so the new /etc/shadow must be made
    # 600, not chmodded to it afterwards: a descriptor taken before the
    # chmod is checked only at open, and outlives the chmod and the rename.
    # It is a race, which either of [1hart] and [3harts] may miss.
    out = console(
        shell,
        "ada\nsecret\numask 0\nshadowgrab &\npasswd\nsecret\nnew one\nnew one\n"
        "wait\nexit\n",
        passwords={"ada": "secret"},
        programs=(SHADOWGRAB,),
    )
    # The precondition: passwd got as far as replacing /etc/shadow.
    assert "passwd: password changed\n" in out, out
    assert "shadowgrab: refused\n" in out, out
    assert "shadowgrab: held\n" not in out, out


def test_passwd_wants_the_old_password_and_the_new_twice(shell):
    out = console(
        shell,
        "ada\nsecret\npasswd\nguess\npasswd\nsecret\none\ntwo\n"
        "passwd root\npasswd -d ada\nexit\n",
        passwords={"ada": "secret"},
    )
    assert out == (
        "login: ada\nPassword: \n"
        "$ passwd\nChanging password for ada\nCurrent password: \n"
        "passwd: incorrect password\nsh: exit 1\n"
        "$ passwd\nChanging password for ada\nCurrent password: \nNew password: \n"
        "Retype new password: \npasswd: the passwords differ\nsh: exit 1\n"
        "$ passwd root\npasswd: only root may change another's password\nsh: exit 1\n"
        "$ passwd -d ada\npasswd: only root may change another's password\nsh: exit 1\n"
        "$ exit\nlogin: \n"
    ), out


def test_root_sets_and_removes_anyones_password(shell):
    out = console(
        shell,
        "passwd ada\npw\npw\nhead -n 1 /etc/shadow\n"
        "passwd -d ada\ngrep ada /etc/shadow\n",
        etc_init="",
    )
    assert out.startswith(
        "$ passwd ada\nChanging password for ada\nNew password: \n"
        "Retype new password: \npasswd: password changed\n"
        "$ head -n 1 /etc/shadow\nroot::\n"
        "$ passwd -d ada\npasswd: password changed\n"
        "$ grep ada /etc/shadow\nada:\n"
    ), out


def test_su_asks_for_the_other_users_password(shell):
    out = console(
        shell,
        "ada\nsecret\nsu -c id\nrootpw\nsu -c whoami\nwrong\n"
        "su nobody\nx\nsu nemo\nexit\n",
        passwd=ADA + "nemo:x:1001:100:Nemo:/:/bin/sh\n",
        passwords={"ada": "secret", "root": "rootpw"},
    )
    assert out == (
        "login: ada\nPassword: \n"
        "$ su -c id\nPassword: \nuid=0(root) gid=0(root) groups=0(root)\n"
        "$ su -c whoami\nPassword: \nsu: incorrect password\nsh: exit 1\n"
        "$ su nobody\nPassword: \nsu: incorrect password\nsh: exit 1\n"  # locked
        "$ su nemo\nsu: nemo has no password; set one with passwd\nsh: exit 1\n"
        "$ exit\nlogin: \n"
    ), out


def test_root_becomes_anyone_with_su(shell):
    out = console(shell, "su -c id ada\n", etc_init="")
    assert out == (
        "$ su -c id ada\nuid=1000(ada) gid=100(users) groups=100(users),50(staff)\n$ \n"
    ), out


def test_the_machine_checks_a_hash_of_many_rounds(shell):
    # The disks of the tests above keep rounds few; here the machine checks
    # a hash of a thousand.
    out = console(
        shell,
        "ada\nwrong\nada\nsecret\nid\nexit\n",
        passwords={"ada": "secret"},
        password_rounds=1000,
    )
    assert out == (
        "login: ada\nPassword: \nLogin incorrect\n"
        "login: ada\nPassword: \n"
        "$ id\nuid=1000(ada) gid=100(users) groups=100(users),50(staff)\n"
        "$ exit\nlogin: \n"
    ), out


def test_the_host_and_the_machine_agree_on_hashes():
    # Python's hashlib and the pbkdf2 crate: the same key for the same
    # salt; the machine's side is checked by every login above.
    h = password_hash("secret", salt=b"0123456789abcdef", rounds=1000)
    assert h == ("$pbkdf2-sha256$1000$MDEyMzQ1Njc4OWFiY2RlZg$" + h.rsplit("$", 1)[1])
    assert len(h.rsplit("$", 1)[1]) == 43  # 32 bytes, unpadded


# --- text that is not UTF-8, or past a byte ------------------------------------

# One tryte on the disk, 233: as a byte it begins a character and nothing
# follows it.
E_ACUTE = "\u00e9"


def disk_with(shadow: str | None = None, etc_init: str = "login\n", **users):
    """bin_disk with ada and her password `secret`, and a line more, or
    None for a directory in its place, in /etc/shadow."""
    users.setdefault("passwd", ADA)
    on = bin_disk(
        etc_init=etc_init,
        users=True,
        group=users.pop("group", USERS_GROUP),
        passwords={"ada": "secret"},
        **users,
    )
    made = Filesystem.load(on[0])
    if shadow is None:
        made.remove("etc/shadow")
        made.mkdir("etc/shadow")
    else:
        made.write("etc/shadow", made.read("etc/shadow") + shadow)
        made.chmod("etc/shadow", 0o600)
    made.save(on[0])
    return on


@pytest.mark.parametrize("line", [f"zo{E_ACUTE}:*:\n", ""], ids=["odd", "plain"])
def test_an_odd_line_of_shadow_lets_no_one_in(shell, line):
    out = console(
        shell, "ada\nwrong\nada\nsecret\nwhoami\nexit\n", disk=disk_with(line)
    )
    assert out == (
        "login: ada\nPassword: \nLogin incorrect\n"
        "login: ada\nPassword: \n$ whoami\nada\n$ exit\nlogin: \n"
    ), out


def test_a_shadow_that_cannot_be_read_lets_no_one_in(shell):
    # Not root either, though its password is empty: that is not known.
    out = console(shell, "ada\nsecret\nroot\n\n", disk=disk_with(None))
    assert out == (
        "login: ada\nPassword: \nLogin incorrect\n"
        "login: root\nPassword: \nLogin incorrect\nlogin: \n"
    ), out


def test_a_users_full_name_may_be_any_text(shell):
    odd = f"zo{E_ACUTE}:x:1001:100::/:/bin/sh\n"
    on = disk_with(
        "",
        etc_init="",
        passwd=odd + f"ada:x:1000:100:Ad{E_ACUTE} L:/etc:/bin/sh\n",
        group=f"caf{E_ACUTE}:x:7:\nusers:x:100:zo{E_ACUTE}\nstaff:x:50:ada\n",
    )
    out = console(shell, "su -c id ada\nsu nemo\n", disk=on)
    assert out == (
        "$ su -c id ada\n"
        "uid=1000(ada) gid=100(users) groups=100(users),50(staff)\n"
        "$ su nemo\nsu: no such user: nemo\nsh: exit 1\n$ \n"
    ), out


@pytest.mark.parametrize("pad", range(4))
def test_a_name_with_an_odd_character_is_read_whole(shell, pad):
    # passwd says whose password it changes: the first line with the id
    # names it, as it is. The character before the odd one is past a byte,
    # and pad moves where both stand.
    odd = f"{'a' * 21}\u0161{E_ACUTE}{'b' * 9}"
    lines = "#" * pad + f"\n{odd}:x:1001:100::/:/bin/sh\nzoe:x:1001:100::/:/bin/sh\n"
    out = console(shell, "su zoe\npasswd\n", etc_init="", passwd=lines)
    assert f"Changing password for {odd}\n" in out, out


def test_passwd_keeps_the_odd_lines_of_shadow(shell):
    odd = f"zo{E_ACUTE}:*:\nzo\u00e8::\n\u0161da:*:\nad\u013aa::\nn\u20ac:*:\n"
    on = disk_with(odd, etc_init="")
    out = console(shell, "passwd ada\nnew\nnew\n", disk=on)
    assert "passwd: password changed\n" in out, out
    text = Filesystem.load(on[0]).read("etc/shadow")
    assert odd in text and text.count("ada:") == 1, text


@pytest.mark.parametrize("name", ["\u0161da", "ad\u013a", "ada\u010a", "\u0261da"])
def test_a_name_with_a_character_past_a_byte_is_not_the_one_its_low_byte_spells(
    shell, name
):
    # U+0161 is 97, an a, in its low byte; U+013A a colon; U+010A a newline.
    on = disk_with("", etc_init="", passwd=f"{name}:x:0:0::/:/bin/sh\n")
    out = console(shell, "su -c id ada\nsu -c id ad\n", disk=on)
    assert out == (
        "$ su -c id ada\nsu: no such user: ada\nsh: exit 1\n"
        "$ su -c id ad\nsu: no such user: ad\nsh: exit 1\n$ \n"
    ), out


# U+0161 is one tryte, 353, and U+00E9 written as its two UTF-8 bytes is two:
# both are text to the machine's Rust, and so names that can be typed.
WIDE = "zo\u0161"
UTF8 = "zo\u00c3\u00a9"


def disk_of(name: str, shadow_line: str, pads: tuple[int, int] = (0, 0), **options):
    """A disk with user `name`, 1001. Each of pads moves the lines after it
    along in passwd and shadow."""
    passwd, shadow = ("#" * pad + "\n" for pad in pads)
    passwd += f"{name}:x:1001:100::/:/bin/sh\n"
    return disk_with(shadow + shadow_line, passwd=ADA + passwd, **options)


@pytest.mark.parametrize("pads", [(i, j) for i in range(4) for j in range(4)])
def test_a_colon_after_a_wide_character_is_seen(shell, pads):
    # A search of four trytes at a time misses it in some places: seen in
    # passwd and not in shadow, the user has no password.
    line = f"{WIDE}:{password_hash('secret', rounds=10)}:\n"
    out = console(shell, f"{WIDE}\nwrong\n", disk=disk_of(WIDE, line, pads))
    assert out == f"login: {WIDE}\nPassword: \nLogin incorrect\nlogin: \n", out


def test_an_odd_field_does_not_hide_the_password_before_it(shell):
    line = f"{UTF8}:{password_hash('secret', rounds=10)}:{E_ACUTE}\n"
    out = console(shell, f"{UTF8}\nwrong\n", disk=disk_of(UTF8, line))
    assert "Login incorrect" in out and "$ " not in out, out


def test_passwd_asks_for_the_password_before_an_odd_field(shell):
    line = f"{UTF8}:{password_hash('secret', rounds=10)}:{E_ACUTE}\n"
    on = disk_of(UTF8, line, etc_init="")
    out = console(shell, f"su {UTF8}\npasswd\nnew\nnew\n", disk=on)
    assert "Current password: " in out, out
    assert "passwd: incorrect password" in out and "changed" not in out, out


def test_passwd_changes_nothing_while_shadow_cannot_be_read(shell):
    on = disk_with(None, etc_init="")
    out = console(shell, "su ada\npasswd\nsu\nexit\n", disk=on)
    assert "passwd: cannot read /etc/shadow: is a directory\n" in out, out
    assert "New password" not in out and "su: cannot read /etc/shadow\n" in out, out


def test_a_wide_character_in_a_line_moves_none_of_its_fields(shell):
    users = "".join(
        f"u{k}:x:{1001 + k}:100:{'x' * k}\u0161:/var/empty:/sbin/nologin\n"
        for k in range(4)
    )
    typed = "".join(f"su -c id u{k}\n" for k in range(4))
    out = console(shell, typed, etc_init="", passwd=users)
    assert "uid=" not in out and "no such user" not in out, out


@pytest.mark.parametrize("pad", range(4))
def test_a_comma_after_a_wide_character_is_seen(shell, pad):
    group = "#" * pad + "\nusers:x:100:\n"
    for k in range(4):
        group += f"g{k}:x:{50 + k}:{'x' * (8 + k)}\u0161,ada,{'y' * 16}\n"
    out = console(shell, "su -c id ada\n", etc_init="", group=group)
    assert "groups=100(users),50(g0),51(g1),52(g2),53(g3)\n" in out, out


@pytest.mark.parametrize("pads", [(i, j) for i in range(4) for j in range(4)])
def test_a_name_that_is_text_in_one_place_only_keeps_its_password(shell, pads):
    # -200 is no character, but passes for one where a check of UTF-8 goes
    # four trytes at a time. zed has the same id, to become that user.
    name = "aaa~bbbb"
    line = f"{name}:{password_hash('secret', rounds=10)}:\n"
    on = disk_of(name, line, pads, etc_init="")
    made = Filesystem.load(on[0])
    made.write("etc/passwd", made.read("etc/passwd") + "zed:x:1001:100::/:/bin/sh\n")
    for path in ("etc/passwd", "etc/shadow"):
        trytes = [-200 if t == ord("~") else t for t in made.read_trytes(path)]
        made.write_trytes(path, trytes)
    made.chmod("etc/shadow", 0o600)
    made.save(on[0])
    out = console(shell, "su zed\npasswd\nnew\nnew\n", disk=on)
    assert "for zed\n" in out or "Current password: " in out, out
    assert "for zed\n" in out or "password changed" not in out, out


def test_a_hash_with_an_odd_character_opens_to_no_password(shell):
    line = f"{WIDE}:{E_ACUTE}:\n"
    out = console(shell, f"{WIDE}\n\n", disk=disk_of(WIDE, line))
    assert "Login incorrect" in out and "$ " not in out, out


# Two and three bytes in UTF-8, at the ends of each; past U+2671 a tryte is
# negative, and U+4CE2 is the last the console gives as itself.
PAST_ASCII = ["h\u00e9", "\u0080\u07ff", "\u0800x", "\u2671\u2672", "\u4ce2"]


@pytest.mark.parametrize("password", PAST_ASCII)
def test_a_password_past_ascii_is_hashed_as_utf_8(shell, password):
    # As the host hashes it, both ways: its hash opens, and passwd makes the
    # same one. A password that differs only there does not open it.
    on = bin_disk(
        etc_init="login\n",
        users=True,
        passwd=ADA,
        group=USERS_GROUP,
        passwords={"ada": password},
    )
    other = password.translate({ord(c): ord(c) - 1 for c in password if c > "~"})
    out = console(
        shell,
        f"ada\n{other}\nada\n{password}\npasswd\n{password}\n"
        f"{password}!\n{password}!\nexit\n",
        disk=on,
    )
    assert out == (
        "login: ada\nPassword: \nLogin incorrect\nlogin: ada\nPassword: \n"
        "$ passwd\nChanging password for ada\nCurrent password: \nNew password: \n"
        "Retype new password: \npasswd: password changed\n$ exit\nlogin: \n"
    ), out
    text = Filesystem.load(on[0]).read("etc/shadow")
    written = re.search(r"^ada:([^:]*)", text, re.M)[1]
    salt = written.split("$")[3]
    salt = base64.b64decode(salt.replace(".", "+") + "=" * (-len(salt) % 4))
    assert len(salt) == 16
    assert written == password_hash(password + "!", salt=salt, rounds=2000), written


def test_each_new_hash_has_a_salt_of_its_own(shell):
    on = bin_disk(etc_init="", users=True, passwd=ADA, group=USERS_GROUP)
    console(shell, "passwd ada\npw\npw\npasswd\npw\npw\n", disk=on)
    text = Filesystem.load(on[0]).read("etc/shadow")
    salts = [x.split("$")[3] for x in text.splitlines() if "$" in x]
    assert len(salts) == 2 and salts[0] != salts[1], text
    both = []
    for salt in salts:
        # Every byte is drawn, four at a time. By chance, one draw in 2^32
        # is another's, and one byte in 2^16 is 0 in both salts.
        raw = base64.b64decode(salt.replace(".", "+") + "==")
        draws = [raw[k : k + 4] for k in range(0, 16, 4)]
        assert len(set(draws)) == 4 and all(len(set(d)) > 1 for d in draws), raw
        both.append(raw)
    assert all(a or b for a, b in zip(*both, strict=True)), both


def test_the_keys_that_erase_take_back_characters(shell):
    out = console(
        shell,
        "ax\x7f\u0161\x08da\nz\u267c\x7f\x7fsecret\nexit\n"
        "zed\x15ada\nzed\x15secret\nexit\n",
        passwords={"ada": "secret"},
    )
    back = "\b \b"
    assert out == (
        f"login: ax{back}\u0161{back}da\nPassword: \n$ exit\n"
        f"login: zed{3 * back}ada\nPassword: \n$ exit\nlogin: \n"
    ), out


def test_a_prompt_left_with_ctrl_d_or_the_end_of_input(shell):
    # Ctrl-D counts on an empty line alone, and at the password only ends
    # the try.
    out = console(shell, "a\x04da\n\x04zed\n\x04\x04", passwords={"ada": "secret"})
    assert out == (
        "login: ada\nPassword: \nLogin incorrect\n"
        "login: zed\nPassword: \nLogin incorrect\nlogin: \n"
    ), out


def test_without_a_shadow_file_no_one_has_a_password(shell):
    on = disk_with("")
    made = Filesystem.load(on[0])
    made.remove("etc/shadow")
    made.save(on[0])
    out = console(shell, "ada\nwhoami\nexit\nroot\npasswd -d ada\nexit\n", disk=on)
    assert out == (
        "login: ada\n$ whoami\nada\n$ exit\n"
        "login: root\n$ passwd -d ada\npasswd: password changed\n$ exit\nlogin: \n"
    ), out
    assert Filesystem.load(on[0]).read("etc/shadow") == "ada:\n"


@pytest.mark.parametrize(
    ("before", "after"),
    [
        (
            "#c\nroot::1:2\nada:x:7:8:9\nada:y\nada",
            "#c\nroot::1:2\nada::7:8:9\nada:y\nada\n",
        ),
        ("adam:x\nxada:x", "adam:x\nxada:x\nada:\n"),
        ("root::\r\nada:x\r\n\n", "root::\r\nada:\n\n"),
        ("ada", "ada:\n"),
    ],
    ids=["first", "none", "return", "bare"],
)
def test_passwd_changes_one_line_of_shadow(shell, before, after):
    on = disk_with("", etc_init="")
    made = Filesystem.load(on[0])
    made.write("etc/shadow", before)
    made.save(on[0])
    out = console(shell, "passwd -d ada\n", disk=on)
    assert "passwd: password changed\n" in out, out
    assert Filesystem.load(on[0]).read("etc/shadow") == after


def test_lines_that_end_with_a_return_read_as_the_others(shell):
    on = disk_with(
        "",
        passwd=ADA.replace("\n", "\r\n"),
        group=USERS_GROUP.replace("\n", "\r\n"),
    )
    made = Filesystem.load(on[0])
    # Nothing between the hash and the return, and an empty line first.
    text = made.read("etc/shadow").replace(":\n", "\n")
    assert "root:\n" in text and re.search("^ada:[^:\n]+\n", text, re.M), text
    made.write("etc/shadow", "\n" + text.replace("\n", "\r\n"))
    made.write("etc/passwd", "\n" + made.read("etc/passwd"))
    made.chmod("etc/shadow", 0o600)
    made.save(on[0])
    out = console(shell, "ada\nsecret\necho $SHELL.\nid\nexit\nroot\nexit\n", disk=on)
    assert out == (
        "login: ada\nPassword: \n$ echo $SHELL.\n/bin/sh.\n"
        "$ id\nuid=1000(ada) gid=100(users) groups=100(users),50(staff)\n$ exit\n"
        "login: root\n$ exit\nlogin: \n"
    ), out


WHOLE = password_hash("secret", salt=b"0123456789abcdef", rounds=5)


@pytest.mark.parametrize(
    "hash",
    [
        "$pbkdf2-sha256$0$MDEy$" + "A" * 43,  # no rounds
        "$pbkdf2-sha256$5$MDEy$MDEy",  # a key too short
        "$pbkdf2-sha256$5$MDEy",  # none
        "$pbkdf2-sha256$x$MDEy$" + "A" * 43,
        WHOLE + "$",
        WHOLE[1:],
        WHOLE + "\u0161",
        "!" + WHOLE,
    ],
)
def test_what_is_no_whole_hash_opens_to_no_password(shell, hash):
    on = disk_of("eve", f"eve:{hash}\n")
    out = console(shell, "eve\nsecret\neve\n\n", disk=on)
    assert out == 2 * "login: eve\nPassword: \nLogin incorrect\n" + "login: \n", out


def test_what_they_say_to_a_wrong_command_line(shell):
    typed = {
        "su -c": 2,
        "su -x": 2,
        "su ada bob": 2,
        "su bob": 1,
        "su ''": 1,
        "su ada -c 'exit 5'": 5,
        "su -c 'kill $$' ada": 1,
        "passwd -x": 2,
        "passwd ada bob": 2,
        "passwd bob": 1,
        "login ada": 2,
        "login -s": 1,
        "login -s bob": 1,
        "su -c 'login -s ada' ada": 1,
        "su -c login ada": 1,
    }
    said = {
        "su bob": "su: no such user: bob\n",
        "su ''": "su: no such user: \n",
        "passwd bob": "passwd: no such user\n",
        "su -c login ada": "login: must be run as root\n",
    }
    usage = {
        "su": "usage: su [-c COMMAND] [NAME]\n",
        "passwd": "usage: passwd [NAME], passwd -d NAME\n",
        "login": "usage: login\n",
    }
    want = ""
    for line, code in typed.items():
        why = usage[line.split()[0]] if code == 2 else said.get(line, "")
        want += f"$ {line}\n{why}sh: exit {code}\n"
    out = console(shell, "".join(f"{line}\n" for line in typed), etc_init="")
    assert out == want + "$ \n", out


def test_a_user_with_no_home_or_shell_gets_the_usual_ones(shell):
    on = disk_with(
        "",
        etc_init="",
        passwd="eve:x:5:5:::\nzed:x:6:6::/none:/bin/none\n",
    )
    out = console(
        shell,
        "cd /etc\nsu -c 'echo $HOME $SHELL; pwd' eve\nsu zed\nlogin -s zed\n"
        "login -s eve\npwd\nexit\n",
        disk=on,
    )
    assert out == (
        "$ cd /etc\n$ su -c 'echo $HOME $SHELL; pwd' eve\n/ /bin/sh\n/etc\n"
        "$ su zed\nsu: cannot start /bin/none\nsh: exit 1\n"
        "$ login -s zed\nlogin: cannot start /bin/none\nsh: exit 1\n"
        "$ login -s eve\n$ pwd\n/\n$ exit\n$ \n"
    ), out


@pytest.mark.parametrize("own", [False, True])
def test_a_user_in_many_groups_gets_as_many_as_there_is_room_for(shell, own):
    # Their own first and once, listed in it or not, then the file's order:
    # 9 in all (NGROUPS).
    many = "".join(f"g{k}:x:{200 + k}:zed,ada\n" for k in range(12))
    group = f"users:x:100:{'ada' if own else ''}\n" + many
    out = console(shell, "su -c id ada\n", etc_init="", group=group)
    listed = "".join(f",{200 + k}(g{k})" for k in range(8))
    assert f"uid=1000(ada) gid=100(users) groups=100(users){listed}\n" in out, out


@pytest.mark.parametrize("line", ["eve:\r:1:2", "eve:\r:", "eve\neve:*"])
def test_only_an_empty_hash_is_no_password(shell, line):
    # A return ends a line, not a field; a line with no colon has no hash.
    out = console(shell, "eve\n\nid\n\n", disk=disk_of("eve", line + "\n"))
    assert "Login incorrect" in out and "$ " not in out, out


def test_become_leaves_no_saved_id_of_root(shell):
    out = console(
        shell,
        "ada\nregain\nexit\nroot\nsu -c regain ada\nexit\n",
        programs=(REGAIN,),
    )
    assert out.count("gid gone, uid gone\n") == 2, out


def test_passwd_leaves_shadow_roots_to_read_whatever_the_umask(shell):
    on = disk_with("", etc_init="")
    out = console(shell, "umask 777\npasswd -d ada\nls -l /etc/shadow\n", disk=on)
    assert "passwd: password changed\n" in out, out
    assert re.search(r"^-rw------- .*shadow$", out, re.M), out


def test_a_new_password_is_not_empty(shell):
    out = console(shell, "passwd ada\n\n\n", etc_init="")
    assert "New password: \npasswd: a password cannot be empty" in out, out
    assert "changed" not in out, out


def test_ctrl_c_drops_what_was_typed(shell):
    out = console(
        shell, "ada\x03ada\nsecret\x03ada\nsecret\nexit\n", passwords={"ada": "secret"}
    )
    assert out == (
        "login: ada\nlogin: ada\nPassword: \nLogin incorrect\n"
        "login: ada\nPassword: \n$ exit\nlogin: \n"
    ), out


def test_a_session_starts_at_the_root_without_a_home(shell):
    out = console(
        shell,
        "cd /etc\nlogin -s ned\npwd\necho $USER $LOGNAME $HOME\nexit\n",
        etc_init="",
        passwd="ned:x:6:6::/none:/bin/sh\n",
    )
    assert "$ pwd\n/\n$ echo $USER $LOGNAME $HOME\nned ned /none\n" in out, out


def test_passwds_at_once_each_make_their_change(shell):
    # Each reads /etc/shadow, changes a line and puts it back: without a lock
    # one that read before another wrote undoes the other's change. It is a
    # race, which [1hart] may miss.
    names = ["ann", "bob", "cat", "dan", "eve"]
    on = disk_with("".join(f"{name}:*:1\n" for name in names), etc_init="")
    made = Filesystem.load(on[0])
    made.write(
        "etc/passwd",
        made.read("etc/passwd")
        + "".join(f"{name}:x:{2000 + i}:100::/:\n" for i, name in enumerate(names)),
    )
    made.save(on[0])
    before = made.read("etc/shadow")
    assert before.count(":*:1\n") == 5, before
    typed = "".join(f"passwd -d {name} &\n" for name in names) + "wait\nls /etc\n"
    out = console(shell, typed, disk=on)
    assert out.count("password changed") == 5, out
    assert "shadow." not in out.split("ls /etc\n")[1], out
    assert Filesystem.load(on[0]).read("etc/shadow") == before.replace(":*:1", "::1")


def test_the_lock_is_kept_until_the_rename(shell):
    # /etc/shadow is held, so the first passwd has written its file and waits
    # to rename it when the second comes. Were the file closed by then, the
    # second's, still empty, could take its place and become /etc/shadow.
    on = disk_with(
        "ann:*:1\nbob:*:1\n",
        etc_init="",
        passwd=ADA + "ann:x:2000:100::/:\nbob:x:2001:100::/:\n",
    )
    before = Filesystem.load(on[0]).read("etc/shadow")
    out = console(
        shell,
        "sleep 500ms </etc/shadow &\npasswd -d ann &\npasswd -d bob &\nwait\n",
        disk=on,
    )
    assert out.count("password changed") == 2, out
    assert Filesystem.load(on[0]).read("etc/shadow") == before.replace(":*:1", "::1")


@pytest.mark.parametrize("held", [">/etc/shadow.lock", "</etc/shadow"])
def test_passwd_waits_for_another_to_be_done(shell, held):
    # A passwd has the lock open while it works, and login /etc/shadow while
    # it reads.
    on = disk_with("", etc_init="")
    out = console(shell, f"sleep 500ms {held} &\npasswd -d ada\nls /etc\n", disk=on)
    assert "passwd: password changed\n" in out, out
    assert "shadow." not in out.split("ls /etc\n")[1], out
    assert "ada::" in Filesystem.load(on[0]).read("etc/shadow")


@pytest.mark.parametrize("held", [">/etc/shadow.lock", "</etc/shadow"])
def test_passwd_does_not_wait_for_ever(shell, held):
    on = disk_with("", etc_init="")
    before = Filesystem.load(on[0]).read("etc/shadow")
    typed = f"sleep 1000s {held} &\npasswd -d ada\nls /etc\nkill $!\n"
    out = console(shell, typed, disk=on)
    assert "passwd: cannot write /etc/shadow: busy\n" in out, out
    # It leaves no file of its own, and what the other has.
    assert out.split("ls /etc\n")[1].count("shadow.") == held.count("lock"), out
    assert Filesystem.load(on[0]).read("etc/shadow") == before


def test_a_lock_whose_holder_was_killed_is_free(shell):
    # What a killed passwd leaves, here for anyone to read, is none of the
    # new /etc/shadow, nor are its permissions.
    on = disk_with("", etc_init="")
    out = console(
        shell,
        "sleep 1000s >/etc/shadow.lock &\nkill $!\nwait\n"
        "echo old:: >/etc/shadow.lock\nls -l /etc/shadow.lock\n"
        "passwd -d ada\nls -l /etc\n",
        disk=on,
    )
    assert re.search(r"^-rw-r--r-- .*shadow.lock$", out, re.M), out
    assert "passwd: password changed\n" in out, out
    listed = out.split("password changed\n")[1]
    assert re.search(r"^-rw------- .*shadow$", listed, re.M), out
    assert "shadow." not in listed, out
    after = Filesystem.load(on[0]).read("etc/shadow")
    assert after.startswith("root::\n") and "ada::" in after and "old" not in after
