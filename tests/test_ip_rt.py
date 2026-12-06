"""The IP server's runtime (servers/ipd/ip_rt.s) is the file server's, relabelled:
memcpy and memmove from servers/fsd/fs_copy.s, memset, memcmp and bcmp from
servers/fsd/fsd.s. Sharing one copy is left for later; until then a fix to one
must be made to the other, and this says when it was not."""

import re

from tests.kernel import ROOT

FSD = ROOT / "servers" / "fsd"
IPD = ROOT / "servers" / "ipd"


def code(text: str) -> list[str]:
    """The instructions and labels: comments, blank lines and the spaces
    that line them up left out."""
    lines = (line.split("#", 1)[0] for line in text.splitlines())
    return [" ".join(line.split()) for line in lines if line.strip()]


def relabelled(text: str) -> str:
    """The file server's names as the IP server's runtime has them."""
    return text.replace("fs$", "ip$").replace("FS_I32_MASK", "IP_I32_MASK")


def fsd_runtime() -> str:
    """servers/fsd/fsd.s from fs$memset: to the .nocompress after fs$memcmp."""
    text = (FSD / "fsd.s").read_text()
    found = re.search(r"^fs\$memset:.*?(?=^\s*\.nocompress)", text, re.M | re.S)
    assert found, "servers/fsd/fsd.s has no memset to memcmp"
    return found[0]


def test_the_ip_runtime_is_the_file_servers_relabelled():
    fs = relabelled((FSD / "fs_copy.s").read_text() + fsd_runtime())
    assert code((IPD / "ip_rt.s").read_text()) == code(fs)
