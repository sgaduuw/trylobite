"""httpd (sbin/httpd/main.tst): static files from a document root over HTTP/1.1,
with content types, index files, redirects for directories, HEAD, 304s
and files streamed in pieces, as nc sees its replies on a looped link;
and as svcd runs it from its service file: vhosts, a refused config,
the shipped page. Each test's requests are text files of the disk; nc's
replies, and httpd's log when the shell runs it, go to files that the
test reads back from the disk (under svcd the log is on the console, on
the disks that start no logd)."""

import re
from email.utils import formatdate

import pytest

from tests import tcp_peer
from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_svctl import output_of
from tools.fs import Filesystem, L, main, put_shipped

PORT = 8080
NO_CLOCK = 1_700_000_000  # 2023: before CLOCK_SET (sbin/httpd/date.tst), so no Date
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


def www_disk(
    files: dict[str, str], dirs=(), modes=None, requests=(), roots=None, **kwargs
):
    """bin_disk with /var/www (and its dirs) holding files, each modified
    at MTIME, modes changing some, other roots (path to files) made the
    same way, and each request at /reqN, N from 1."""
    disk = bin_disk(**kwargs)
    made = Filesystem.load(disk[0])
    for root, held in {"/var/www": files, **(roots or {})}.items():
        parts = root.strip("/").split("/")
        for i in range(1, len(parts) + 1):
            if made.lookup("/".join(parts[:i])) is None:
                made.mkdir("/".join(parts[:i]))
        for d in dirs if root == "/var/www" else ():
            made.mkdir(f"{root}/{d}")
        for path, text in held.items():
            made.write(f"{root}/{path}", text)
            made.utimes(f"{root}/{path}", MTIME, MTIME)
    for path, mode in (modes or {}).items():
        made.chmod(f"var/www/{path}", mode)
    for n, text in enumerate(requests, 1):
        made.write(f"req{n}", text)
    made.save(disk[0])
    return disk


def sends(n: int) -> str:
    """The shell loop that sends /req1 to /reqN to httpd, one after
    another, each reply to /repN."""
    numbers = " ".join(str(i) for i in range(1, n + 1))
    return f"for i in {numbers}; do nc 10.0.0.2 {PORT} < req$i > rep$i; done"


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
    command = httpd.format(f"-n {n} -p {PORT}")
    line = f"{command} 2> log | {{ read url; {sends(n)}; }}\n"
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
        "HTTP/1.1 200 OK\r\n"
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
        assert status == "HTTP/1.1 200 OK"
        assert dict(headers)["Connection"] == "close"
        assert IMF_FIXDATE.fullmatch(dict(headers)["Last-Modified"])
    assert parse(replies[2])[2] == "read me\n"
    assert log == (
        f'httpd: 10.0.0.2:49152 - - - "GET / HTTP/1.0" 200 {len(INDEX)} '
        '"-" "-" host=- fwd=-\n'
        'httpd: 10.0.0.2:49153 - - - "GET /logo.png HTTP/1.0" 200 17 "-" "-" '
        "host=- fwd=-\n"
        'httpd: 10.0.0.2:49154 - - - "GET /README HTTP/1.0" 200 8 "-" "-" '
        "host=- fwd=-\n"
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
        assert status == "HTTP/1.1 301 Moved Permanently"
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
        assert status == "HTTP/1.1 400 Bad Request"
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
        "HTTP/1.1 404 Not Found",
        "HTTP/1.1 403 Forbidden",
        "HTTP/1.1 403 Forbidden",
        "HTTP/1.1 405 Method Not Allowed",
        "HTTP/1.1 200 OK",
        "HTTP/1.1 400 Bad Request",
        "HTTP/1.1 431 Request Header Fields Too Large",
        "HTTP/1.1 404 Not Found",
        "HTTP/1.1 200 OK",
    ]
    assert parse(replies[0])[2] == "not found\n"
    assert parse(replies[2])[2] == "forbidden\n"
    assert parse(replies[6])[2] == "request header fields too large\n"
    _, headers, body = parse(replies[3])
    assert ("Allow", "GET, HEAD") in headers and body == "method not allowed\n"
    _, head_headers, head_body = parse(replies[4])
    _, get_headers, _ = parse(replies[8])
    assert head_headers == get_headers and head_body == ""
    assert '"HEAD / HTTP/1.0" 200 - "-" "-" host=- fwd=-\n' in log  # CLF's %b: no bytes
    assert '"GET" 400 12 "-" "-" host=- fwd=-\n' in log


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
        "HTTP/1.1 304 Not Modified\r\n"
        f"Last-Modified: {LAST_MODIFIED}\r\n"
        "Connection: close\r\n"
        "\r\n"
    )
    for r in replies[1:]:
        assert parse(r)[0] == "HTTP/1.1 200 OK" and parse(r)[2] == "read me\n"


# A machine the streaming session runs on with little to spare, counted
# from where the program images start: 141 pages was the smallest with
# the assembly IP server (measured 2026-12-03, P_PROG0 8), and the Rust
# one takes 17 more, its image's second page twice, a stack page, and its
# heap with the buffers of two connections, nc's end and httpd's
# (tests/kernel.py's ipd_pages); httpd's threads, one worker's stack and
# the logger's, 6,561 trytes each from its heap; and a file of 408,000
# bytes, more than all the memory free on it before httpd starts. ipd's
# send ring takes 4, its two windows, its sender's stack and its record.
# 151 was the smallest that worked, and 150 failed (measured 2026-12-31).
SMALL_RAM_PAGES = L["P_PROG0"] + 154
BIG = "".join(f"line {i:06d}\n" for i in range(34_000))


def test_httpd_streams_a_file_bigger_than_its_heap(shell):
    disk = www_disk({**FILES, "big": BIG}, requests=[get("/big")], blocks=200)
    replies, _, made = serve(
        shell,
        disk,
        1,
        typed="free > mem\n",
        httpd="workers=1 httpd {}",
        ram_pages=SMALL_RAM_PAGES,
        max_steps=300_000_000,
    )
    free = int(re.search(r"trytes: +\d+ +\d+ +(\d+)", made.read("mem")).group(1))
    assert len(BIG) > free  # precondition: no heap could hold it
    status, headers, body = parse(replies[0])
    assert status == "HTTP/1.1 200 OK"
    assert dict(headers)["Content-Length"] == str(len(BIG))
    assert len(body) == len(BIG) and body == BIG


def test_httpd_answers_503_when_the_first_read_runs_out_of_memory(shell):
    # Before #233 the head went out first: the client got 200 and a
    # Content-Length, then a closed connection and no body. Now the first
    # piece is read before the head, so its failure is the status. The
    # file is a device whose reads all fail as fsd's do when it has no
    # page for a window (tests/nomemd.s): starving the machine of pages
    # instead hit that only within a page or two, which image sizes moved
    # (#305).
    disk = www_disk(
        FILES,
        requests=[get("/nomem")],
        programs=(ROOT / "tests" / "nomemd.s",),
        etc_init="pipe\nnet\nip\ndevice nomem /bin/nomemd\n",
    )
    replies, log, _ = serve(shell, disk, 1, httpd="wwwroot=/dev workers=1 httpd {}")
    status, headers, body = parse(replies[0])
    assert status == "HTTP/1.1 503 Service Unavailable", replies[0]
    assert "httpd: /dev/nomem: out of memory\n" in log, log
    assert body == "service unavailable\n"
    assert dict(headers)["Content-Length"] == str(len(body))
    assert '"GET /nomem HTTP/1.0" 503 20 ' in log, log


