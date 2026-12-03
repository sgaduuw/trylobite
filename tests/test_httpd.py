"""httpd (sbin/httpd.rs): static files from a document root over HTTP/1.0,
with content types, index files, redirects for directories, HEAD, 304s
and files streamed in pieces, as nc sees its replies on a looped link.
Each test's requests are text files of the disk; nc's replies and
httpd's log go to files that the test reads back from the disk."""

import re
from email.utils import formatdate

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem

PORT = 8080
NO_CLOCK = 1_700_000_000  # 2023: before tryhttp's CLOCK_SET, so no Date
MTIME = 1_800_000_000  # every file's modification time
LAST_MODIFIED = formatdate(MTIME, usegmt=True)  # Fri, 15 Jan 2027 08:00:00 GMT
INDEX = "<h1>trylobite</h1>\n"
FILES = {"index.html": INDEX, "logo.png": "not really a png\n", "README": "read me\n"}
IMF_FIXDATE = re.compile(
    r"(Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d\d "
    r"(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{4} \d\d:\d\d:\d\d GMT"
)


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def get(path: str, method: str = "GET", headers: str = "") -> str:
    """A request's text, CRLF line ends."""
    return f"{method} {path} HTTP/1.0\r\n{headers}\r\n"


def www_disk(files: dict[str, str], dirs=(), modes=None, requests=(), **kwargs):
    """bin_disk with /var/www (and its dirs) holding files, each modified
    at MTIME, modes changing some, and each request at /reqN, N from 1."""
    disk = bin_disk(**kwargs)
    made = Filesystem.load(disk[0])
    made.mkdir("var")
    made.mkdir("var/www")
    for d in dirs:
        made.mkdir(f"var/www/{d}")
    for path, text in files.items():
        made.write(f"var/www/{path}", text)
        made.utimes(f"var/www/{path}", MTIME, MTIME)
    for path, mode in (modes or {}).items():
        made.chmod(f"var/www/{path}", mode)
    for n, text in enumerate(requests, 1):
        made.write(f"req{n}", text)
    made.save(disk[0])
    return disk


def serve(
    shell,
    disk,
    n: int,
    typed: str = "",
    httpd: str = "httpd {}",
    clock: int = NO_CLOCK,
    **kwargs,
) -> tuple[list[str], str, Filesystem]:
    """Run httpd for n requests, /req1 to /reqN sent one after another by
    nc, each reply to /repN; then what was typed after. httpd is the
    command, {} where its options go. The replies, httpd's standard
    error and the disk as the run left it."""
    numbers = " ".join(str(i) for i in range(1, n + 1))
    sends = f"for i in {numbers}; do nc 10.0.0.2 {PORT} < req$i > rep$i; done"
    command = httpd.format(f"-n {n} -p {PORT}")
    line = f"{command} 2> log | {{ read url; {sends}; }}\n"
    kwargs.setdefault("max_steps", 120_000_000)
    result = run_image(
        shell, input=line + typed, disk=disk, link="loop", clock=clock, **kwargs
    )
    assert result.exit_code == 0, result.console
    made = Filesystem.load(disk[0])
    replies = [made.read(f"rep{i}") for i in range(1, n + 1)]
    return replies, made.read("log"), made


def parse(reply: str) -> tuple[str, list[tuple[str, str]], str]:
    """A reply's status line, its headers in order, and its body."""
    head, sep, body = reply.partition("\r\n\r\n")
    assert sep, reply
    status, *lines = head.split("\r\n")
    return status, [tuple(x.split(": ", 1)) for x in lines], body


def test_httpd_serves_index_and_types(shell):
    disk = www_disk(FILES, requests=[get("/"), get("/logo.png"), get("/README")])
    replies, log, _ = serve(shell, disk, 3)
    assert replies[0] == (
        "HTTP/1.0 200 OK\r\n"
        "Content-Type: text/html; charset=utf-8\r\n"
        f"Content-Length: {len(INDEX)}\r\n"
        f"Last-Modified: {LAST_MODIFIED}\r\n"
        "Connection: close\r\n"
        "\r\n"
        f"{INDEX}"
    )
    types = [dict(parse(r)[1])["Content-Type"] for r in replies]
    assert types == [
        "text/html; charset=utf-8",
        "image/png",
        "application/octet-stream",
    ]
    for r in replies:
        status, headers, _ = parse(r)
        assert status == "HTTP/1.0 200 OK"
        assert dict(headers)["Connection"] == "close"
        assert IMF_FIXDATE.fullmatch(dict(headers)["Last-Modified"])
    assert parse(replies[2])[2] == "read me\n"
    assert log == (
        f'httpd: 10.0.0.2:49152 - "GET / HTTP/1.0" 200 {len(INDEX)}\n'
        'httpd: 10.0.0.2:49153 - "GET /logo.png HTTP/1.0" 200 17\n'
        'httpd: 10.0.0.2:49154 - "GET /README HTTP/1.0" 200 8\n'
    )


