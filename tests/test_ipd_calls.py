"""What the IP server's translation calls (servers/ipd/ipd-rust.s, #222).

As the file server's (tests/test_fsd_calls.py, whose reader this uses):
a `Word` operation is one of the machine's builtins only while it is
inlined, so ipd calls nothing over trynum's types; a word divides with
the machine's `div`, so ipd calls none of the translator's 64-bit
division helpers, which an `i64` division or remainder costs; and every
call has a name the tests above can see. The tests build the
translation (conftest), so these read the one the suite runs."""

import re

from tests.test_fsd_calls import INDIRECT, calls
from tools import server

IPD = server.SERVERS["ipd"]


def test_the_ip_server_calls_nothing_over_trynum():
    found = calls(IPD.out.read_text())
    over = {name: sorted(by) for name, by in found.items() if "trynum" in name}
    assert over == {}


def test_the_ip_server_calls_nothing_through_a_register():
    # Where the target has no name, the test above cannot see it.
    assert INDIRECT not in calls(IPD.out.read_text())


def test_the_ip_server_divides_without_the_64_bit_helpers():
    found = calls(IPD.out.read_text())
    helpers = {
        name: sorted(by)
        for name, by in found.items()
        if re.search(r"ll\$[su](div|rem)64", name)
    }
    assert helpers == {}