# A file a client that leaves after a line cannot take all of: the
# connection's rings, nc's and the pipe to head hold some of it before the
# reset reaches httpd, so a file they could hold lets every write succeed
# and nothing is cut. With 240,000 bytes httpd sent 176,661 to 215,919 of
# them before the cut, and all of them with ipd's send ring (tryst/ipd/tx.tst),
# which makes the server's end faster (measured 2026-12-25, rounds, 1 and
# 3 harts). Three times the most seen, 720,000 bytes.
CUT_FILE = "".join(f"line {i:06d}\n" for i in range(60_000))


def test_httpd_serves_after_a_short_file(shell):
    big = CUT_FILE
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
    assert made.read("rep1") == "HTTP/1.1 200 OK\r\n"
    assert parse(made.read("rep2"))[2] == INDEX
    # The first send failed part way, which httpd logged, with the bytes
    # it sent and why, and went on. Two workers log in either order.
    log = made.read("log").splitlines()
    first = 'httpd: 10.0.0.2:49152 - - - "GET /big HTTP/1.0" 200 '
    cut = [x for x in log if x.startswith(first)]
    assert len(cut) == 1, log
    sent = cut[0].removeprefix(first).split(" ")[0]
    assert sent == "-" or int(sent) < len(big), log
    assert sorted(set(log) - set(cut)) == [
        "httpd: 10.0.0.2:49152: connection reset",
        f'httpd: 10.0.0.2:49153 - - - "GET / HTTP/1.0" 200 {len(INDEX)} "-" "-" '
        "host=- fwd=-",
    ], log
    assert len(log) == 3, log


def run_line(shell, disk, line: str, max_steps: int) -> Filesystem:
    """Run one shell line against httpd on the looped link; the disk as
    the run left it. max_steps fails a run that hangs early."""
    result = run_image(
        shell,
        input=line,
        disk=disk,
        link="loop",
        clock=NO_CLOCK,
        max_steps=max_steps,
    )
    assert result.exit_code == 0, result.console
    return Filesystem.load(disk[0])


def test_httpd_serves_while_another_client_is_silent(shell):
    # Two workers. The first client connects and sends nothing for five
    # seconds (sleep's, after which nc's input ends and it closes its
    # side); the second, a second later, is answered at once. Its port
    # (one past the first's) shows that it came second, so it was served
    # while the first waited. With -n 1 the first, once it ends, is past
    # the count: closed unanswered and unlogged.
    disk = www_disk(FILES, requests=[get("/")])
    sends = (
        f"sleep 5s | nc 10.0.0.2 {PORT} > rep0 & sleep 1s; "
        f"nc 10.0.0.2 {PORT} < req1 > rep1; wait"
    )
    line = f"workers=2 httpd -n 1 -p {PORT} 2> log | {{ read url; {sends}; }}\n"
    made = run_line(shell, disk, line, max_steps=20_000_000)  # passes in 9.1M
    status, _, body = parse(made.read("rep1"))
    assert (status, body) == ("HTTP/1.1 200 OK", INDEX)
    assert made.read("rep0") == ""
    assert made.read("log") == (
        f'httpd: 10.0.0.2:49153 - - - "GET / HTTP/1.0" 200 {len(INDEX)} '
        '"-" "-" host=- fwd=-\n'
    )


def test_httpd_count_over_two_connections(shell):
    # -n 3 counts requests over every worker: two clients at once, then
    # a third; three replies, three log lines, and httpd ends with 0 once
    # its logger has written them. (sh -c keeps httpd's exit code: a pipeline
    # takes one built-in at most, here the brace group of nc's.)
    disk = www_disk(FILES, requests=[get("/"), get("/logo.png"), get("/README")])
    sends = (
        f"nc 10.0.0.2 {PORT} < req1 > rep1 & nc 10.0.0.2 {PORT} < req2 > rep2; "
        f"nc 10.0.0.2 {PORT} < req3 > rep3; wait"
    )
    httpd = f"sh -c 'httpd -n 3 -p {PORT} 2> log; echo $? > code'"
    line = f"{httpd} | {{ read url; {sends}; }}\n"
    made = run_line(shell, disk, line, max_steps=30_000_000)  # passes in 13.4M
    bodies = [parse(made.read(f"rep{i}"))[2] for i in (1, 2, 3)]
    assert bodies == [INDEX, FILES["logo.png"], FILES["README"]]
    log = made.read("log").splitlines()
    assert len(log) == 3, log
    assert sorted(re.search(r'"GET (\S+) ', x).group(1) for x in log) == [
        "/",
        "/README",
        "/logo.png",
    ], log
    assert made.read("code") == "0\n"


# The step budget of the tests of persistent connections, so that one
# that hangs fails fast: each passes in 8 to 14 million (2026-12-05).
FAST = 30_000_000


def get11(path: str, method: str = "GET", headers: str = "") -> str:
    """An HTTP/1.1 request's text, with Host: x, CRLF line ends."""
    return f"{method} {path} HTTP/1.1\r\nHost: x\r\n{headers}\r\n"


def split_replies(text: str) -> list[str]:
    """The replies to GETs one after another on a connection, each cut
    at the end of its body as its Content-Length says."""
    replies = []
    while text:
        head, sep, rest = text.partition("\r\n\r\n")
        assert sep, text
        length = int(re.search(r"\r\nContent-Length: (\d+)", head).group(1))
        replies.append(head + sep + rest[:length])
        text = rest[length:]
    return replies


def port_lines(log: str, port: int) -> list[str]:
    """The request lines httpd logged for the client at port, in order."""
    return re.findall(rf'^httpd: 10\.0\.0\.2:{port} - - - "([^"]*)"', log, re.M)


def test_httpd_pipelined_requests_in_order(shell):
    # Three requests in one write, the third saying Connection: close;
    # a fourth client ends httpd, so the third's close is its own.
    close = "Connection: close\r\n"
    first = get11("/") + get11("/README") + get11("/logo.png", headers=close)
    disk = www_disk(FILES, requests=[first, get("/")])
    replies, log, _ = serve(shell, disk, 2, httpd="httpd -n 4 -p 8080", max_steps=FAST)
    got = split_replies(replies[0])
    assert [parse(r)[0] for r in got] == ["HTTP/1.1 200 OK"] * 3, replies
    assert [parse(r)[2] for r in got] == [INDEX, FILES["README"], FILES["logo.png"]]
    assert [dict(parse(r)[1]).get("Connection") for r in got] == [None, None, "close"]
    assert port_lines(log, 49152) == [
        "GET / HTTP/1.1",
        "GET /README HTTP/1.1",
        "GET /logo.png HTTP/1.1",
    ], log
    assert parse(replies[1])[2] == INDEX


def closes_after_one(
    shell, firsts: list[str], httpd: str = "httpd {}"
) -> tuple[list[str], str]:
    """Each of firsts, followed on its connection by a GET /README that
    must go unanswered, then a GET of the index on a connection of its
    own (which ends httpd, the command given): the replies and the log.
    Each of the first connections holds one reply, which says
    Connection: close."""
    requests = [f + get11("/README") for f in firsts] + [get("/")]
    disk = www_disk(FILES, requests=requests)
    n = len(requests)
    replies, log, _ = serve(shell, disk, n, httpd=httpd, max_steps=FAST)
    for r in replies[:-1]:
        assert len(split_replies(r)) == 1, replies
        assert dict(parse(r)[1])["Connection"] == "close", r
    assert parse(replies[-1])[2] == INDEX
    assert "README" not in log, log
    return replies, log