def test_httpd_redirects_a_directory(shell):
    disk = www_disk(
        {**FILES, "docs/index.html": "docs\n"},
        dirs=("docs",),
        requests=[get("/docs?x=1"), get("//docs"), get("/docs/")],
    )
    replies, _, _ = serve(shell, disk, 3)
    for r, location in zip(replies[:2], ["/docs/?x=1", "/docs/"], strict=True):
        status, headers, body = parse(r)
        assert status == "HTTP/1.0 301 Moved Permanently"
        assert headers == [
            ("Content-Type", "text/plain; charset=utf-8"),
            ("Content-Length", "18"),
            ("Location", location),
            ("Connection", "close"),
        ]
        assert body == "moved permanently\n"
    assert parse(replies[2])[2] == "docs\n"


def test_httpd_refuses_traversal(shell):
    disk = www_disk(
        FILES,
        users=True,
        requests=[
            get("/../etc/passwd"),
            get("/%2e%2e/etc/passwd"),
            get("/a%2f..%2f..%2fetc/passwd"),
        ],
    )
    replies, _, made = serve(shell, disk, 3)
    assert "root:" in made.read("etc/passwd")  # precondition: there to steal
    for r in replies:
        status, _, body = parse(r)
        assert status == "HTTP/1.0 400 Bad Request"
        assert body == "bad request\n"
        assert "root:" not in r


def _as_httpd(fs: Filesystem) -> None:
    """Give _httpd a shell, so that su can run httpd as it."""
    passwd = fs.read("etc/passwd")
    given = re.sub(r"^(_httpd:.*):/sbin/nologin$", r"\1:/bin/sh", passwd, flags=re.M)
    assert given != passwd
    fs.write("etc/passwd", given)


def test_httpd_statuses(shell):
    big_head = "GET / HTTP/1.0\r\nX: " + "a" * 5_000 + "\r\n\r\n"
    disk = www_disk(
        {**FILES, "secret": "root's alone\n"},
        dirs=("empty",),
        modes={"secret": 0o600},
        users=True,
        requests=[
            get("/nope"),
            get("/empty/"),
            get("/secret"),
            get("/", method="POST"),
            get("/", method="HEAD"),
            "GET\r\n\r\n",
            big_head,
            get("/index.html/x"),
            get("/"),
        ],
    )
    made = Filesystem.load(disk[0])
    _as_httpd(made)
    made.save(disk[0])
    replies, log, _ = serve(shell, disk, 9, httpd="su -c 'httpd {}' _httpd")
    statuses = [parse(r)[0] for r in replies]
    assert statuses == [
        "HTTP/1.0 404 Not Found",
        "HTTP/1.0 403 Forbidden",
        "HTTP/1.0 403 Forbidden",
        "HTTP/1.0 405 Method Not Allowed",
        "HTTP/1.0 200 OK",
        "HTTP/1.0 400 Bad Request",
        "HTTP/1.0 431 Request Header Fields Too Large",
        "HTTP/1.0 404 Not Found",
        "HTTP/1.0 200 OK",
    ]
    assert parse(replies[0])[2] == "not found\n"
    assert parse(replies[2])[2] == "forbidden\n"
    assert parse(replies[6])[2] == "request header fields too large\n"
    _, headers, body = parse(replies[3])
    assert ("Allow", "GET, HEAD") in headers and body == "method not allowed\n"
    _, head_headers, head_body = parse(replies[4])
    _, get_headers, _ = parse(replies[8])
    assert head_headers == get_headers and head_body == ""
    assert '"HEAD / HTTP/1.0" 200 0\n' in log
    assert '"GET" 400 12\n' in log


def test_httpd_not_modified(shell):
    day_before = formatdate(MTIME - 86_400, usegmt=True)
    disk = www_disk(
        FILES,
        requests=[
            get("/README", headers=f"If-Modified-Since: {LAST_MODIFIED}\r\n"),
            get("/README", headers=f"If-Modified-Since: {day_before}\r\n"),
            get("/README", headers="If-Modified-Since: garbage\r\n"),
        ],
    )
    replies, _, _ = serve(shell, disk, 3)
    assert replies[0] == (
        "HTTP/1.0 304 Not Modified\r\n"
        f"Last-Modified: {LAST_MODIFIED}\r\n"
        "Connection: close\r\n"
        "\r\n"
    )
    for r in replies[1:]:
        assert parse(r)[0] == "HTTP/1.0 200 OK" and parse(r)[2] == "read me\n"


# The smallest machine the streaming session runs on (measured
# 2026-12-03: at 148 pages a program of its pipeline cannot start), and
# a file of 408,000 bytes, more than all the memory free on it before
# httpd starts.
SMALL_RAM_PAGES = 149
BIG = "".join(f"line {i:06d}\n" for i in range(34_000))


