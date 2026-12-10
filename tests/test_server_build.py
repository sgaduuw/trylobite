"""The servers tools/server.py builds Rust for: each one's crate, output,
entry, prefix and stack, and which one a bare run builds."""

from pathlib import Path

import pytest

from tools import server


def test_the_file_server_is_described_as_it_always_was():
    fsd = server.SERVERS["fsd"]
    assert fsd.crate == server.ROOT / "servers" / "fsd"
    assert fsd.out == server.ROOT / "servers" / "fsd" / "fsd-rust.s"
    assert (fsd.entry, fsd.prefix) == ("fsd_main", "fs$")
    assert fsd.crates == ("fsd", "tryfs", "trysys", "trynum", "core")
    assert fsd.asm == tuple(
        server.ROOT / "servers" / "fsd" / f
        for f in ("fsd.s", "fs_sum.s", "fs_find.s", "fs_copy.s")
    )
    assert fsd.recursive == {"4walk": 8}
    assert fsd.stack_pages_symbol == "FS_STACK_PAGES"


def test_the_ip_server_is_described():
    ipd = server.SERVERS["ipd"]
    assert ipd.crate == server.ROOT / "servers" / "ipd"
    assert ipd.out == server.ROOT / "servers" / "ipd" / "ipd-rust.s"
    assert (ipd.entry, ipd.prefix) == ("ipd_main", "ip$")
    assert ipd.crates == ("ipd", "trysys", "trynum", "core")
    assert ipd.asm == tuple(
        server.ROOT / "servers" / "ipd" / f
        for f in ("ipd.s", "ip_sum.s", "ip_copy.s", "ip_order.s", "ip_rt.s")
    )
    assert ipd.recursive == {}
    assert ipd.stack_pages_symbol == "IP_STACK_PAGES"


@pytest.mark.parametrize("name", ["fsd", "ipd"])
def test_each_servers_translation_has_its_own_system_call_entry(name):
    # lib/rust-sys.s, prefixed as the translation (conftest built it):
    # its labels, and never the instruction its entry makes.
    s = server.SERVERS[name]
    text = s.out.read_text()
    for label in ("syscall", "rt_words", "abort"):
        assert text.count(f"\n{s.prefix}{label}:") == 1
    assert "\n        sys\n" in text
    assert f"{s.prefix}sys\n" not in text


def test_each_server_has_its_own_work_directory():
    names = {server.work_dir(s).name.split("-")[1] for s in server.SERVERS.values()}
    assert names == {"fsd", "ipd"}


@pytest.fixture
def built(monkeypatch):
    """What a run of server.main asked build for: (server name, out)."""
    asked = []
    monkeypatch.setattr(server, "build", lambda *args: asked.append(args))
    return asked


def test_a_bare_run_builds_the_file_server(built):
    assert server.main([]) == 0
    assert built == [("fsd", server.SERVERS["fsd"].out)]


def test_a_run_names_its_server_and_where_to_write(built):
    assert server.main(["--server", "ipd", "-o", "x.s"]) == 0
    assert built == [("ipd", Path("x.s"))]
    assert server.main(["--server", "ipd"]) == 0
    assert built[-1] == ("ipd", server.SERVERS["ipd"].out)


def test_an_unknown_server_is_refused(built):
    with pytest.raises(SystemExit):
        server.main(["--server", "nope"])
    assert built == []