def test_httpd_closes_for_http10_and_close(shell):
    # And after a 400 for a request that parsed: a path out of the root.
    replies, _ = closes_after_one(
        shell,
        [
            get("/", headers="Connection: keep-alive\r\n"),
            get11("/", headers="Connection: close\r\n"),
            get11("/../etc/passwd"),
        ],
    )
    assert [parse(r)[:3:2] for r in replies[:2]] == [("HTTP/1.1 200 OK", INDEX)] * 2
    assert parse(replies[2])[0] == "HTTP/1.1 400 Bad Request"


def test_httpd_keepalive_zero_closes_after_every_reply(shell):
    # keepalive=0: a 1.1 request that does not ask for it is still
    # answered with Connection: close, and the request that follows it
    # in the same write gets no reply.
    replies, _ = closes_after_one(shell, [get11("/")], httpd="keepalive=0 httpd {}")
    assert parse(replies[0])[0::2] == ("HTTP/1.1 200 OK", INDEX)


def test_httpd_closes_for_a_body_too_big_to_skip(shell):
    # A GET claiming 70,000 body bytes (over 65,536, which httpd would
    # rather not read through): answered, with Connection: close, and
    # the connection closes, so the request after it is not answered.
    replies, _ = closes_after_one(
        shell, [get11("/", headers="Content-Length: 70000\r\n")]
    )
    assert parse(replies[0])[0::2] == ("HTTP/1.1 200 OK", INDEX)


def test_httpd_keeps_a_connection_over_a_pause(shell):
    # keepalive=5: a second request on the same connection after two
    # seconds of nothing, which is past IDLE_CHECK's one-second slices
    # but within keepalive. Two replies, two log lines, one client port.
    nc = f"nc 10.0.0.2 {PORT}"
    clients = f"{{ cat req1; sleep 2s; cat req2; }} | {nc} > rep1\n"
    close = "Connection: close\r\n"
    requests = [get11("/"), get11("/README", headers=close)]
    disk = www_disk(FILES, requests=requests, clients=clients)
    line = f"keepalive=5 httpd -n 2 -p {PORT} 2> log | {{ read url; sh clients; }}\n"
    made = run_line(shell, disk, line, max_steps=FAST)
    got = split_replies(made.read("rep1"))
    assert [parse(r)[0::2] for r in got] == [
        ("HTTP/1.1 200 OK", INDEX),
        ("HTTP/1.1 200 OK", FILES["README"]),
    ], got
    log = made.read("log")
    assert port_lines(log, 49152) == ["GET / HTTP/1.1", "GET /README HTTP/1.1"], log
    assert len(log.splitlines()) == 2, log


def test_httpd_needs_host_on_11(shell):
    # A refusal of a HEAD has no body, but the length a GET's would have.
    replies, _ = closes_after_one(
        shell, ["GET / HTTP/1.1\r\n\r\n", "HEAD / HTTP/1.1\r\n\r\n"]
    )
    assert parse(replies[0])[0::2] == ("HTTP/1.1 400 Bad Request", "bad request\n")
    status, headers, body = parse(replies[1])
    assert (status, dict(headers)["Content-Length"], body) == (
        "HTTP/1.1 400 Bad Request",
        "12",
        "",
    )


def test_httpd_refuses_transfer_encoding(shell):
    chunked = get11("/", headers="Transfer-Encoding: chunked\r\n") + "0\r\n\r\n"
    replies, _ = closes_after_one(shell, [chunked])
    status, _, body = parse(replies[0])
    assert (status, body) == ("HTTP/1.1 501 Not Implemented", "not implemented\n")


def test_httpd_skips_a_small_body(shell):
    # A GET with a body of five bytes: skipped, not read as the start of
    # the next request.
    first = get11("/", headers="Content-Length: 5\r\n") + "hello"
    first += get11("/README", headers="Connection: close\r\n")
    disk = www_disk(FILES, requests=[first, get("/")])
    replies, log, _ = serve(shell, disk, 2, httpd="httpd -n 3 -p 8080", max_steps=FAST)
    got = split_replies(replies[0])
    assert [parse(r)[0::2] for r in got] == [
        ("HTTP/1.1 200 OK", INDEX),
        ("HTTP/1.1 200 OK", FILES["README"]),
    ], replies
    assert port_lines(log, 49152) == ["GET / HTTP/1.1", "GET /README HTTP/1.1"], log


def test_httpd_cuts_off_a_partial_head(shell):
    # timeout=2: a client that sends a request line and then nothing for
    # 30 seconds, and one that trickles a header a second, which would
    # finish its head after 4 had the limit been for each read, not for
    # the whole head. Each is closed unanswered and logged as a 408. (The
    # clients are scripts: a shell line holds LINE_MAX bytes.)
    nc = f"nc 10.0.0.2 {PORT}"
    silent = f"{{ echo 'GET / HTTP/1.1'; sleep 30s; }} | {nc} > rep1\n"
    trickle = (
        "{ echo 'GET / HTTP/1.1'; echo 'Host: x'\n"
        "for i in 1 2 3 4; do sleep 1s; echo 'X: y'; done\n"
        f"echo; sleep 1s; }} | {nc} > rep2\n"
    )
    disk = www_disk(FILES, silent=silent, trickle=trickle)
    clients = "{ read url; sh silent; sh trickle; }"
    line = f"timeout=2 httpd -n 2 -p {PORT} 2> log | {clients}\n"
    made = run_line(shell, disk, line, max_steps=FAST)
    assert (made.read("rep1"), made.read("rep2")) == ("", "")
    assert made.read("log") == (
        'httpd: 10.0.0.2:49152 - - - "GET / HTTP/1.1" 408 - "-" "-" host=- fwd=-\n'
        'httpd: 10.0.0.2:49153 - - - "GET / HTTP/1.1" 408 - "-" "-" host=- fwd=-\n'
    )


def test_httpd_idle_connection_gives_way(shell):
    # One worker, keepalive=60. Client A sends a request and keeps its
    # connection open for 60 seconds; client B, a second later, is
    # answered within a few: A's idle connection gave way. A got its one
    # reply, which kept the connection (no Connection: close).
    nc = f"nc 10.0.0.2 {PORT}"
    clients = (
        "date +%s > t0\n"
        f"sh -c '{{ cat req1; sleep 60s; }} | {nc} > repA' &\n"
        f"sleep 1s; {nc} < req2 > rep2; date +%s > t1; wait\n"
    )
    disk = www_disk(FILES, requests=[get11("/"), get11("/README")], clients=clients)
    httpd = f"workers=1 keepalive=60 httpd -n 2 -p {PORT}"
    line = f"{httpd} 2> log | {{ read url; sh clients; }}\n"
    made = run_line(shell, disk, line, max_steps=FAST)
    assert parse(made.read("rep2"))[0::2] == ("HTTP/1.1 200 OK", FILES["README"])
    waited = int(made.read("t1")) - int(made.read("t0"))
    assert waited < 30, waited
    got = split_replies(made.read("repA"))
    assert len(got) == 1 and parse(got[0])[2] == INDEX, got
    assert "Connection" not in dict(parse(got[0])[1]), got
    log = made.read("log")
    assert port_lines(log, 49152) == ["GET / HTTP/1.1"], log
    assert port_lines(log, 49153) == ["GET /README HTTP/1.1"], log


