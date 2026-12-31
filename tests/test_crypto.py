"""trycrypto (crates/trycrypto): the RustCrypto and dalek primitives,
as detrytus ll translates them and lib/tryst-crypto.rs gives them to
Tryst, give the answers the host's do (tests/tstcrypto.tst; the expected
values are Python's hashlib and the cryptography package's for the same
inputs), and the kernel's random() gives bytes."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

TSTCRYPTO = ROOT / "tests" / "tstcrypto.tst"

EXPECTED = {
    # hashlib.sha256(b"abc") and of nothing
    "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    "nothing": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    # hmac.digest(b"key", b"abc", "sha1")
    "hmacsha1": "4fd0b215276ef12f2b3e4c8ecac2811498b656fc",
    # X25519PrivateKey.from_private_bytes(bytes([7] * 32)).public_key()
    "x25519": "13be4feaeaf204c7fd3358fc9c00721881d174278128227ec674f37f7fe97b6d",
    # Ed25519PrivateKey.from_private_bytes(bytes([9] * 32)): key, sign(b"abc")
    "ed25519pub": "fd1724385aa0c75b64fb78cd602fa1d991fdebf76b13c58ed702eac835e9f618",
    "ed25519sig": "d2a9243cb1b3ebbfcd8fb676869d20e232ad83e288b4b136c304c3788d9f36f9"
    "0863b014b3204e3bc9cbd0d211ffb50f2b58fe81c6c09334430b4eaf2dd4870f",
    # Other data, another signature, and a key of low order do not pass.
    "verify": "true",
    "otherdata": "false",
    "othersig": "false",
    "weak": "false",
    # ChaCha20 (key [1] * 32, 64-bit nonce [2] * 8, counter 0) of 40 zeros
    "chacha": "d24bd57e2b02c85787f3d6528c83bb5aa3238046700a30ccf90a9df5"
    "e68a2ccba62b9fb911e025d9",
    "block": "true",  # the stream from block 1 is what follows block 0's
    # Poly1305.generate_tag(bytes([3] * 32), b"hello world")
    "poly": "d0854dccba803090fea17d9349504f8f",
    "tag": "true",
    "othertag": "false",
    # base64.b64encode(b"any carnal pleas"); without its padding it is none.
    "base64": "YW55IGNhcm5hbCBwbGVhcw==",
    "unbase64": "any carnal pleas",
    "badbase64": "0",
    # RFC 4251, 5: 0, 7f with zeros before it, and 80, which gets one.
    "mpint": "00000000000000017f000000020080",
    # An octet as it is, a character past 255 as its UTF-8.
    "octets": "61e9e282ac",
}


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def test_primitives_give_the_hosts_answers(shell):
    disk = bin_disk(programs=(TSTCRYPTO,))
    result = run_image(shell, input="tstcrypto\n", disk=disk, max_steps=500_000_000)
    assert result.exit_code == 0, result.console
    got = dict(re.findall(r"^(\w+) (.+)$", result.after_boot, re.MULTILINE))
    for name, want in EXPECTED.items():
        assert got.get(name) == want, name
    # Random bytes: 32 of them, not all the same (a 2^-248 chance).
    random = bytes.fromhex(got["random"])
    assert len(random) == 32 and len(set(random)) > 1
