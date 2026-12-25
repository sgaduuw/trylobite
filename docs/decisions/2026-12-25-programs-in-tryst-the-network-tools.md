# 2026-12-25 · Programs in Tryst: `host`, `ping`, `ifconfig`, `nc` and `fetch`

`bin/host`, `bin/ping`, `bin/nc`, `bin/fetch` and `sbin/ifconfig` are Tryst,
over two new modules of `tryst/trystd`: `net`, for addresses, the IP server's
setup, ping, TCP and UDP, and `names`, the resolver. The Rust `net` stays for
`httpd`, `dhcp`, `ntpd` and the SSH programs.

**Functions, not sockets.** The IP server keeps one UDP port and one listening
port for each process, so `net::bind`, `send`, `listen` and `accept` are plain
functions, and only a TCP connection, which has a descriptor, is a value that
closes itself. The Rust has std's socket types over the same calls.

**`tst_sys2` leaves three words.** `IP_ADDRESS` answers in `a1` to `a3`, and
the call left two. All its callers now give it three, rather than there being
a second one that differs by a word.

**Programs may use `octets`.** `tools/fs.py` names the crate the IP server
reads headers with, so a datagram's address and a name server's answer are
read by the same code.

**What is not octets is refused.** A tryte holds more than an octet, and the
network device takes no frame with one that does not fit. These differ
from the Rust:

- `nc` says `the input is not all octets`. Over TCP the Rust sent such a
  segment again until it timed out, and then said `no answer`.
- `fetch` takes a URL of visible ASCII only and says `not a URL` of another.
  A space in one would also have been read as the end of the request's path.
- A host name past ASCII is `not a host name`. It would need the form of
  RFC 3492, which neither resolver makes.

**Smaller differences, all kept:**

- The resolver reads an answer of any length a datagram has. The Rust cut one
  at 512 octets, and said `the name server failed` if that cut an address off.
- `fetch` takes a port as `nc` does: 1 to 5 digits, 1 to 65535. The Rust took
  a `+` and any number of zeros before it too, and 0, which it could not
  connect to.
- `fetch` goes by the status in a line that is not UTF-8, which the Rust took
  for no HTTP response.
- A URL that `fetch -` reads loses spaces, tabs and CRs around it, not
  every kind of white space.

Otherwise the two say the same: 126 command lines typed to both, with bad HTTP
replies among them, gave the same output but for the times `ping` says.

**Measured** (one hart, seed 1, clock 1,800,000,000, a looped link, less the
same boot with nothing typed; the steps include the server's in the pipe):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `host` | 12,478 | 7,893 | `dnsd \| host a.test 10.0.0.2` | 579,548 | 573,639 |
| `ping` | 14,220 | 8,781 | `ping 10.0.0.2 1` | 294,684 | 286,453 |
| `ifconfig` | 7,974 | 3,572 | `ifconfig` | 203,426 | 213,151 |
| `nc` | 16,417 | 10,374 | `cat big \| nc 10.0.0.2 7 > out`, 28,800 octets | 9,684,187 | 9,972,987 |
| `fetch` | 19,037 | 11,835 | `httpd -n 1 \| fetch -` | 435,918 | 431,658 |

`host` and `ping` share the process's own page now, so each takes a page less
(`tests/test_program_pages.py`). `ifconfig` looks the server up for each call,
and `nc` reads what it sends once more, to check it.