def test_httpd_gives_way_only_after_a_request_that_came(shell):
    # One worker. Client A asks for a big file on a kept connection and,
    # a second later, while that reply is still going out, sends its next
    # request; client B connects then too and waits in the queue. Before
    # #317 the worker, done with the big reply, saw B waiting and closed
    # A unread: A's second request went unanswered. Now it is answered,
    # with Connection: close, as B waits, and B after it. Two last
    # clients, one after the other, so that httpd reaches its count of 4
    # either way (the second finding it gone once fixed) and the replies
    # are there to look at.
    # Assumed: the big reply takes longer than a second of the machine's
    # time (about 20 at 1 tick a step); were it sent within one, A's
    # second request would be read as it came and nothing given way.
    nc = f"nc 10.0.0.2 {PORT}"
    clients = (
        f"sh -c '{{ cat req1; sleep 1s; cat req2; sleep 5s; }} | {nc} > repA' &\n"
        f"sleep 1s; {nc} < req3 > rep3; wait\n"
        f"{nc} < req4 > rep4; {nc} < req5 > rep5\n"
    )
    disk = www_disk(
        {**FILES, "big": BIG},
        requests=[get11("/big"), get11("/README"), get11("/"), get("/"), get("/")],
        clients=clients,
        blocks=200,
    )
    httpd = f"workers=1 keepalive=60 httpd -n 4 -p {PORT}"
    line = f"{httpd} 2> log | {{ read url; sh clients; }}\n"
    made = run_line(shell, disk, line, max_steps=300_000_000)
    log = made.read("log")
    got = split_replies(made.read("repA"))
    assert [parse(r)[0::2] for r in got] == [
        ("HTTP/1.1 200 OK", BIG),
        ("HTTP/1.1 200 OK", FILES["README"]),
    ], (len(got), log)
    assert "Connection" not in dict(parse(got[0])[1])
    assert dict(parse(got[1])[1])["Connection"] == "close"
    assert parse(made.read("rep3"))[0::2] == ("HTTP/1.1 200 OK", INDEX)
    assert port_lines(log, 49152) == ["GET /big HTTP/1.1", "GET /README HTTP/1.1"], log


def test_httpd_counts_closed_connections_out(shell):
    # An idle connection also gives way when httpd holds as many as its
    # listen limit, 3 for one worker, which cannot be shown on a looped
    # link with an empty queue (that needs workers >= 20). What can be:
    # three connections come and close, and a fourth still keeps over a
    # pause past IDLE_CHECK, so closed ones are not counted as held.
    nc = f"nc 10.0.0.2 {PORT}"
    clients = (
        f"{nc} < req1 > rep1\n{nc} < req2 > rep2\n{nc} < req3 > rep3\n"
        f"{{ cat req4; sleep 2s; cat req5; }} | {nc} > rep4\n"
    )
    close = "Connection: close\r\n"
    requests = [get("/")] * 3 + [get11("/"), get11("/README", headers=close)]
    disk = www_disk(FILES, requests=requests, clients=clients)
    httpd = f"workers=1 keepalive=5 httpd -n 5 -p {PORT}"
    line = f"{httpd} 2> log | {{ read url; sh clients; }}\n"
    made = run_line(shell, disk, line, max_steps=FAST)
    for i in (1, 2, 3):
        assert parse(made.read(f"rep{i}"))[0::2] == ("HTTP/1.1 200 OK", INDEX)
    got = split_replies(made.read("rep4"))
    assert [parse(r)[0::2] for r in got] == [
        ("HTTP/1.1 200 OK", INDEX),
        ("HTTP/1.1 200 OK", FILES["README"]),
    ], got


def test_httpd_survives_a_client_that_leaves(shell):
    # One worker. A client asks for a big file on a connection it means
    # to keep, reads a line and goes; the worker ends that connection,
    # logging what it sent, and answers the next client.
    big = CUT_FILE
    requests = [get11("/big"), get11("/", headers="Connection: close\r\n")]
    disk = www_disk({**FILES, "big": big}, requests=requests, blocks=200)
    sends = (
        f"nc 10.0.0.2 {PORT} < req1 | head -n 1 > rep1; "
        f"nc 10.0.0.2 {PORT} < req2 > rep2"
    )
    line = f"workers=1 httpd -n 2 -p {PORT} 2> log | {{ read url; {sends}; }}\n"
    made = run_line(shell, disk, line, max_steps=FAST)
    assert made.read("rep1") == "HTTP/1.1 200 OK\r\n"
    assert parse(made.read("rep2"))[0::2] == ("HTTP/1.1 200 OK", INDEX)
    log = made.read("log")
    sent = re.search(r'"GET /big HTTP/1.1" 200 (\S+) ', log).group(1)
    assert sent == "-" or int(sent) < len(big), log
    assert port_lines(log, 49153) == ["GET / HTTP/1.1"], log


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


# tests/tcpfill.tst: connections to a port from threads, and a listener that
# holds ipd's entries. 3^6 pages, as tests/test_tcp_limit.py: shell.s's 243,
# ipd's own and its heap for the most entries held at once (nine, at 8
# pages each), rounded up to a power of 3.
FILL_RAM_PAGES = 729
# Ticks tcpfill waits for its connections to be made, and its hold
# for httpd to start. Ticks are steps while the machine is busy, and
# loading httpd and its first connections take a few million; the wait is
# well inside the 15,000,000 or so ticks a connect goes on sending its SYN
# for, and inside httpd's own timeout and keepalive (60 seconds, a
# microsecond a tick under --clock: 60,000,000 ticks), which these tests
# set so that no idle connection is closed meanwhile.
FILL_TICKS = 10_000_000
HOLD_TICKS = 30_000_000


