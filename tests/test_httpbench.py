"""tools/httpbench.py: httpd measured under load from the host. The pure
parts (the file set, the argument lists, the ratios, the client against a
stand-in server) are unit tests; one smoke test boots httpd on a disk
under detrytus and measures it for a moment."""

from __future__ import annotations

import hashlib
import http.server
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import textwrap
import threading
import time
from pathlib import Path

import pytest

from tests import kernel
from tools import benchmark, fs, httpbench


@pytest.fixture
def harts():
    """Not the suite's one-hart and three-hart pair: nothing here is a
    kernel's (the smoke test names its own harts)."""
    return 0


# -- the fixed file set -------------------------------------------------------


def test_the_file_set_has_the_sizes_the_measurements_name():
    files = httpbench.file_set()
    assert {n: len(b) for n, b in files.items()} == {
        "small.html": 1024,
        "page.html": 56 * 1024,
        "big.bin": 1_476_822,
    }


def test_the_file_set_is_the_same_every_time():
    # Measurements on two days compare only if they fetched the same bytes.
    files = httpbench.file_set()
    assert files == httpbench.file_set()
    digest = hashlib.sha256()
    for name in sorted(files):
        digest.update(files[name])
    assert digest.hexdigest() == (
        "bee7fd4d22b4f6da73312fb5dda2f124bb5efb3c3e8953f7297daf755815a26d"
    )


def test_the_html_files_are_text_httpd_calls_html():
    files = httpbench.file_set()
    for name in ("small.html", "page.html"):
        files[name].decode("ascii")
        assert files[name].startswith(b"<!doctype html>")
        assert files[name].endswith(b"</html>\n")


# -- the argument lists -------------------------------------------------------


def test_the_run_is_live_on_a_forwarded_user_net():
    argv = httpbench.run_args("detrytus", 8123, Path("d.img"), ["--threads"])
    assert argv[:2] == ["detrytus", "run"]
    for pair in (
        ["--net", "user"],
        ["--forward", "8123:80"],
        ["--disk", "d.img"],
    ):
        at = argv.index(pair[0])
        assert argv[at : at + 2] == pair
    assert "--live" in argv and "--stats" in argv
    assert argv[-1] == "--threads"


def test_a_config_is_a_name_and_the_options_it_gives_detrytus():
    assert httpbench.parse_config("t3=--threads --harts 3") == (
        "t3",
        ["--threads", "--harts", "3"],
    )
    assert httpbench.parse_config("rounds=") == ("rounds", [])
    with pytest.raises(ValueError, match="NAME=OPTIONS"):
        httpbench.parse_config("nothing")


def test_a_workload_is_a_preset_or_name_path_clients_seconds():
    assert httpbench.parse_workload("small") == ("small", "/small.html", 8, 10.0)
    assert httpbench.parse_workload("big1") == ("big1", "/big.bin", 1, 5.0)
    assert httpbench.parse_workload("big4") == ("big4", "/big.bin", 4, 5.0)
    assert httpbench.parse_workload("quick=/page.html:2:1.5") == (
        "quick",
        "/page.html",
        2,
        1.5,
    )
    with pytest.raises(ValueError, match="workload"):
        httpbench.parse_workload("nonesuch")


# -- the huge workload (#opt-in: 150 MiB, minutes a run, never CI's) ---------

HUGE_DIGEST = "5db3d654376d777b3704306d016ac33742a5a2bd213a14405174e1efa797151a"


def digest_of(chunks):
    h = hashlib.sha256()
    for chunk in chunks:
        h.update(chunk)
    return h.hexdigest()


def test_the_default_workloads_leave_huge_out_and_the_files_do_too():
    # Opt-in: 150 MiB of disk, a build that takes a while and a run of
    # minutes, so nothing runs it unless it is named.
    assert httpbench.DEFAULT_WORKLOADS == ["small"]
    for text in httpbench.DEFAULT_WORKLOADS:
        assert "huge" not in httpbench.parse_workload(text)[0]
        assert httpbench.parse_workload(text)[1] != "/huge.bin"
    assert "huge.bin" not in httpbench.file_set()
    assert httpbench.files_for([httpbench.parse_workload("big4")], None) == [
        "small.html",
        "page.html",
        "big.bin",
    ]


def test_huge_is_one_file_of_150_mib_made_from_the_fixed_seed():
    assert httpbench.SIZES["huge.bin"] == 157_286_400 == 150 * 1024 * 1024
    # Streamed in chunks, so no test holds the file: the size and digest
    # of all of it.
    size = 0
    h = hashlib.sha256()
    for chunk in httpbench.huge_chunks():
        size += len(chunk)
        h.update(chunk)
    assert size == 157_286_400
    assert h.hexdigest() == HUGE_DIGEST


