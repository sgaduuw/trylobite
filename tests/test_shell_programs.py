"""Programs the shell runs together: tee and xargs, and httpd with fetch
reading the URL it says."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem, L

NOTES = "hello notes\n"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, disk=None, link=None, max_steps=60_000_000, clock=None):
    """What the shell said to typed, the kernel's messages left out."""
    disk = disk or bin_disk(notes=NOTES)
    result = run_image(
        shell, input=typed, disk=disk, link=link, max_steps=max_steps, clock=clock
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_tee_copies_to_files_too(shell):
    disk = bin_disk(notes=NOTES)
    out = session(
        shell,
        "echo hi | tee t1 t2\necho more | tee -a t2 /nodir/x\ncat t1\n",
        disk,
    )
    assert out == (
        "$ echo hi | tee t1 t2\nhi\n"
        "$ echo more | tee -a t2 /nodir/x\n"
        "tee: /nodir/x: no such file or directory\nmore\nsh: exit 1\n"
        "$ cat t1\nhi\n$ \n"
    )
    assert Filesystem.load(disk[0]).read("t2") == "hi\nmore\n"


def test_xargs_runs_a_command_on_the_words_it_reads(shell):
    # 100 words of 9 letters take 1,000 trytes as arguments, well within
    # ARG_MAX (59,049), so echo runs once for all of them.
    words = " ".join(f"word{k:05}" for k in range(100))
    disk = bin_disk(notes=NOTES, words=words + "\n", empty="")
    out = session(
        shell,
        "echo a b  c | xargs echo x\nxargs < words | wc\n"
        "xargs echo nothing < empty\nxargs nosuch < notes\n"
        "echo 3 | xargs fail\n",
        disk,
    )
    assert out == (
        "$ echo a b  c | xargs echo x\nx a b c\n"
        "$ xargs < words | wc\n1 100 1000\n"
        "$ xargs echo nothing < empty\nnothing\n"
        "$ xargs nosuch < notes\nxargs: nosuch: no such file or directory\n"
        "sh: exit 127\n"
        "$ echo 3 | xargs fail\nsh: exit 123\n$ \n"
    )


def test_xargs_runs_the_command_as_often_as_its_words_need(shell):
    # 9,000 words of 9 letters are 90,000 trytes: more than ARG_MAX takes
    # with echo's 5, so two lines. A word that never fits is refused.
    most = (L["ARG_MAX"] - len("echo ")) // 10
    words = [f"word{k:05}" for k in range(9000)]
    disk = bin_disk(words=" ".join(words), huge="x" * L["ARG_MAX"])
    out = session(shell, "xargs < words > out\nxargs < huge\n", disk)
    assert out == (
        "$ xargs < words > out\n"
        "$ xargs < huge\nxargs: echo: invalid argument\nsh: exit 127\n$ \n"
    )
    assert Filesystem.load(disk[0]).read("out") == (
        " ".join(words[:most]) + "\n" + " ".join(words[most:]) + "\n"
    )


def test_xargs_splits_at_any_space_and_keeps_every_character(shell):
    disk = bin_disk(odd="  a\tb\x0cc\r\n\n \u20ac2 \xe9\x0bd ", spaces=" \n ")
    out = session(shell, "xargs echo < odd > out\nxargs echo x < spaces\n", disk)
    assert out == "$ xargs echo < odd > out\n$ xargs echo x < spaces\nx\n$ \n"
    assert Filesystem.load(disk[0]).read("out") == "a b c \u20ac2 \xe9\x0bd\n"


def test_xargs_finds_its_command_as_the_shell_does(shell):
    # A name in PATH's directories in turn, an empty one the current one;
    # /bin:/sbin with no PATH; a file that may not be run ends it.
    out = session(
        shell,
        "PATH=/nope:/bin/\nxargs echo < notes\nPATH=/notes:/bin\nxargs echo < notes\n"
        "PATH=/nope\n/bin/xargs echo < notes\n/bin/xargs /bin/echo < notes\n"
        "cd /bin\nPATH=:/nope\n./xargs echo < /notes\ncd /\n"
        "PATH=:/bin\nxargs notes < notes\nunset PATH\n/bin/xargs echo < notes\n",
    )
    said = [line for line in out.splitlines() if not line.startswith("$ ")]
    assert said == [
        "hello notes",
        "hello notes",
        "xargs: echo: no such file or directory",
        "sh: exit 127",
        "hello notes",
        "hello notes",
        "xargs: notes: permission denied",
        "sh: exit 127",
        "hello notes",
    ], out


def test_httpd_serves_files_that_fetch_gets(shell):
    # httpd says its URL and closes standard output; fetch - reads it,
    # by which time httpd listens. It serves /var/www (tests/test_httpd.py
    # has the rest of what it does).
    disk = bin_disk()
    made = Filesystem.load(disk[0])
    made.mkdir("var")
    made.mkdir("var/www")
    made.write("var/www/index.html", NOTES)
    made.utimes("var/www/index.html", 1_800_000_000, 1_800_000_000)
    made.save(disk[0])
    out = session(
        shell,
        "httpd -n 1 | fetch -\nhttpd -n 1 -p 8080 | fetch -i -\n"
        "httpd -n 1 -p 8080 | { read u; fetch ${u}nope; }\n"
        "fetch http://10.0.0.2:9/\nfetch ftp://x\nhttpd -p 0\nhttpd notes\n",
        disk,
        link="loop",
        clock=1_700_000_000,  # before 2026: no Date
    )
    assert out == (
        "$ httpd -n 1 | fetch -\n"
        'httpd: 10.0.0.2:49152 - - - "GET / HTTP/1.0" 200 12 "-" "trylobite-fetch" '
        "host=10.0.0.2:80 fwd=-\n"
        f"{NOTES}"
        "$ httpd -n 1 -p 8080 | fetch -i -\n"
        'httpd: 10.0.0.2:49153 - - - "GET / HTTP/1.0" 200 12 "-" "trylobite-fetch" '
        "host=10.0.0.2:8080 fwd=-\n"
        "HTTP/1.1 200 OK\nContent-Type: text/html; charset=utf-8\n"
        "Content-Length: 12\nLast-Modified: Fri, 15 Jan 2027 08:00:00 GMT\n"
        f"Connection: close\n\n{NOTES}"
        "$ httpd -n 1 -p 8080 | { read u; fetch ${u}nope; }\n"
        'httpd: 10.0.0.2:49154 - - - "GET /nope HTTP/1.0" 404 10 "-" "trylobite-fetch" '
        "host=10.0.0.2:8080 fwd=-\n"
        "not found\nfetch: http://10.0.0.2:8080/nope: 404 Not Found\nsh: exit 1\n"
        "$ fetch http://10.0.0.2:9/\n"
        "fetch: http://10.0.0.2:9/: connection refused\nsh: exit 1\n"
        "$ fetch ftp://x\nfetch: ftp://x: only http:// URLs\nsh: exit 1\n"
        "$ httpd -p 0\nusage: httpd [-n COUNT] [-p PORT]\nsh: exit 2\n"
        "$ httpd notes\nusage: httpd [-n COUNT] [-p PORT]\nsh: exit 2\n$ \n"
    )


def test_an_error_past_a_line_still_ends_its_line(shell):
    # $x$x$x is 600 bytes, past what a Line holds (#223); the shell's own
    # input line is shorter, so the argument comes from expansion.
    x = "x" * 200
    out = session(
        shell,
        f"x={x}\nfetch ftp://$x$x$x\n/bin/kill -$x$x$x\n"
        f"echo a | tee $x$x$x\necho a | xargs $x$x$x\nvi $x$x$x\n",
    )
    lines = out.splitlines()
    for report in ("sh: exit 1", "sh: exit 2", "sh: exit 127"):
        assert report in lines, out
    assert lines.count("sh: exit 1") == 3, out  # fetch, tee, vi