def test_httpd_streams_a_file_bigger_than_its_heap(shell):
    disk = www_disk({**FILES, "big": BIG}, requests=[get("/big")], blocks=200)
    replies, _, made = serve(
        shell,
        disk,
        1,
        typed="free > mem\n",
        ram_pages=SMALL_RAM_PAGES,
        max_steps=300_000_000,
    )
    free = int(re.search(r"trytes: +\d+ +\d+ +(\d+)", made.read("mem")).group(1))
    assert len(BIG) > free  # precondition: no heap could hold it
    status, headers, body = parse(replies[0])
    assert status == "HTTP/1.0 200 OK"
    assert dict(headers)["Content-Length"] == str(len(BIG))
    assert len(body) == len(BIG) and body == BIG


def test_httpd_serves_after_a_short_file(shell):
    big = "".join(f"line {i:06d}\n" for i in range(20_000))  # 240,000 bytes
    disk = www_disk({**FILES, "big": big}, requests=[get("/big"), get("/")], blocks=200)
    # The first client reads one line, then head ends and nc with it,
    # closing the connection while httpd is still sending.
    sends = (
        f"nc 10.0.0.2 {PORT} < req1 | head -n 1 > rep1; "
        f"nc 10.0.0.2 {PORT} < req2 > rep2"
    )
    result = run_image(
        shell,
        input=f"httpd -n 2 -p {PORT} 2> log | {{ read url; {sends}; }}\n",
        disk=disk,
        link="loop",
        clock=NO_CLOCK,
        max_steps=200_000_000,
    )
    assert result.exit_code == 0, result.console
    made = Filesystem.load(disk[0])
    assert made.read("rep1") == "HTTP/1.0 200 OK\r\n"
    assert parse(made.read("rep2"))[2] == INDEX
    # The first send failed part way, which httpd logged and went on.
    assert made.read("log") == (
        "httpd: 10.0.0.2:49152: connection reset\n"
        f'httpd: 10.0.0.2:49153 - "GET / HTTP/1.0" 200 {len(INDEX)}\n'
    )


def test_httpd_no_date_without_a_clock(shell):
    requests = [get("/"), get("/nope")]
    replies, _, _ = serve(shell, www_disk(FILES, requests=requests), 2)
    for r in replies:
        assert "Date:" not in r
    # With the clock set (2027), every reply has one, first after the
    # status line.
    replies, _, _ = serve(shell, www_disk(FILES, requests=requests), 2, clock=MTIME)
    for r in replies:
        name, value = parse(r)[1][0]
        assert name == "Date" and IMF_FIXDATE.fullmatch(value), r
        assert " 2027 " in value, r


def test_httpd_refuses_a_missing_root(shell):
    disk = bin_disk()
    result = run_image(
        shell,
        input="httpd -n 1\nmkdir /var\nwrite /var/www x\nhttpd -n 1\n",
        disk=disk,
        clock=NO_CLOCK,
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out == (
        "$ httpd -n 1\n"
        "httpd: /var/www: no such file or directory\nsh: exit 1\n"
        "$ mkdir /var\n"
        "$ write /var/www x\n"
        "$ httpd -n 1\n"
        "httpd: /var/www: not a directory\nsh: exit 1\n"
        "$ \n"
    )


def test_httpd_logs_control_characters_escaped(shell):
    # A request line or host holding a CR or other control byte cannot
    # make a log line of its own, nor end its quotes.
    disk = www_disk(
        FILES,
        requests=[
            'GET /a\rhttpd:\x1b[2J"x HTTP/1.0\r\nHost: x\x01"y\r\n\r\n',
            get("/", headers="Host:\r\n"),
        ],
    )
    _, log, _ = serve(shell, disk, 2)
    assert log == (
        "httpd: 10.0.0.2:49152 x\\x01\\x22y "
        '"GET /a\\x0dhttpd:\\x1b[2J\\x22x HTTP/1.0" 404 10\n'
        f'httpd: 10.0.0.2:49153 - "GET / HTTP/1.0" 200 {len(INDEX)}\n'
    )


def test_httpd_logs_a_long_decoded_name_escaped(shell):
    # A name past PATH_MAX is an error httpd logs with its path (a 500);
    # decoded from %0a, that path must not start a log line of its own.
    forged = 'httpd: 10.0.0.9:1 - "GET /admin HTTP/1.0" 200 1'
    name = "a%0A" + forged.replace(" ", "%20").replace('"', "%22") + "%0A" + "b" * 250
    disk = www_disk(FILES, requests=[get(f"/{name}")])
    _, log, _ = serve(shell, disk, 1)
    assert not any(line.startswith("httpd: 10.0.0.9") for line in log.splitlines()), log