def test_huge_in_chunks_is_the_bytes_of_one_piece():
    # What the disk gets (one piece) is what the digest above covers
    # (chunks), at a size a test can hold.
    for size in (1000, 4096, 100_003):
        whole = httpbench.huge_bytes(size)
        assert len(whole) == size
        assert b"".join(httpbench.huge_chunks(size, chunk=4096)) == whole


def test_asking_for_huge_puts_it_in_the_file_set(monkeypatch):
    monkeypatch.setitem(httpbench.SIZES, "huge.bin", 5000)
    files = httpbench.file_set(["huge.bin"])
    assert list(files) == ["huge.bin"] and len(files["huge.bin"]) == 5000
    # The others stay what they were, huge or not.
    assert httpbench.file_set()["big.bin"] == httpbench.file_set(["big.bin"])["big.bin"]


def test_the_disk_has_huge_only_when_a_workload_fetches_it():
    huge = httpbench.parse_workload("huge1")
    small = httpbench.parse_workload("small")
    assert httpbench.files_for([small, huge], None)[-1] == "huge.bin"
    assert "huge.bin" not in httpbench.files_for([small], None)
    assert httpbench.files_for([huge], ["small.html"]) == ["small.html", "huge.bin"]


def test_huge_workloads_are_named_clients_and_a_count_not_seconds():
    assert httpbench.parse_workload("huge1") == ("huge1", "/huge.bin", 1, 0.0, 2)
    assert httpbench.parse_workload("huge4") == ("huge4", "/huge.bin", 4, 0.0, 2)
    assert httpbench.parse_workload("huge1", fetches=3)[4] == 3
    assert httpbench.parse_workload("huge4", fetches=1)[4] == 1
    # The windowed presets are what they were, whatever the count.
    assert httpbench.parse_workload("big1", fetches=9) == ("big1", "/big.bin", 1, 5.0)
    # A count of one's own: CLIENTS, then COUNTx where the seconds go.
    assert httpbench.parse_workload("mine=/huge.bin:2:5x") == (
        "mine",
        "/huge.bin",
        2,
        0.0,
        5,
    )
    for bad in ("m=/x:1:0x", "m=/x:1:-1x", "m=/x:1:x"):
        with pytest.raises(ValueError, match="workload"):
            httpbench.parse_workload(bad)
    with pytest.raises(ValueError, match="at least 1"):
        httpbench.parse_workload("huge1", fetches=0)


def test_the_rate_of_a_counted_load_is_bytes_over_first_start_to_last_end():
    span = httpbench.Span()
    assert span.seconds == 0.0
    span.begin(10.0)
    span.begin(12.0)  # a later start does not move the beginning
    span.end(40.0)
    span.end(35.0)  # an earlier end does not move the end
    assert span.seconds == 30.0
    row = httpbench.row_of(
        httpbench.Load(
            requests=4,
            body_bytes=300_000_000,
            latencies=[1.0, 2.0, 3.0, 4.0],
            seconds=span.seconds,
        ),
        "huge1",
        "/huge.bin",
        2,
    )
    assert row["mbps"] == pytest.approx(10.0)
    assert row["rps"] == pytest.approx(4 / 30.0)
    assert row["p50_ms"] == 2000.0 and row["p99_ms"] == 4000.0


def test_a_counted_load_fetches_each_client_its_count_and_times_the_span(stand):
    server = stand(body=b"y" * 20_000)
    got = httpbench.load_count(server.server_port, "/", clients=3, fetches=4)
    assert got.errors == 0
    assert got.requests == 12 and server.requests == 12
    assert server.connections == 3  # kept alive
    assert got.body_bytes == 12 * 20_000
    assert len(got.latencies) == 12
    assert 0 < got.seconds < 30


def test_a_counted_load_counts_its_errors_and_does_not_hang(stand):
    server = stand()
    got = httpbench.load_count(server.server_port, "/missing", clients=2, fetches=3)
    assert got.requests == 0 and got.errors == 6
    assert got.kinds == {"status 404": 6}


def test_the_patience_for_a_big_file_grows_with_its_size_and_the_clients():
    # 30 s is a timeout for a page; 150 MiB at 0.7 MB/s is 215 s, and four
    # clients share it.
    assert httpbench.patience(1, 1_476_822) < 60
    one = httpbench.patience(1, httpbench.SIZES["huge.bin"])
    four = httpbench.patience(4, httpbench.SIZES["huge.bin"])
    assert one > 215 * 2 and four > 4 * 215 * 2
    assert httpbench.patience(1, 0) == httpbench.REQUEST_TIMEOUT


