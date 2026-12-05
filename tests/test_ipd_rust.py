"""The IP server in Rust (user/rust/ipd, its wrapper user/ipd-rs.s), built
next to the assembly server (user/ipd.s) while it is ported:
TRYLOBITE_IPD=rust boots it in the assembly server's place. These tests
set it themselves, so they run the Rust server in every run."""

import pytest

from tests.test_files import L, report, said
from tests.test_ip import ip_call, run


@pytest.fixture(autouse=True)
def rust_ipd(monkeypatch):
    monkeypatch.setenv("TRYLOBITE_IPD", "rust")


# A lookup of "ip", waiting for it to register: its protocol, or the error.
LOOKUP_IP = """
        li    a0, SYS_LOOKUP
        la    a1, ipname
        li    a2, LOOKUP_WAIT
        sys
        bltz  a0, 1f
        mv    a0, a1
1:"""


def test_rust_ipd_registers():
    result = run(
        report(
            LOOKUP_IP,
            ip_call("IP_ADDRESS"),
            ip_call("99"),  # no such operation
            data='ipname: .string "ip"',
        )
    )
    assert "ip$ipd_main" in result.image.labels  # the Rust server, not ipd.s
    assert said(result) == [L["IP_PROTOCOL"], 0, L["E_INVAL"]], result.console
    assert result.exit_code == 0
