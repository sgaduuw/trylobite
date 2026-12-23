# 2026-12-04 · recv gives its word in a1

Batch D of the signalling audit, item 10, Dax's ruling, approved by
Eelco. `recv` returned the value in `a0`, and `E_INTR` in `a0` when a
caught signal cut the wait short, so a sent −28 could not be told from
an interruption: a program that sends any word, as `recv` allows, would
take it for a signal and call again, losing the message.

- **The status in `a0`, the word in `a1`**, as `wait` gives its status
  and an exit code. `send`'s direct delivery to a receiver waiting in
  `recv` and `recv`'s mailbox path set `a0` to 0 and `a1` to the value;
  the `E_INTR` path is unchanged.
- **Callers**: `user/ping.s` takes pong's number from `a1`, and
  `user/pong.s` its digit from `a1`, read before `a1` becomes the
  message's address. trystd has no `recv`. The tests that read the word
  read `a1`; those that only wait are unchanged. The first sweep missed
  `tests/test_kill.py`'s driver test, which then killed process 0, init,
  and was refused `E_PERM` for the wrong reason (Granny's review); a
  mutant checking for a driver only after `child()` fails showed it.
- **The rule's example moves**: AGENTS.md and `include/layout.s` named
  `recv` as a call whose result can be any word and so has no failure;
  it is now, with `wait`, the example of a word given apart from its
  status. `hart` stays the case with no failure at all.

**Tests** (`tests/test_kernel.py`): a sent `E_INTR` arrives as `a0` 0,
`a1` −28, both to a receiver already waiting (send hands it over) and
from the mailbox (the sender has ended before the receiver calls); both
red before (−28 in `a0`). `tests/test_signals.py`'s caught-signal test
still sees `E_INTR` in `a0`.