def test_httpd_limit_follows_workers(shell):
    # workers=1: limit 2*1+1 = 3. Four idle clients: three get in, the
    # fourth's SYN is dropped. A listener of another port still has room.
    disk = www_disk(FILES, programs=(ROOT / "tests/tcpfill.tst",))
    line = (
        f"workers=1 keepalive=60 timeout=60 httpd -p {PORT} 2> log &\n"
        f"tcpfill {PORT} 4 {FILL_TICKS}\n"
        "kill %1\n"
    )
    result = run_image(
        shell,
        input=line,
        disk=disk,
        link="loop",
        clock=NO_CLOCK,
        ram_pages=FILL_RAM_PAGES,
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    assert "in 3 of 4\n" in result.after_boot, result.after_boot
    assert "other ok\n" in result.after_boot, result.after_boot


def test_httpd_limit_is_at_most_20(shell):
    # workers=24 would be 49: more than ipd's 28 reservable entries, so
    # refused. It is held to 20, and httpd listens. (-n 0 ends it at once.
    # Twenty connections cannot be shown on a looped link: each is two of
    # ipd's 32 entries, and a connect needs one that no listener holds.)
    disk = www_disk(FILES)
    line = f"workers=24 httpd -n 0 -p {PORT}\n"
    result = run_image(
        shell, input=line, disk=disk, link="loop", clock=NO_CLOCK, max_steps=20_000_000
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out == f"$ {line}http://10.0.0.2:{PORT}/\n$ \n", out


# The entries ipd will reserve (28), and what sshd (its default 4) and the
# 4 left spare hold back of them beside httpd's 20.
ROOM = L["NTCP"] - L["UNRESERVED"]
SSHD = L["LISTEN_DEFAULT"]
BESIDE = SSHD + L["LISTEN_DEFAULT"]


@pytest.mark.parametrize(
    ("held", "said"), [(BESIDE, "http://"), (BESIDE + 1, "httpd: no space left\n")]
)
def test_httpd_limit_is_20(shell, held, said):
    # httpd's most, 20, is what ipd's 28 reservable entries leave beside
    # sshd's default 4 and 4 spare: workers=24 listens beside 8 held, and
    # does not fit beside 9.
    disk = www_disk(FILES, programs=(ROOT / "tests/tcpfill.tst",))
    line = (
        f"tcpfill hold 7091 {held} {HOLD_TICKS}"
        f" | {{ read held; workers=24 httpd -n 0 -p {PORT}; }}\n"
    )
    result = run_image(
        shell,
        input=line,
        disk=disk,
        link="loop",
        clock=NO_CLOCK,
        ram_pages=FILL_RAM_PAGES,
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert said in out, out


def test_nc_listens_beside_httpd_at_its_limit_and_sshd(shell):
    # The 4 spare entries are for a listener such as nc -l: with sshd's 4
    # held and httpd at 20 (workers=24), nc -l PORT still gets its
    # listener and a client reaches it.
    disk = www_disk(FILES, programs=(ROOT / "tests/tcpfill.tst",))
    line = (
        f"tcpfill hold 7091 {SSHD} {HOLD_TICKS}"
        " | { read held;"
        f" workers=24 keepalive=60 timeout=60 httpd -p {PORT} 2> log &\n"
        "nc -l 9000 > got &\n"
        "sleep 1000000\n"
        "echo hello | nc 10.0.0.2 9000\n"
        "sleep 1000000\n"
        "cat got\n"
        "kill %1 %2; }\n"
    )
    result = run_image(
        shell,
        input=line,
        disk=disk,
        link="loop",
        clock=NO_CLOCK,
        ram_pages=FILL_RAM_PAGES,
        max_steps=80_000_000,
    )
    assert result.exit_code == 0, result.console
    # httpd listened (it says its URL only once bound), so nc's 4 are
    # beside httpd's 20, not in room httpd failed to take.
    assert f"http://10.0.0.2:{PORT}/\n" in result.after_boot, result.after_boot
    assert "hello\n" in result.after_boot, result.after_boot


def test_httpd_is_refused_when_ipd_has_no_room(shell):
    # Another listener holds 24 of ipd's 28 reservable entries, so 4 are
    # left: the default limit would fit, httpd's 17 (workers=8, 2*8+1)
    # does not. The refusal is fatal, as any startup error is.
    held = ROOM - L["LISTEN_DEFAULT"]
    disk = www_disk(FILES, programs=(ROOT / "tests/tcpfill.tst",))
    line = (
        f"tcpfill hold 7091 {held} {HOLD_TICKS} | {{ read held; httpd -p {PORT}; }}\n"
    )
    result = run_image(
        shell,
        input=line,
        disk=disk,
        link="loop",
        clock=NO_CLOCK,
        ram_pages=FILL_RAM_PAGES,
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert "httpd: no space left\nsh: exit 1\n" in out, out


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
        'httpd: 10.0.0.2:49152 - - - "GET /a\\x0dhttpd:\\x1b[2J\\x22x HTTP/1.0" 404 10 '
        '"-" "-" host=x\\x01\\x22y fwd=-\n'
        f'httpd: 10.0.0.2:49153 - - - "GET / HTTP/1.0" 200 {len(INDEX)} '
        '"-" "-" host=- fwd=-\n'
    )


def test_httpd_logs_the_combined_log_format(shell):
    # FROM - - TIME "REQUEST LINE" STATUS BYTES "REFERER" "USER-AGENT"
    # host=HOST fwd=FWD. The clock is unset, so TIME is a bare `-`; the referer,
    # user agent and host are escaped as the request line is (a `"` and
    # a `\\` as \xHH, as is each byte of a UTF-8 character), and `-` when
    # a request has none, or none that parsed (400, 431).
    big_head = "GET / HTTP/1.0\r\nX: " + "a" * 5_000 + "\r\n\r\n"
    headers = (
        'Referer: http://a.test/"x\\\r\n'
        "user-agent: curl/8.7.1 (caf\xc3\xa9)\r\n"
        "Host: example.org\r\n"
    )
    disk = www_disk(
        FILES,
        requests=[
            get("/", headers=headers),
            get("/", headers="Referer: one\r\nReferer: two\r\n"),
            get("/nope", headers="User-Agent: ua\r\nUser-Agent: other\r\n"),
            get("/", method="HEAD", headers="User-Agent:\r\n"),
            "GET\r\nReferer: r\r\nUser-Agent: u\r\nHost: h\r\n\r\n",
            big_head,
        ],
    )
    _, log, _ = serve(shell, disk, 6)
    assert log == (
        f'httpd: 10.0.0.2:49152 - - - "GET / HTTP/1.0" 200 {len(INDEX)} '
        '"http://a.test/\\x22x\\x5c" "curl/8.7.1 (caf\\xc3\\xa9)" '
        "host=example.org fwd=-\n"
        f'httpd: 10.0.0.2:49153 - - - "GET / HTTP/1.0" 200 {len(INDEX)} '
        '"one" "-" host=- fwd=-\n'
        'httpd: 10.0.0.2:49154 - - - "GET /nope HTTP/1.0" 404 10 "-" "ua" '
        "host=- fwd=-\n"
        'httpd: 10.0.0.2:49155 - - - "HEAD / HTTP/1.0" 200 - "-" "-" host=- fwd=-\n'
        'httpd: 10.0.0.2:49156 - - - "GET" 400 12 "-" "-" host=- fwd=-\n'
        'httpd: 10.0.0.2:49157 - - - "GET / HTTP/1.0" 431 32 "-" "-" host=- fwd=-\n'
    ), log


def test_httpd_logs_a_dash_for_an_empty_request_line(shell):
    # A head of empty lines has no request line. A client that connects
    # and sends nothing is not answered, logged or counted: -n 2 ends
    # with the third client.
    disk = www_disk(FILES, requests=["", "\r\n\r\n", "\n\n"])
    line = f"httpd -n 2 -p {PORT} 2> log | {{ read url; {sends(3)}; }}\n"
    made = run_line(shell, disk, line, max_steps=FAST)
    assert made.read("rep1") == ""
    assert made.read("log") == (
        'httpd: 10.0.0.2:49153 - - - "-" 400 12 "-" "-" host=- fwd=-\n'
        'httpd: 10.0.0.2:49154 - - - "-" 400 12 "-" "-" host=- fwd=-\n'
    )


def test_httpd_logs_a_host_with_spaces_escaped(shell):
    # host= is the one field outside quotes, so its spaces are escaped
    # as well: a parser that reads up to the next space reads it whole.
    disk = www_disk(FILES, requests=[get("/", headers="Host: a  b\r\n")])
    _, log, _ = serve(shell, disk, 1)
    assert log == (
        f'httpd: 10.0.0.2:49152 - - - "GET / HTTP/1.0" 200 {len(INDEX)} '
        '"-" "-" host=a\\x20\\x20b fwd=-\n'
    ), log


LOG_LINE = re.compile(
    r'^httpd: (?P<from>\S+) - - (?:-|\[[^\]]*\]) "[^"]*" \d+ \S+ '
    r'"[^"]*" "[^"]*" host=\S+ fwd=(?P<fwd>\S+)$'
)


def log_fields(log: str) -> list[tuple[str, str]]:
    """FROM and FWD of each line of an access log, parsed, in order."""
    fields = []
    for line in log.splitlines():
        m = LOG_LINE.match(line)
        assert m, line
        fields.append((m["from"], m["fwd"]))
    return fields


def test_httpd_logs_x_forwarded_for_whole_and_escaped(shell):
    # Behind a proxy or NAT, FROM is always the proxy's: fwd= keeps what
    # the request says it forwarded for, whole, recorded but not trusted
    # (#274). A list of hops stays one field, its spaces escaped as host's
    # are; several header lines join with `, `, as HTTP reads them; a
    # control byte, `"` or `\` is escaped; and FROM is the connection's
    # whatever the header says.
    disk = www_disk(
        FILES,
        requests=[
            get("/", headers="X-Forwarded-For: 192.0.2.7\r\n"),
            get("/"),
            get("/", headers="x-forwarded-for: 192.0.2.7, 198.51.100.1, 10.0.0.1\r\n"),
            get("/", headers="X-Forwarded-For: a\r\nX-Forwarded-For: b\r\n"),
            get("/", headers='X-Forwarded-For: 1\x01"\\2\r\n'),
        ],
    )
    _, log, _ = serve(shell, disk, 5)
    assert log_fields(log) == [
        ("10.0.0.2:49152", "192.0.2.7"),
        ("10.0.0.2:49153", "-"),
        ("10.0.0.2:49154", "192.0.2.7,\\x20198.51.100.1,\\x2010.0.0.1"),
        ("10.0.0.2:49155", "a,\\x20b"),
        ("10.0.0.2:49156", "1\\x01\\x22\\x5c2"),
    ], log


def test_httpd_logs_the_headers_of_a_refused_path(shell):
    # A 400 for a path that climbs out of the root is for a request that
    # parsed: it logs its own referer, user agent and host.
    headers = "Referer: r\r\nUser-Agent: u\r\nHost: h\r\n"
    disk = www_disk(FILES, requests=[get("/../etc/passwd", headers=headers)])
    _, log, _ = serve(shell, disk, 1)
    assert log == (
        'httpd: 10.0.0.2:49152 - - - "GET /../etc/passwd HTTP/1.0" 400 12 '
        '"r" "u" host=h fwd=-\n'
    ), log


def test_httpd_logs_the_time_the_request_came(shell):
    # With the clock set, TIME is [dd/Mon/yyyy:HH:MM:SS +0000] in UTC;
    # unset, `-` (as no Date goes out, RFC 9110 6.6.1). The clock runs
    # on from where the run fixed it (MTIME, 08:00:00), by about five
    # seconds at the first request, a second more or less from run to
    # run: so the date, the minute and the zone are exact, the second not.
    disk = www_disk(FILES, requests=[get("/"), get("/nope")])
    _, log, _ = serve(shell, disk, 2, clock=MTIME)
    times = re.findall(r' - - \[(\S+ \+0000)\] "', log)
    assert len(times) == 2, log
    for t in times:
        assert re.fullmatch(r"15/Jan/2027:08:00:[0-5]\d \+0000", t), log
    assert times == sorted(times)
    disk = www_disk(FILES, requests=[get("/"), get("/nope")])
    _, log, _ = serve(shell, disk, 2)
    assert ' - - - "GET / HTTP/1.0"' in log and "[" not in log, log


def test_httpd_logs_a_long_decoded_name_escaped(shell):
    # A path past PATH_MAX, decoded from %0a, is a 404 (it names nothing)
    # whose log line shows the request as sent, %0A and all: no LF of
    # the client's starts a line of its own.
    forged = 'httpd: 10.0.0.9:1 - - - "GET /admin HTTP/1.0" 200 1'
    name = "a%0A" + forged.replace(" ", "%20").replace('"', "%22") + "%0A" + "b" * 250
    disk = www_disk(FILES, requests=[get(f"/{name}")])
    _, log, _ = serve(shell, disk, 1)
    assert not any(line.startswith("httpd: 10.0.0.9") for line in log.splitlines()), log
    assert log == (
        f'httpd: 10.0.0.2:49152 - - - "GET /{name} HTTP/1.0" 404 10 "-" "-" '
        "host=- fwd=-\n"
    ), log


def test_httpd_long_names_are_not_found(shell):
    # No file can have a name past NAME_MAX (60) or a path past PATH_MAX,
    # so such a request names nothing there: 404, as any missing file,
    # not a 500 any client can cause at will.
    requests = [get("/" + "a" * 61), get("/" + "b" * 250), get("/x/" + "c" * 61)]
    disk = www_disk(FILES, requests=requests)
    replies, _, _ = serve(shell, disk, len(requests))
    assert [parse(r)[0] for r in replies] == ["HTTP/1.1 404 Not Found"] * 3, replies


# httpd as svcd runs it: the servers its sockets need, then svcd, which
# starts the services of /etc/svc.d. SETTLE waits until httpd listens.
SVCD_INIT = "pipe\nnet\nip\n/sbin/svcd\n"
SETTLE = "sleep 6000000\n"


def boot(shell, disk, typed: str, clock: int = NO_CLOCK) -> tuple[str, Filesystem]:
    """shell.s on disk, with typed after SETTLE: the console, the kernel's
    own lines taken out, and the disk as the run left it."""
    result = run_image(
        shell,
        input=SETTLE + typed + "exit\n",
        disk=disk,
        link="loop",
        clock=clock,
        max_steps=120_000_000,
    )
    assert result.exit_code == 0, result.console
    console = re.sub(r"trylobite: [^\n]*\n", "", result.console)
    return console, Filesystem.load(disk[0])


def logged(console: str) -> list[tuple[str, str]]:
    """The host and request line of each request httpd logged."""
    found = re.findall(
        r'^httpd: 10\.0\.0\.2:\d+ - - (?:-|\[[^\]]*\]) "([^"]*)" \d+ \S+ '
        r'"[^"]*" "[^"]*" host=(\S+) fwd=\S+$',
        console,
        re.M,
    )
    return [(host, line) for line, host in found]


VHOSTS = (
    "svc.cmd=httpd -p 8080\n"
    "vhost.a.name=www.a.test a.test\n"
    "vhost.a.wwwroot=/srv/a\n"
    "vhost.b.name=b.test\n"
    "vhost.b.wwwroot=/srv/b\n"
)


def test_httpd_vhosts_by_host(shell):
    requests = [
        get("/", headers="Host: www.a.test\r\n"),
        get("/", headers="Host: A.TEST.:8080\r\n"),
        get("/", headers="Host: b.test\r\n"),
        get("/", headers="Host: other.test\r\n"),
        get("/"),
        get("http://b.test/", headers="Host: a.test\r\n"),
    ]
    disk = www_disk(
        {"index.html": "default\n"},
        roots={"/srv/a": {"index.html": "a\n"}, "/srv/b": {"index.html": "b\n"}},
        requests=requests,
        etc_init=SVCD_INIT,
        services={"httpd": VHOSTS},
    )
    console, made = boot(shell, disk, sends(len(requests)) + "\n")
    replies = [made.read(f"rep{i}") for i in range(1, len(requests) + 1)]
    assert [parse(r)[2] for r in replies] == [
        "a\n",
        "a\n",
        "b\n",
        "default\n",
        "default\n",
        "b\n",
    ], console
    assert logged(console) == [
        ("www.a.test", "GET / HTTP/1.0"),
        ("A.TEST.:8080", "GET / HTTP/1.0"),
        ("b.test", "GET / HTTP/1.0"),
        ("other.test", "GET / HTTP/1.0"),
        ("-", "GET / HTTP/1.0"),
        ("b.test", "GET http://b.test/ HTTP/1.0"),
    ], console


def test_httpds_log_is_in_its_file_under_logd(shell):
    disk = www_disk(
        FILES,
        requests=[get("/")],
        etc_init="pipe\nnet\nip\ndevice log /sbin/logd\n/sbin/svcd\n",
        services={"httpd": "svc.cmd=httpd -p 8080\n"},
    )
    console, made = boot(shell, disk, sends(1) + "\nsleep 3000000\n")
    stamped = made.read("var/log/httpd/current").splitlines()
    # Without logd's stamp, the time and the process, what httpd wrote.
    assert logged("\n".join(line.split(" ", 2)[2] for line in stamped)) == [
        ("-", "GET / HTTP/1.0")
    ]
    assert "httpd: 10.0.0.2" not in console, console


@pytest.mark.parametrize(
    ("config", "why"),
    [
        ("vhost.a.name=x\n", "vhost a: no wwwroot"),
        (
            "vhost.a.name=x\nvhost.a.wwwroot=/srv/none\n",
            "/srv/none: no such file or directory",
        ),
        ("workers=25\n", "workers: not a whole number from 1 to 24"),
    ],
)
def test_httpd_refuses_a_bad_config(shell, config, why):
    # httpd says why and exits 1. svcd counts any exit as done, not
    # failed (sbin/svcd/start.tst, ended: only a fault or a kill starts a
    # service again, and failed is giving up on those), so svctl lists
    # it stopped and its check says it failed (`httpd(failed)`).
    disk = www_disk(
        FILES,
        etc_init=SVCD_INIT,
        services={"httpd": f"svc.cmd=httpd -p 8080\n{config}"},
    )
    typed = "svctl ls stopped\nsvctl ls failed\nsvctl check httpd\n"
    console, _ = boot(shell, disk, typed)
    assert f"httpd: {why}\n" in console, console
    assert "http://" not in console, console  # it never listened
    assert output_of(console, "svctl ls stopped") == "httpd\n", console
    assert output_of(console, "svctl ls failed") == "", console
    check = output_of(console, "svctl check httpd")
    assert check == "httpd(failed)\nsh: exit 1\n", console


def test_httpd_shipped_disk(shell):
    from tools.fs import L

    # What make does for /var/www (its disk rule runs this command), on
    # a disk with the shipped httpd enabled as it ships: port 80, the
    # default root.
    makefile = (ROOT / "Makefile").read_text()
    assert "\ttools/fs.py www $@.tmp var/www\n" in makefile
    disk = bin_disk(etc_init=SVCD_INIT, users=True)
    assert main(["www", str(disk[0]), str(ROOT / "var" / "www")]) == 0
    made = Filesystem.load(disk[0])
    share = ROOT / "usr" / "share" / "svc"
    put_shipped(made, {"httpd": (share / "httpd").read_text()}, ["httpd"])
    made.save(disk[0])
    page = (ROOT / "var" / "www" / "index.html").read_text()
    www, index = made.stat("var/www"), made.stat("var/www/index.html")
    assert (www.uid, www.gid, www.mode & 0o7777) == (L["ROOT_UID"], 0, 0o755)
    assert (index.uid, index.gid, index.mode & 0o7777) == (L["ROOT_UID"], 0, 0o644)
    assert made.read("var/www/index.html") == page

    console, made = boot(shell, disk, "fetch -i http://10.0.0.2/ > got\n")
    status, headers, body = parse(made.read("got"))
    assert status == "HTTP/1.1 200 OK", console
    assert dict(headers)["Content-Type"] == "text/html; charset=utf-8"
    assert body == page


def test_www_text_reaches_the_client_as_utf8(shell, tmp_path):
    # A page put the shipped way (tools/fs.py www, as make does) is
    # served as text/html; charset=utf-8, so its bytes on the wire must
    # be UTF-8 and Content-Length must count them.
    site = tmp_path / "www"
    site.mkdir()
    page = "café\n"
    (site / "index.html").write_text(page, encoding="utf-8")
    disk = bin_disk()
    assert main(["www", str(disk[0]), str(site)]) == 0
    made = Filesystem.load(disk[0])
    made.write("req1", get("/"))
    made.save(disk[0])
    _, _, made = serve(shell, disk, 1)
    trytes = made.read_trytes("rep1")
    reply = bytes(t for t in trytes if 0 <= t <= 255)
    assert len(reply) == len(trytes), trytes  # every tryte a byte
    head, _, body = reply.partition(b"\r\n\r\n")
    assert b"Content-Type: text/html; charset=utf-8" in head
    assert body == page.encode("utf-8"), body
    _, headers, _ = parse(made.read("rep1"))
    assert dict(headers)["Content-Length"] == str(len(page.encode("utf-8")))


def test_www_puts_a_binary_file(tmp_path):
    # A site has images; www must put one as its bytes.
    site = tmp_path / "www"
    site.mkdir()
    png = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
    (site / "logo.png").write_bytes(png)
    disk = bin_disk()
    assert main(["www", str(disk[0]), str(site)]) == 0
    assert Filesystem.load(disk[0]).read_trytes("var/www/logo.png") == list(png)


def test_www_puts_a_subdirectory(tmp_path):
    # A site has directories (the 301 and index.html exist for them).
    site = tmp_path / "www"
    (site / "docs").mkdir(parents=True)
    (site / "index.html").write_text("top\n")
    (site / "docs" / "index.html").write_text("docs\n")
    disk = bin_disk()
    assert main(["www", str(disk[0]), str(site)]) == 0
    assert Filesystem.load(disk[0]).read("var/www/docs/index.html") == "docs\n"


def test_www_puts_a_name_as_its_utf8(shell, tmp_path):
    # httpd looks a decoded path up as its UTF-8 bytes, a tryte each, so
    # www must name a file the same way for a client to reach it.
    site = tmp_path / "www"
    site.mkdir()
    (site / "café.txt").write_text("koffie\n")
    disk = bin_disk()
    assert main(["www", str(disk[0]), str(site)]) == 0
    made = Filesystem.load(disk[0])
    made.write("req1", get("/caf%C3%A9.txt"))
    made.save(disk[0])
    replies, _, _ = serve(shell, disk, 1)
    status, _, body = parse(replies[0])
    assert (status, body) == ("HTTP/1.1 200 OK", "koffie\n"), replies


# A page well over one piece (CHUNK), as a site's larger pages are.
PAGE = "".join(f"<p>line {i:05d} of a page</p>\n" for i in range(2_000))


def fsd_time(shell, httpd: str, n: int, path: str = "/page.html") -> tuple[int, str]:
    """fsd's user time (ps) after httpd answers n requests of path,
    pipelined on one connection, and what wc counted of the replies: one
    nc and one wc whatever n is, and httpd's log goes to the pipe, not a
    file, so what fsd does past one request is httpd's files' work. The
    requests' file is one size whatever n is, by a header httpd ignores:
    a small file is kept in the tree, so another size of it is another
    tree, and other work for fsd in all it does."""
    pad = "X-Pad: \r\n"
    room = len(get11(path)) * 7 - len(get11(path)) * n - len(pad)
    first = get11(path, headers=f"X-Pad: {'x' * room}\r\n")
    requests = first + get11(path) * (n - 1)
    assert len(requests) == len(get11(path)) * 7
    disk = www_disk({**FILES, "page.html": PAGE}, requests=[requests], blocks=200)
    clients = f"nc 10.0.0.2 {PORT} < req1 | wc > count; ps -e > ps"
    line = f"{httpd.format(f'-n {n} -p {PORT}')} 2>&1 | {{ read url; {clients}; }}\n"
    result = run_image(
        shell, input=line, disk=disk, link="loop", clock=NO_CLOCK, max_steps=200_000_000
    )
    assert result.exit_code == 0, result.console
    made = Filesystem.load(disk[0])
    fsd = [x for x in made.read("ps").splitlines() if x.split()[-1] == "fsd"]
    assert len(fsd) == 1, made.read("ps")
    return int(fsd[0].split()[-2]), made.read("count")


def test_httpd_sends_a_page_again_without_reading_it(shell):
    """#293: a page asked for again comes from httpd's cache. fsd then
    only answers the look-up that checks the file has not changed, not
    an open and reads: its time per repeated request falls well below
    what it is with the cache off (cache=0), for the same replies. With
    recheck set, a page looked up less than that ago is not looked up
    again, and fsd does next to nothing more per request."""
    per_request = {}
    for httpd in ("httpd {}", "cache=0 httpd {}", "recheck=60 httpd {}"):
        (one, said), (six, said6) = fsd_time(shell, httpd, 1), fsd_time(shell, httpd, 6)
        assert int(said.split()[-1]) > len(PAGE)  # precondition: the page went out
        per_request[httpd] = ((six - one) // 5, said6)
    (kept, kept_said), (read, read_said), (fresh, fresh_said) = per_request.values()
    assert kept_said == read_said == fresh_said  # the same bytes, cache or not
    # 2026-12-14: 12,345 against 33,364, and 22 with recheck. A body
    # read whole but not kept costs more than cache=0, not less.
    assert kept * 13 < read * 10, (kept, read)
    assert fresh * 10 < kept, (fresh, kept)
    # A directory's index is sent unchecked too, for the path that ends in /.
    (one, said), (six, _) = (
        fsd_time(shell, "recheck=60 httpd {}", n, "/") for n in (1, 6)
    )
    assert int(said.split()[-1]) > len(INDEX)  # precondition: the index went out
    assert (six - one) // 5 * 10 < kept, (one, six)


def test_httpd_sends_a_changed_page_changed(shell):
    """A kept page is sent again only while the file is as it was: the
    second GET, a HEAD and a 304 come from the cache; an edit that keeps
    its length moves its times, and the next GET sends the new text; a
    chmod moves its ctime, and the next is refused."""
    old, new = "<h1>trylobite</h1>\n", "<h1>changed!!</h1>\n"
    assert len(old) == len(new)
    disk = www_disk(
        {**FILES, "page.html": old},
        users=True,
        requests=[
            get("/page.html"),
            get("/page.html"),
            get("/page.html", method="HEAD"),
            get("/page.html", headers=f"If-Modified-Since: {LAST_MODIFIED}\r\n"),
            get("/page.html"),
            get("/page.html"),
        ],
    )
    made = Filesystem.load(disk[0])
    _as_httpd(made)
    # The clients and the changes between them, as a script: one line
    # of them is longer than the console takes.
    nc = [f"nc 10.0.0.2 {PORT} < req{i} > rep{i}" for i in range(1, 7)]
    script = [*nc[:4], f"echo '{new.strip()}' > /var/www/page.html", nc[4]]
    script += ["chmod 600 /var/www/page.html", nc[5]]
    made.write("steps", "".join(f"{x}\n" for x in script))
    made.save(disk[0])
    line = f"su -c 'httpd -n 6 -p {PORT}' _httpd 2> log | {{ read url; sh steps; }}\n"
    result = run_image(
        shell, input=line, disk=disk, link="loop", clock=NO_CLOCK, max_steps=200_000_000
    )
    assert result.exit_code == 0, result.console
    made = Filesystem.load(disk[0])
    replies = [parse(made.read(f"rep{i}")) for i in range(1, 7)]
    assert [r[0] for r in replies] == [
        "HTTP/1.1 200 OK",
        "HTTP/1.1 200 OK",
        "HTTP/1.1 200 OK",
        "HTTP/1.1 304 Not Modified",
        "HTTP/1.1 200 OK",
        "HTTP/1.1 403 Forbidden",
    ], made.read("log")
    assert replies[0][2] == old and replies[1][2] == old
    assert replies[2][2] == "" and dict(replies[2][1])["Content-Length"] == str(
        len(old)
    )
    assert replies[4][2] == new


def test_httpd_streams_a_page_over_the_cache_file_limit(shell):
    # cache_file=1 (KiB): the page is never kept, and goes out in pieces
    # every time, whole.
    disk = www_disk(
        {**FILES, "page.html": PAGE}, requests=[get("/page.html")] * 2, blocks=200
    )
    replies, _, _ = serve(shell, disk, 2, httpd="cache_file=1 httpd {}")
    for reply in replies:
        status, headers, body = parse(reply)
        assert status == "HTTP/1.1 200 OK" and body == PAGE
        assert dict(headers)["Content-Length"] == str(len(PAGE))


def test_httpd_sends_a_kept_index_unchecked_as_html(shell):
    """With recheck set, `/` asked for again comes from memory with no
    look-up; it is still the index's page, with the index's type, not
    the directory's name's (none: application/octet-stream), as the
    detrytus site's `/` went out after #296."""
    disk = www_disk(FILES, requests=[get11("/") * 3])
    replies, _, _ = serve(
        shell, disk, 1, httpd="recheck=60 httpd -n 3 -p 8080", max_steps=FAST
    )
    got = split_replies(replies[0])
    assert len(got) == 3, replies
    for reply in got:
        assert reply.startswith("HTTP/1.1 200 OK\r\n"), reply
        assert "\r\nContent-Type: text/html; charset=utf-8\r\n" in reply, reply
        assert reply.endswith(INDEX), reply


def test_httpd_streams_a_file_in_whole_segments(shell):
    """No block's tail goes out alone. fsd's reads stop at the end of a
    block, so a reply that sent each read as it came would send the last
    54 octets of every block (19,683 less CHUNK) in a frame of their own.
    The client is a peer that sees each segment."""
    page = "".join(f"line {i:06d}\n" for i in range(L["PAGE"]))  # 12 blocks
    disk = www_disk({**FILES, "big": page}, blocks=200)
    peer = None

    def talk(wire):
        nonlocal peer
        peer = tcp_peer.Peer(wire, PORT)
        peer.open()
        peer.ask(get("/big").encode())
        peer.take()

    # cache=0: the file is read and sent a piece at a time.
    line = f"cache=0 httpd -n 1 -p {PORT} 2> log\n"
    result = tcp_peer.run_with_peer(shell, shell.ram_pages, talk, disk, line)
    assert result.exit_code == 0, result.console
    assert parse(peer.data.decode())[2] == page
    sizes = [len(s.data) for s in peer.segments if s.data]
    assert max(sizes) == 19_629, sizes
    # The peer's window and ipd's buffer cut some segments short, and one
    # might be cut to 54; a tail a block was 11 or 12 of them.
    assert sizes.count(54) <= 1, sizes


def test_the_root_directory_can_be_the_document_root(shell):
    disk = www_disk(FILES, requests=[get("/index.html"), get("/")])
    made = Filesystem.load(disk[0])
    made.write("index.html", INDEX)
    made.save(disk[0])
    replies, log, _ = serve(shell, disk, 2, httpd="wwwroot=/ httpd {}")
    for reply in replies:
        status, _, body = parse(reply)
        assert (status, body) == ("HTTP/1.1 200 OK", INDEX), log


def test_a_tab_parts_the_words_of_a_date_too(shell):
    when = formatdate(MTIME + 86400, usegmt=True)
    since = [when, when.replace(" ", "\t", 1)]
    requests = [get("/", headers=f"If-Modified-Since: {w}\r\n") for w in since]
    disk = www_disk(FILES, requests=requests)
    replies, log, _ = serve(shell, disk, 2, clock=MTIME + 172800)
    assert [parse(r)[0] for r in replies] == ["HTTP/1.1 304 Not Modified"] * 2, log


def test_no_host_is_the_default_whatever_a_vhost_is_named(shell):
    # ":8080" is an empty name once its port is off.
    disk = www_disk(
        {"index.html": "default\n"},
        roots={"/srv/a": {"index.html": "a\n"}},
        requests=[get("/", headers="Host: a.test\r\n"), get("/")],
        etc_init=SVCD_INIT,
        services={
            "httpd": "svc.cmd=httpd -p 8080\nvhost.a.name=a.test :8080\n"
            "vhost.a.wwwroot=/srv/a\n"
        },
    )
    console, made = boot(shell, disk, sends(2) + "\n")
    bodies = [parse(made.read(f"rep{i}"))[2] for i in (1, 2)]
    assert bodies == ["a\n", "default\n"], console
