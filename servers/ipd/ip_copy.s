# The IP server's octet copy, alone in a file so that a test can
# assemble it without the server (tests/test_ipd_copy.py): servers/ipd/ipd.s
# includes it.

# ip_tcopy: copy a2 trytes from a0 to a1 as through a temporary, so the
# two may overlap either way: tmove (detrytus isa.md 7.14), which copies
# every tryte as it is, octet or not. Clobber a0..a2.
ip_tcopy:
        tmove a1, a0, a2
        ret
