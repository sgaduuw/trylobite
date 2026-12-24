"""The servers tools/server.py builds: each one's source, output, entry,
prefix and stack, and which one a bare run builds."""

import re
import shutil
from pathlib import Path

import pytest

from tools import server
from tools.kernel import BuildError


def test_the_file_server_is_described():
    fsd = server.SERVERS["fsd"]
    assert isinstance(fsd, server.TrystServer)
    assert fsd.root == Path("tryst/fsd/lib.tst")
    assert fsd.crates == {"tryfs": Path("tryst/tryfs/lib.tst")}
    assert fsd.out == server.ROOT / "servers" / "fsd" / "fsd-tryst.s"
    assert (fsd.entry, fsd.prefix) == ("fs$fsd_main", "fs$")
    assert fsd.asm == tuple(
        server.ROOT / "servers" / "fsd" / f
        for f in ("fsd.s", "fs_sum.s", "fs_find.s", "fs_tryst.s", "fs_tcopy.s")
    )
    assert fsd.recursive == {"Fs.walk$": 8}
    assert fsd.stack_pages_symbol == "FS_STACK_PAGES"


def test_the_disk_server_is_described():
    diskd = server.SERVERS["diskd"]
    assert isinstance(diskd, server.TrystServer)
    assert diskd.root == Path("tryst/diskd/lib.tst")
    assert diskd.crates == {
        "layout": Path("tryst/tryfs/layout.tst"),
        "trysrv": Path("tryst/trysrv/lib.tst"),
    }
    assert diskd.out == server.ROOT / "servers" / "diskd" / "diskd-tryst.s"
    assert (diskd.entry, diskd.prefix) == ("dk$diskd_main", "dk$")
    assert diskd.asm == (server.ROOT / "servers" / "diskd" / "diskd.s",)
    assert diskd.recursive == {}
    # No stack pages of its own: its image's first page's lower half alone.
    assert diskd.stack_pages_symbol is None
    assert server.stack_budget(diskd) == 9840


def test_the_network_server_is_described():
    netd = server.SERVERS["netd"]
    assert isinstance(netd, server.TrystServer)
    assert netd.root == Path("tryst/netd/lib.tst")
    assert netd.crates == {
        "layout": Path("tryst/tryfs/layout.tst"),
        "trysrv": Path("tryst/trysrv/lib.tst"),
    }
    assert netd.out == server.ROOT / "servers" / "netd" / "netd-tryst.s"
    assert (netd.entry, netd.prefix) == ("nt$netd_main", "nt$")
    assert netd.asm == (server.ROOT / "servers" / "netd" / "netd.s",)
    assert netd.recursive == {}
    assert netd.stack_pages_symbol is None
    assert server.stack_budget(netd) == 9840


def test_the_pipe_server_is_described():
    piped = server.SERVERS["piped"]
    assert isinstance(piped, server.TrystServer)
    assert piped.root == Path("tryst/piped/lib.tst")
    assert piped.crates == {
        "layout": Path("tryst/tryfs/layout.tst"),
        "trysrv": Path("tryst/trysrv/lib.tst"),
    }
    assert piped.out == server.ROOT / "servers" / "piped" / "piped-tryst.s"
    assert (piped.entry, piped.prefix) == ("pp$piped_main", "pp$")
    assert piped.asm == (server.ROOT / "servers" / "piped" / "piped.s",)
    assert piped.recursive == {}
    assert piped.stack_pages_symbol is None
    assert server.stack_budget(piped) == 9840


def test_the_console_server_is_described():
    consd = server.SERVERS["consd"]
    assert isinstance(consd, server.TrystServer)
    assert consd.root == Path("tryst/consd/lib.tst")
    assert consd.crates == {
        "layout": Path("tryst/tryfs/layout.tst"),
        "trysrv": Path("tryst/trysrv/lib.tst"),
    }
    assert consd.out == server.ROOT / "servers" / "consd" / "consd-tryst.s"
    assert (consd.entry, consd.prefix) == ("cn$consd_main", "cn$")
    assert consd.asm == (server.ROOT / "servers" / "consd" / "consd.s",)
    assert consd.recursive == {}
    assert consd.stack_pages_symbol is None
    assert server.stack_budget(consd) == 9840


def test_init_is_described():
    init = server.SERVERS["init"]
    assert isinstance(init, server.TrystServer)
    assert init.root == Path("tryst/init/lib.tst")
    assert init.crates == {
        "layout": Path("tryst/tryfs/layout.tst"),
        "trysrv": Path("tryst/trysrv/lib.tst"),
    }
    assert init.out == server.ROOT / "servers" / "init" / "init-tryst.s"
    assert (init.entry, init.prefix) == ("init$init_main", "init$")
    assert init.asm == (server.ROOT / "servers" / "init" / "init.s",)
    assert init.recursive == {}
    assert init.stack_pages_symbol is None
    assert server.stack_budget(init) == 9840


def test_each_tryst_server_panics_through_its_own_host():
    # One symbol table for the image: by its bare name, one server's panic
    # would jump to another's tryst_panic, an address where its own process
    # has other code.
    tryst = [s for s in server.SERVERS.values() if isinstance(s, server.TrystServer)]
    assert {s.name for s in tryst} == {"fsd", "diskd", "netd", "piped", "consd", "init"}
    for s in tryst:
        text = s.out.read_text()  # conftest built it
        assert f"call  {s.prefix}tryst_panic\n" in text
        assert not re.search(r"(?<![\w$.])tryst_panic", text), s.name
        hosts = [p for p in s.asm if f"\n{s.prefix}tryst_panic:" in p.read_text()]
        assert len(hosts) == 1, s.name