def test_a_counted_workload_waits_longer_than_a_windowed_one(stand, monkeypatch):
    # A reply that takes longer than REQUEST_TIMEOUT is no error to a
    # counted load whose patience covers it.
    monkeypatch.setattr(httpbench, "REQUEST_TIMEOUT", 0.2)
    monkeypatch.setattr(httpbench, "SLOWEST", 1000.0)  # bytes a second
    server = stand(body=b"z" * 300)
    server.delay = 0.35
    got = httpbench.load_count(server.server_port, "/", clients=1, fetches=1, size=300)
    assert got.errors == 0 and got.requests == 1


# -- the disk for it ----------------------------------------------------------


def test_a_disk_for_huge_needs_a_block_for_each_page_of_the_file_and_a_reserve():
    page = fs.PAGE
    assert httpbench.data_blocks(0) == 0
    assert httpbench.data_blocks(1) == 1
    assert httpbench.data_blocks(page) == 1
    assert httpbench.data_blocks(page + 1) == 2
    assert httpbench.data_blocks(httpbench.SIZES["huge.bin"]) == 7991


def test_the_room_a_disk_has_is_its_free_blocks_less_the_reserve():
    info = {"blocks": 243, "free": list(range(60)), "reserve": 3}
    assert httpbench.room_blocks(info) == 57
    httpbench.check_room(info, {"x": fs.PAGE * 10})
    with pytest.raises(httpbench.RoomError, match="BLOCKS=") as why:
        httpbench.check_room(info, {"x": fs.PAGE * 50})
    # What to build: the blocks the disk uses now, the file's, the reserve
    # of the disk that is built (not this one's) and a margin.
    want = httpbench.blocks_to_build(info, {"x": fs.PAGE * 50})
    assert f"BLOCKS={want}" in str(why.value)
    reserve = min(fs.L["RESERVE_BLOCKS"], want // fs.L["RESERVE_SHARE"])
    assert want == 243 - 60 + 50 + reserve + httpbench.MARGIN_BLOCKS


def test_the_blocks_to_build_for_the_150_mib_file_fit_the_filesystem():
    info = {"blocks": 243, "free": list(range(20)), "reserve": 3}
    need = httpbench.blocks_to_build(info, {"huge.bin": 157_286_400})
    assert 7991 < need <= 19683  # FS_MAX_BLOCKS
    # A disk of 729 blocks or more reserves the cap, 27, not the 9 of the
    # 243-block disk it is made from.
    assert need == (243 - 20) + 7991 + 27 + httpbench.MARGIN_BLOCKS


def test_the_blocks_it_says_to_build_hold_the_files():
    small = fs.Filesystem.new(243)  # make's default size: reserve 243 // 27 = 9
    sizes = {"f.bin": fs.PAGE * 800}
    with pytest.raises(httpbench.RoomError):
        httpbench.check_room(small.info(), sizes)
    blocks = httpbench.blocks_to_build(small.info(), sizes)
    built = fs.Filesystem.new(blocks)  # what `make BLOCKS=<that>` gives
    httpbench.check_room(built.info(), sizes)  # RoomError here is the bug


def test_a_disk_without_room_for_huge_is_refused_before_anything_boots(
    tmp_path, monkeypatch, capsys
):
    disk = tmp_path / "small.img"
    fs.Filesystem.new(243).save(disk)
    huge = httpbench.parse_workload("huge1")
    assert httpbench.files_on_disk(disk, [huge], None) is None
    assert "BLOCKS=" in capsys.readouterr().err
    # The other files need no look at the disk.
    assert httpbench.files_on_disk(disk, [httpbench.parse_workload("big1")], None)
    # main says so with 2, and makes no file set, copies no disk, boots nothing.
    monkeypatch.setenv("DETRYTUS", "/nonesuch/detrytus")

    def never(*_a, **_k):
        raise AssertionError("went on past a disk with no room")

    monkeypatch.setattr(httpbench, "file_set", never)
    monkeypatch.setattr(httpbench, "prepare_disk", never)
    code = httpbench.main(
        [str(disk), "--workload", "huge1", "--out", str(tmp_path / "o.jsonl")]
    )
    assert code == 2
    assert "BLOCKS=" in capsys.readouterr().err


def test_a_counted_run_with_a_failed_fetch_is_failed(stand):
    # Three fetches on one connection; the server drops it, unannounced,
    # after the second, so the third is an error ("closed, reused") and
    # the counted workload delivers 2 of its 3 files.
    server = stand(body=b"q" * 5000, close_after=2, silent=True)
    got = httpbench.load_count(server.server_port, "/", clients=1, fetches=3)
    assert got.requests == 2 and got.errors == 1  # the setup did what it should
    row = httpbench.row_of(got, "mine", "/", 1)
    why = httpbench.failed([row], 0, {"wall": 1.0})
    assert why is not None, "a counted run that lost a fetch was accepted"
    assert "mine" in str(why)


def test_a_counted_run_that_got_all_its_files_is_not_failed(stand):
    server = stand(body=b"q" * 5000)
    got = httpbench.load_count(server.server_port, "/", clients=2, fetches=3)
    row = httpbench.row_of(got, "mine", "/", 2)
    assert row["expected"] == 6
    assert httpbench.failed([row], 0, {"wall": 1.0}) is None


# -- the numbers --------------------------------------------------------------


def test_a_percentile_is_the_nearest_rank():
    data = [float(n) for n in range(1, 101)]
    assert httpbench.percentile(data, 50) == 50.0
    assert httpbench.percentile(data, 99) == 99.0
    assert httpbench.percentile(data, 100) == 100.0
    assert httpbench.percentile([7.0], 99) == 7.0
    assert httpbench.percentile([], 50) != httpbench.percentile([], 50)  # nan


def run_row(cfg, rnd, rps, binary="main", workload="small", **extra):
    return {
        "kind": "run",
        "round": rnd,
        "config": cfg,
        "binary": binary,
        "workload": workload,
        "rps": rps,
        "mbps": rps / 1000,
        "p50_ms": 10.0,
        "p99_ms": 20.0,
        "cpu_s": 5.0,
        "run_wall_s": 10.0,
        "errors": 0,
    } | extra


def test_ratios_are_taken_within_a_round_and_the_median_kept():
    # The host's speed moves between rounds, so a round's own baseline is
    # what a configuration is measured against, not an overall one.
    rows = [
        run_row("base", 1, 100.0),
        run_row("fast", 1, 200.0),
        run_row("base", 2, 50.0),  # a slow round: both halve
        run_row("fast", 2, 100.0),
        run_row("base", 3, 100.0),
        run_row("fast", 3, 100.0),  # fast loses this one
    ]
    by = {s["config"]: s for s in httpbench.summarize(rows, "base")["small"]}
    assert by["base"]["ratio"] == 1.0
    assert by["fast"]["ratio"] == 2.0  # the median of 2, 2, 1
    assert by["fast"]["won"] == (2, 3)
    assert by["fast"]["rps"] == 100.0  # its own median: 200, 100, 100


def test_a_round_the_baseline_missed_is_left_out_of_a_ratio():
    rows = [
        run_row("base", 1, 100.0),
        run_row("other", 1, 300.0),
        run_row("other", 2, 10.0),  # no baseline this round: no ratio
    ]
    by = {s["config"]: s for s in httpbench.summarize(rows, "base")["small"]}
    assert by["other"]["ratio"] == 3.0
    assert by["other"]["won"] == (1, 1)


def test_the_control_is_summarised_like_a_configuration():
    rows = [
        run_row("base", 1, 100.0),
        run_row("base", 1, 110.0, binary="control"),
        run_row("base", 2, 100.0),
        run_row("base", 2, 90.0, binary="control"),
    ]
    got = {s["config"]: s for s in httpbench.summarize(rows, "base")["small"]}
    assert got["control"]["ratio"] == pytest.approx(1.0)  # median of 1.1, 0.9


def test_a_wedged_run_is_not_averaged_in():
    rows = [
        run_row("base", 1, 100.0),
        run_row("a", 1, 100.0),
        {"kind": "wedge", "round": 2, "config": "a"},
        run_row("base", 2, 100.0),
    ]
    by = {s["config"]: s for s in httpbench.summarize(rows, "base")["small"]}
    assert by["a"]["rounds"] == 1


def test_the_table_has_a_row_a_configuration():
    rows = [run_row("base", 1, 100.0), run_row("fast", 1, 200.0)]
    text = httpbench.table(httpbench.summarize(rows, "base"))
    assert "small" in text.splitlines()[0]
    assert len([x for x in text.splitlines() if x.startswith(("base", "fast"))]) == 2


# -- the host -----------------------------------------------------------------


def test_the_host_mix_is_the_performance_levels_where_the_host_has_them():
    answers = {
        "hw.nperflevels": "2",
        "hw.perflevel0.name": "Performance",
        "hw.perflevel0.logicalcpu": "2",
        "hw.perflevel1.name": "Efficiency",
        "hw.perflevel1.logicalcpu": "4",
    }
    assert httpbench.host_cores(lambda key: answers.get(key)) == (
        "Performance x2, Efficiency x4"
    )


def test_the_host_mix_is_the_core_count_where_it_does_not():
    assert httpbench.host_cores(lambda _key: None, cpus=8) == "8 cores"


# -- the client ---------------------------------------------------------------


class Stand(http.server.ThreadingHTTPServer):
    """A server of one body that counts connections and requests."""

    daemon_threads = True

    def __init__(
        self, body: bytes, close_after: int | None = None, silent: bool = False
    ):
        self.body = body
        self.silent = silent
        self.connections = 0
        self.requests = 0
        self.close_after = close_after
        super().__init__(("127.0.0.1", 0), StandHandler)


class StandHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def setup(self):
        super().setup()
        self.server.connections += 1  # type: ignore[attr-defined]
        self.served = 0

    def do_GET(self):
        self.server.requests += 1  # type: ignore[attr-defined]
        self.served += 1
        body = self.server.body  # type: ignore[attr-defined]
        limit = self.server.close_after  # type: ignore[attr-defined]
        time.sleep(getattr(self.server, "delay", 0))  # a slow reply
        closing = limit is not None and self.served >= limit
        self.send_response(200 if self.path != "/missing" else 404)
        self.send_header("Content-Length", str(len(body)))
        if closing and not self.server.silent:  # type: ignore[attr-defined]
            self.send_header("Connection", "close")
        if closing:
            self.close_connection = True
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


@pytest.fixture
def stand():
    made = []

    def start(body=b"x" * 1000, close_after=None, silent=False):
        server = Stand(body, close_after, silent)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        made.append(server)
        return server

    yield start
    for server in made:
        server.shutdown()
        server.server_close()


def test_clients_keep_their_connection_alive(stand):
    server = stand()
    got = httpbench.load(server.server_port, "/", clients=3, seconds=0.5)
    assert got.errors == 0
    assert got.requests > 10
    assert server.connections == 3  # one a client, not one a request
    assert got.body_bytes == got.requests * 1000
    assert len(got.latencies) == got.requests
    assert got.seconds >= 0.5


def test_a_client_opens_another_connection_when_the_server_closes_one(stand):
    server = stand(close_after=4)
    got = httpbench.load(server.server_port, "/", clients=1, seconds=0.5)
    assert got.errors == 0
    assert server.connections > 2
    assert got.requests == server.requests


def test_a_connection_the_server_closed_unannounced_is_an_error_of_its_own(stand):
    server = stand(close_after=3, silent=True)
    got = httpbench.load(server.server_port, "/", clients=1, seconds=0.5)
    assert got.requests > 3
    assert server.connections > 1
    closed = {k: n for k, n in got.kinds.items() if k.startswith("closed")}
    assert closed
    assert "closed, reused" in closed  # a kept connection, dropped
    assert got.errors == sum(got.kinds.values())
    assert all(isinstance(at, float) for at, _ in got.log)  # when, since the start


def test_the_warm_up_and_the_measurement_share_their_connections(stand):
    # A reconnect storm at the boundary is what a measurement of steady
    # state must not contain.
    server = stand()
    got = httpbench.load(server.server_port, "/", clients=3, seconds=0.4, warmup=0.4)
    assert server.connections == 3
    assert got.seconds < 0.7  # the measured phase only
    assert got.requests < server.requests  # the warm-up's are not counted


def test_a_config_named_control_is_refused():
    with pytest.raises(ValueError, match="control"):
        httpbench.parse_config("control=--threads")


def test_a_run_that_ends_before_it_answers_is_exited_with_its_stderr(tmp_path):
    fake = tmp_path / "detrytus"
    fake.write_text("#!/bin/sh\necho 'detrytus: no such disk' >&2\nexit 2\n")
    fake.chmod(0o755)
    disk = tmp_path / "d.img"
    disk.write_bytes(b"")
    settings = httpbench.Settings(settle=0.0, ready_bound=5.0, attempts=3)
    rows = httpbench.run_config(str(fake), disk, "cfg", [], settings, 1)
    assert [r["kind"] for r in rows] == ["exited"]  # not rerun as a wedge
    assert "no such disk" in rows[0]["stderr"]


def test_the_table_gives_the_run_wide_cpu_and_the_cores_it_means():
    rows = [run_row("a", 1, 10.0, run_wall_s=20.0, cpu_s=40.0)]
    s = httpbench.summarize(rows, "a")["small"][0]
    assert s["cores"] == 2.0
    assert "cores" in httpbench.table({"small": [s]})


def test_an_answer_other_than_200_is_an_error_not_a_request(stand):
    server = stand()
    got = httpbench.load(server.server_port, "/missing", clients=1, seconds=0.3)
    assert got.requests == 0
    assert got.errors > 0
    assert set(got.kinds) == {"status 404"}


def test_nothing_listening_is_errors_and_the_load_still_ends():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    got = httpbench.load(port, "/", clients=2, seconds=0.3)
    assert got.requests == 0
    assert got.errors > 0


# -- readiness and the wedge --------------------------------------------------


def test_a_process_that_has_exited_is_a_failed_boot_at_once():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    dead = subprocess.Popen([sys.executable, "-c", "pass"])
    dead.wait()
    with pytest.raises(httpbench.ExitedError, match="exited"):
        httpbench.wait_ready(port, dead, bound=30.0, settle=0.0)


def test_a_boot_that_never_answers_is_a_wedge_after_its_bound():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    s.listen()  # accepts and says nothing: the wedge as seen from outside
    port = s.getsockname()[1]
    alive = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
    try:
        with pytest.raises(httpbench.WedgedError, match="not ready"):
            httpbench.wait_ready(port, alive, bound=1.0, settle=0.0, timeout=0.2)
    finally:
        alive.kill()
        alive.wait()
        s.close()


def test_a_ready_server_is_found_after_the_settle(stand):
    server = stand()
    alive = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
    try:
        waited = httpbench.wait_ready(server.server_port, alive, bound=5.0, settle=0.2)
    finally:
        alive.kill()
        alive.wait()
    assert 0.2 <= waited < 5.0


def test_a_wedged_run_is_run_again_and_noted(monkeypatch):
    calls = []

    def one(*_args, **_kwargs):
        calls.append(1)
        if len(calls) == 1:
            raise httpbench.WedgedError("not ready in 60 s")
        return [{"kind": "run", "workload": "small"}]

    monkeypatch.setattr(httpbench, "one_run", one)
    rows = httpbench.run_config(
        "detrytus", Path("d"), "cfg", [], httpbench.Settings(), round_no=1
    )
    assert [r["kind"] for r in rows] == ["wedge", "run"]
    assert rows[0]["config"] == "cfg" and "not ready" in rows[0]["why"]


def test_a_run_that_wedges_every_time_is_given_up_not_averaged(monkeypatch):
    def one(*_args, **_kwargs):
        raise httpbench.WedgedError("not ready in 60 s")

    monkeypatch.setattr(httpbench, "one_run", one)
    settings = httpbench.Settings(attempts=2)
    rows = httpbench.run_config("detrytus", Path("d"), "cfg", [], settings, 1)
    assert [r["kind"] for r in rows] == ["wedge", "wedge"]


# -- the matrix ---------------------------------------------------------------


def test_each_round_runs_every_configuration_once_in_a_random_order():
    names = ["a", "b", "c", "control"]
    orders = [httpbench.round_order(names, seed=1, round_no=r) for r in range(1, 9)]
    assert all(sorted(o) == sorted(names) for o in orders)
    assert len({tuple(o) for o in orders}) > 1  # not one order every round
    assert orders == [
        httpbench.round_order(names, seed=1, round_no=r) for r in range(1, 9)
    ]


# -- the benchmark's stats lines, as httpbench reads them ---------------------


def test_the_stats_of_a_run_are_the_benchmarks_reading():
    line = "\ndetrytus: 3.250 s, exit 0, instret 0:100 -1:50, compiled 0:90 -1:1\n"
    got = httpbench.stats_of(line)
    assert got == {
        "unit": "instructions retired",
        "count": 150,
        "wall": 3.25,
        "instret": {"0": 100, "-1": 50},
        "compiled": {"0": 90, "-1": 1},
    }
    assert httpbench.stats_of("no line") is None
    assert benchmark.measure(line) is not None


# -- the smoke test -----------------------------------------------------------


def detrytus_binary() -> str | None:
    return os.environ.get("DETRYTUS") or shutil.which("detrytus")


@pytest.mark.skipif(detrytus_binary() is None, reason="no detrytus")
def test_httpbench_boots_httpd_serves_it_and_measures(tmp_path):
    """The real thing, short: a disk with httpd and dhcp enabled, detrytus
    run --live --net user --forward, a few clients for a second, and the
    stats line back after stdin closes. One hart, rounds: the slowest and
    the simplest configuration."""
    made = kernel.bin_disk(
        blocks=729,
        etc_init="pipe\nnet\nip\n/sbin/svcd\n",
        users=True,
    )[0]
    image = fs.Filesystem.load(made)
    boot = fs.kernel(kernel.ROOT / "shell.s")
    image.set_boot(fs.boot_image(boot), fs.boot_entry(boot))
    image.save(made)
    out = tmp_path / "out.jsonl"
    tool = subprocess.Popen(
        [
            sys.executable,
            str(kernel.ROOT / "tools" / "httpbench.py"),
            str(made),
            "--config",
            "rounds=",
            "--workload",
            "tiny=/small.html:2:1",
            "--files",
            "small.html",
            "--settle",
            "2",
            "--warmup",
            "1",
            "--rounds",
            "1",
            "--out",
            str(out),
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,  # detrytus is its child: one group to kill
    )
    try:
        stdout, stderr = tool.communicate(timeout=300)
    except subprocess.TimeoutExpired:
        os.killpg(tool.pid, signal.SIGKILL)
        tool.wait()
        raise
    assert tool.returncode == 0, stdout + stderr
    rows = [json.loads(line) for line in out.read_text().splitlines()]
    meta = [r for r in rows if r["kind"] == "meta"]
    runs = [r for r in rows if r["kind"] == "run"]
    assert len(meta) == 1 and meta[0]["host"]["cores"]
    assert len(runs) == 1
    run = runs[0]
    assert run["errors"] == 0 and run["rps"] > 0 and run["requests"] > 0
    assert run["p50_ms"] > 0 and run["cpu_s"] > 0
    assert run["stats"]["unit"] == "steps" and run["stats"]["count"] > 0
    assert re.search(r"tiny\b", stdout)


# -- a reply that is not whole, and a machine that dies under load -------------


def raw_server(answer: bytes) -> tuple[socket.socket, int]:
    """A server that reads a request, writes `answer`, and closes."""
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("127.0.0.1", 0))
    listener.listen(16)

    def serve() -> None:
        while True:
            try:
                conn, _ = listener.accept()
            except OSError:
                return
            with conn:
                try:
                    conn.recv(4096)
                    conn.sendall(answer)
                except OSError:
                    pass

    threading.Thread(target=serve, daemon=True).start()
    return listener, listener.getsockname()[1]


def test_a_reply_cut_off_after_its_status_line_is_not_a_request():
    listener, port = raw_server(b"HTTP/1.1 200 OK\r\n")
    try:
        got = httpbench.load(port, "/", clients=1, seconds=0.3)
    finally:
        listener.close()
    assert got.requests == 0
    assert got.errors > 0


def test_a_body_cut_short_is_not_counted_as_a_closed_idle_connection():
    listener, port = raw_server(
        b"HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n" + b"x" * 400
    )
    try:
        got = httpbench.load(port, "/", clients=1, seconds=0.3)
    finally:
        listener.close()
    assert got.requests == 0
    assert got.errors > 0
    assert "closed" not in got.kinds
    assert "short body" in got.kinds


FAKE = textwrap.dedent(
    """\
    import http.server, os, sys, threading, time
    port = int(sys.argv[sys.argv.index("--forward") + 1].split(":")[0])

    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Length", "5")
            self.end_headers()
            self.wfile.write(b"hello")
        def log_message(self, *a):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), H)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    time.sleep(0.5)
    sys.stderr.write("detrytus: internal error: boom\\n")
    os._exit(3)  # dies under load, no --stats line
    """
)


def test_a_machine_that_dies_during_the_load_is_not_a_measurement(tmp_path):
    fake = tmp_path / "fake.py"
    fake.write_text(FAKE)
    detrytus = tmp_path / "detrytus"
    detrytus.write_text(f'#!/bin/sh\nexec {sys.executable} {fake} "$@"\n')
    detrytus.chmod(0o755)
    disk = tmp_path / "d.img"
    disk.write_bytes(b"")
    settings = httpbench.Settings(
        settle=0.0,
        warmup=0.0,
        ready_bound=5.0,
        attempts=1,
        workloads=(("w", "/small.html", 2, 1.5),),
    )
    rows = httpbench.run_config(str(detrytus), Path(disk), "cfg", [], settings, 1)
    assert [r for r in rows if r["kind"] == "run"] == []
    assert [r["kind"] for r in rows] == ["failed"]
    assert "boom" in rows[0]["stderr"]


PERIOD = 0.3


class Slow(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        time.sleep(PERIOD)
        self.send_response(200)
        self.send_header("Content-Length", "1000")
        self.end_headers()
        self.wfile.write(b"x" * 1000)

    def log_message(self, *_args):
        pass


@pytest.mark.parametrize("warmup", [0.0, 0.29, 0.59])
def test_a_slow_answer_rate_is_the_server_rate_wherever_the_boundary_falls(warmup):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Slow)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        got = httpbench.load(
            server.server_port, "/", clients=1, seconds=0.6, warmup=warmup
        )
    finally:
        server.shutdown()
        server.server_close()
    assert got.requests / got.seconds == pytest.approx(1 / PERIOD, rel=0.15)


def fake_machine(tmp_path, source: str) -> tuple[str, Path]:
    """A `detrytus` that runs `source` (python) with the argument list."""
    script = tmp_path / "fake.py"
    script.write_text(textwrap.dedent(source))
    fake = tmp_path / "detrytus"
    fake.write_text(f'#!/bin/sh\nexec {sys.executable} {script} "$@"\n')
    fake.chmod(0o755)
    disk = tmp_path / "d.img"
    disk.write_bytes(b"")
    return str(fake), disk


HANGS = """\
    import http.server, sys, threading, time
    port = int(sys.argv[sys.argv.index("--forward") + 1].split(":")[0])
    count = [0]

    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        def do_GET(self):
            count[0] += 1
            if self.path == "/w" and count[0] % 2:
                time.sleep(5)  # every other request of the workload hangs
            self.send_response(200)
            self.send_header("Content-Length", "5")
            self.end_headers()
            self.wfile.write(b"hello")
        def log_message(self, *a):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), H)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    sys.stdin.read()  # until stdin closes
    sys.stderr.write("\\ndetrytus: 5 steps, exit 0\\n")
"""


def test_a_run_with_a_request_that_timed_out_is_failed_not_measured(
    tmp_path, monkeypatch
):
    # Some requests are answered, the exit is 0 and the stats line is
    # there: only the timeout is what makes this run a failure.
    monkeypatch.setattr(httpbench, "REQUEST_TIMEOUT", 0.3)
    fake, disk = fake_machine(tmp_path, HANGS)
    settings = httpbench.Settings(
        settle=0.0,
        warmup=0.0,
        ready_bound=5.0,
        attempts=1,
        workloads=(("w", "/w", 2, 1.5),),
    )
    rows = httpbench.run_config(fake, disk, "cfg", [], settings, 1)
    assert [r["kind"] for r in rows] == ["failed"]
    assert "timed out" in rows[0]["why"]


def test_a_taken_port_is_retried_once_not_without_end(monkeypatch):
    calls = []

    def one(*_args, **_kwargs):
        calls.append(1)
        if len(calls) > 4:
            raise RuntimeError("retried without bound")
        why = httpbench.ExitedError("the process exited (2) before it answered")
        why.stderr = "detrytus: Address already in use"
        raise why

    monkeypatch.setattr(httpbench, "one_run", one)
    settings = httpbench.Settings(attempts=3)
    rows = httpbench.run_config("d", Path("d"), "cfg", [], settings, 1)
    assert len(calls) == 2
    assert [r["kind"] for r in rows] == ["exited", "exited"]


def test_exited_and_wedged_are_siblings_not_one_kind_of_the_other():
    assert not issubclass(httpbench.ExitedError, httpbench.WedgedError)
    assert issubclass(httpbench.ExitedError, httpbench.RunError)


def test_a_reset_connection_says_whether_it_had_been_used():
    kind = httpbench.kind_of
    assert kind(ConnectionResetError(), True) == "ConnectionResetError, reused"
    assert kind(BrokenPipeError(), False) == "BrokenPipeError, fresh"
    assert kind(TimeoutError(), True) == "TimeoutError"  # failed() looks for it
    assert kind(IndexError(), False) == "bad head"
    assert kind(ValueError(), False) == "bad head"


class Idle(http.server.BaseHTTPRequestHandler):
    """Closes a connection idle for 0.4 s, as httpd closes one idle past
    its keepalive. The first connection's requests are quick; the others'
    are slow, so that the first client waits at the gate."""

    protocol_version = "HTTP/1.1"
    timeout = 0.4

    def setup(self):
        super().setup()
        self.nth = self.server.opened = getattr(self.server, "opened", 0) + 1

    def do_GET(self):
        time.sleep(0.05 if self.nth == 1 else 1.2)
        self.send_response(200)
        self.send_header("Content-Length", "5")
        self.end_headers()
        self.wfile.write(b"hello")

    def log_message(self, *_args):
        pass


def test_a_client_that_waited_at_the_gate_does_not_reuse_a_connection_httpd_closed(
    monkeypatch,
):
    # Keep-alive closes a connection idle past its limit, and a client
    # waiting for the slowest has been idle that long: its first measured
    # request would be an error of the tool's making.
    monkeypatch.setattr(httpbench, "IDLE_REUSE", 0.2)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Idle)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        got = httpbench.load(
            server.server_port, "/", clients=2, seconds=0.5, warmup=0.3
        )
    finally:
        server.shutdown()
        server.server_close()
    assert got.errors == 0, got.kinds
    assert got.requests > 0


def test_the_measured_window_is_its_length_from_the_gate_not_from_the_warm_up():
    # The warm-up ends at 0.1 s but the gate opens when the request in
    # flight is answered, at 0.3 s: the window runs from there.
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Slow)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        got = httpbench.load(
            server.server_port, "/", clients=1, seconds=0.5, warmup=0.1
        )
    finally:
        server.shutdown()
        server.server_close()
    assert got.seconds >= 0.5


# The fields of a windowed run line as they were before counted workloads
# (a90b422's row_of): a counted run adds `expected`, a windowed one does not.
WINDOWED_FIELDS = [
    "workload",
    "path",
    "clients",
    "requests",
    "errors",
    "error_kinds",
    "error_log",
    "rps",
    "mbps",
    "p50_ms",
    "p99_ms",
    "wall",
    "client_cpu_s",
]


def test_a_windowed_row_has_the_fields_it_had(stand):
    server = stand()
    got = httpbench.load(server.server_port, "/", clients=1, seconds=0.2)
    assert list(httpbench.row_of(got, "small", "/", 1)) == WINDOWED_FIELDS
