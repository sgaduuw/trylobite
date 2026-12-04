"""The lookup a CALL_ line of tests/kernel.py expands to: one that fails is
not a pid."""

from tests.kernel import LOOKUP_FAILED, _call_lookup, run


def test_a_call_whose_lookup_fails_does_not_call_a_bogus_pid():
    # An empty name: lookup gives E_INVAL. The expansion must stop with
    # LOOKUP_FAILED, not call process -10 (E_NOPROC, after which the program
    # would carry on and exit 0).
    init = f"""
{_call_lookup("", "empty", "look")}
        li    a0, SYS_EXIT
        li    a1, 0
        sys
empty:  .string ""
"""
    assert run(init).code_of(0) == LOOKUP_FAILED