def test_the_ip_server_is_described():
    ipd = server.SERVERS["ipd"]
    assert isinstance(ipd, server.RustServer)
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


def test_the_rust_translation_has_its_own_system_call_entry():
    # lib/rust-sys.s, prefixed as the translation (conftest built it):
    # its labels, and never the instruction its entry makes.
    s = server.SERVERS["ipd"]
    text = s.out.read_text()
    for label in ("syscall", "rt_words", "abort"):
        assert text.count(f"\n{s.prefix}{label}:") == 1
    assert "\n        sys\n" in text
    assert f"{s.prefix}sys\n" not in text


def test_each_rust_server_has_its_own_work_directory():
    rust = [s for s in server.SERVERS.values() if isinstance(s, server.RustServer)]
    assert {server.work_dir(s).name.split("-")[1] for s in rust} == {"ipd"}


@pytest.fixture
def built(monkeypatch):
    """What a run of server.main asked build for: (server name, out,
    source root, checks)."""
    asked = []
    monkeypatch.setattr(server, "build", lambda *args: asked.append(args))
    return asked


def test_a_bare_run_builds_the_file_server(built):
    assert server.main([]) == 0
    assert built == [("fsd", server.SERVERS["fsd"].out, server.ROOT, False)]


def test_a_run_names_its_server_and_where_to_write(built):
    assert server.main(["--server", "ipd", "-o", "x.s"]) == 0
    assert built == [("ipd", Path("x.s"), server.ROOT, False)]
    assert server.main(["--server", "ipd"]) == 0
    assert built[-1] == ("ipd", server.SERVERS["ipd"].out, server.ROOT, False)
    assert server.main(["--tryst-root", "elsewhere"]) == 0
    assert built[-1] == ("fsd", server.SERVERS["fsd"].out, Path("elsewhere"), False)
    assert server.main(["--checks"]) == 0
    assert built[-1] == ("fsd", server.SERVERS["fsd"].out, server.ROOT, True)


def test_an_unknown_server_is_refused(built):
    with pytest.raises(SystemExit):
        server.main(["--server", "nope"])
    assert built == []


def test_a_source_root_is_a_tryst_servers_alone(built):
    # The IP server builds from the repository's crate: a root for it is a
    # mistake, said, not ignored.
    with pytest.raises(SystemExit):
        server.main(["--server", "ipd", "--tryst-root", "elsewhere"])
    assert built == []


def test_build_refuses_a_source_root_for_a_rust_server(tmp_path):
    with pytest.raises(BuildError, match="ipd is Rust"):
        server.build("ipd", tmp_path / "x.s", root=tmp_path)
    assert not (tmp_path / "x.s").exists()


def test_checks_are_a_tryst_servers_alone(built):
    # detrytus tryst's debug asserts: a Rust server has none to build in.
    with pytest.raises(SystemExit):
        server.main(["--server", "ipd", "--checks"])
    assert built == []


def test_build_refuses_checks_for_a_rust_server(tmp_path):
    with pytest.raises(BuildError, match="ipd is Rust"):
        server.build("ipd", tmp_path / "x.s", checks=True)
    assert not (tmp_path / "x.s").exists()


def through_a_pointer(depth: int) -> str:
    """ipd_main calls f, which calls g only through a pointer, g's
    address in data as the translation writes a vtable."""
    return f"""
ipd_main:
        addi  sp, sp, -366
        call  f
f:
        addi  sp, sp, -6
        lw    t4, 0(a0)
        jalr  ra, 0(t4)
        addi  sp, sp, 6
        ret
g:
        addi  sp, sp, -{depth - 372}
        addi  sp, sp, {depth - 372}
        ret
vtable:
        .tryte (g) % 256, (g) / 256 % 256, (g) / 65536 % 256, (g) / 16777216 % 256
"""


def test_a_call_through_a_pointer_counts_against_the_stack():
    # The Rust translation's walk (no headers): the IP server's.
    ipd = server.SERVERS["ipd"]
    stack = server.stack_budget(ipd)
    with pytest.raises(BuildError):
        server.check_stack(through_a_pointer(stack + 3), ipd)
    assert server.check_stack(through_a_pointer(stack), ipd) == stack
    # Any entry of a vtable's line, not only its first.
    shallow = (
        through_a_pointer(stack + 3).replace(
            ".tryte (g) % 256,", ".tryte (h) % 256, (h) / 256 % 256, (g) % 256,"
        )
        + "h:\n        ret\n"
    )
    with pytest.raises(BuildError):
        server.check_stack(shallow, ipd)


def test_the_disk_server_builds_from_a_root_of_its_own(tmp_path):
    # A root with no tryst/tryfs, where the layout it names is written.
    root = tmp_path / "root"
    (root / "tryst" / "diskd").mkdir(parents=True)
    (root / "tryst" / "diskd" / "lib.tst").write_text(
        "pub fn diskd_main() -> Word { layout::PAGE }\n"
    )
    out = server.build("diskd", tmp_path / "x.s", root=root)
    assert "\ndk$diskd_main:\n" in out.read_text()


def test_a_server_gets_the_crates_its_crates_name(tmp_path):
    # tryst/trysrv names layout, whether or not the server does.
    root = tmp_path / "root"
    shutil.copytree(server.ROOT / "tryst" / "trysrv", root / "tryst" / "trysrv")
    (root / "tryst" / "diskd").mkdir()
    (root / "tryst" / "diskd" / "lib.tst").write_text(
        "pub fn diskd_main() { trysrv::exit(0) }\n"
    )
    server.build("diskd", tmp_path / "x.s", root=root)
