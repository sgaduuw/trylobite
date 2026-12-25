# 2026-12-25 · Programs in Tryst: `dhcp`, `ntpd` and `ntpctl`

`sbin/dhcp`, `sbin/ntpd` and `sbin/ntpctl` are Tryst. `ntpd` is the first
server on the disk that is.

**`ipc` in `tryst/trystd`.** Taking a name, receiving, answering and the
alarm, for a server, and `ntp_status` for `ntpd`'s client. A function that
asks any server any operation could not be a safe one, since the operation
decides what the server writes and where, and Tryst has no `unsafe fn`. The image's servers have the
same calls in `tryst/trysrv`, which a program does not use: those are made in
place for programs that catch no signal, and take addresses their caller must
vouch for. `ipc` takes no address of the program's own. It answers with a text, copied
no further than the caller has room for, which is all `NTP_STATUS` needs;
`svcd`, which also reads what it is asked, will want more.

**`receive` keeps three of a call's words,** those `tst_sys2` leaves: the
operation and two arguments. The calls to `ntp` and `svc` have no more; a
descriptor's, which a device's server gets, have a fourth.

**`log` only opens.** The rules of a log are `svcd`'s to set, and it is Rust.

**A test's server for each.** `tests/tstdhcp.tst` and `tests/tstntp.tst` give
answers no good server would, and `tests/tstntpd.tst` has `ntpctl` show any
state. They cover what the Rust had no test of: options cut short, answers to
others, both sides of 2036, the choice between sources, and when `ntpd` says
nothing.

**Differences from the Rust, all kept:**

- `dhcp` numbers its transactions from the clock plus part of the machine's
  address, not the two XORed, which Tryst has no operator for. Either way two
  machines started at once differ.
- `dhcp` and `ntpd` read an answer of any length a datagram has. The Rust cut
  one at 576 and 68 octets.
- `ntpd` keeps moments in whole seconds, so that `ntpctl` may say an answer
  came a second longer ago.
- `ntpctl` exits with 1 when its output fails, as the other programs do.

Otherwise the two say the same: some 150 command lines and eight boots with the
daemons, bad answers among them, gave the same output but for the times
measured, and a reach below 0, which `ntpd` never says. `dhcp` sends the
same messages, to the octet, but for the transaction's number.

`trystd`'s `mac_address`, `set_config`, `set_nameserver` and `step_clock` in
Rust had no other caller and are gone.

**Measured** (one hart, seed 1, a looped link, less the same boot without the
program; the steps include the server's in the pipe):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `dhcp` | 12,136 | 9,516 | `dhcpsd 10.0.0.42 \| dhcp` | 609,696 | 659,141 |
| `ntpd` | 28,153 | 17,973 | `ntpsd 3600 \| ntpd -n 10.0.0.2` | 639,647 | 613,724 |
| `ntpctl` | 16,141 | 7,641 | `ntpctl`, four sources | 266,592 | 299,100 |

`dhcp` and `ntpctl` share the process's own page now, so each takes a page less
(`tests/test_program_pages.py`).
