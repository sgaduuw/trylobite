# 2026-12-25 · Harts, info, boot and devices in Tryst (#214)

The second part of the kernel to become Tryst, after
[the scheduler](2026-12-24-the-scheduler-in-tryst.md): `harts.rs`, `info.rs`,
`boot.rs` and `devices.rs` are gone, and `tryst/kernel` has a module for
each. `console`, `mem` and the copying of trytes came with them; the Rust
keeps its own of those while its other modules use them. What a process sees
is as it was.

**A register nobody set.** `rk_spawn_init` took how the machine booted as a
`Word`, an `i64` in two registers, and `kernel/entry.s` sets one. The other
held 0 only because the Rust boot report had left it so. With the report in
Tryst, `boot -s` no longer reached init. It takes an `i32` now, and no other
function the assembly calls takes a `Word`.

**The boot report's strings are in the code that prints them.** They were in
`kernel/data.s`, on the page the kernel's stack is on, which has 472 trytes
more to spare for it.

**Two crossings needed care.** `rk_grow_stack` takes how many pages the stack
is to reach, since a leaf entry below 0 may not cross, and says 0 or 1.
`rk_random_event` takes an interrupt's source as an `i32`.

**An address is checked before it is divided.** The Rust worked out a user
address's page unsigned, and Tryst has only signed words, whose division
rounds towards 0. Without the check that an address is not below a process's
lowest page, one two pages below it would read the word before the leaf table,
which can be the last word of another process's page. A test forges that word.

**The rules were tested before the port.** The Rust was broken in 101 ways,
one at a time. What no test noticed and a program can see has a test now, most
of them at the ends of a range: hart 4 and hart -4, hart 5, the first and last
device, the last page of the log, a page past either end of a process's memory.
Others are a hart that comes back, or goes while it works, a stretch of time a
hart is still in, a thread's buffer, and which source an interrupt's notice
names. No program can see the rest:

- A count of waiting harts that is too high costs a search, and so does the
  entry of a hart asked to go, which `idle` clears itself.
- An interrupt or a hot-plug event left where it was interrupts again.
- What a hart was doing when it started: it can only have left from `pick`,
  where both words are 0.
- Some checks stay although others cover them: a source nobody drives, a time
  that ran backwards, a device's page (which no buffer may be on for two
  reasons), other flags on a page of RAM than the kernel ever gives, a stack
  that grows upwards.
- A version longer than eight code points, which there is not, and a link
  below 0, which the device does not say.

The Tryst was then broken in 110 ways, and two breaks more got a test: a hart
asked to go is rung only if it waits, and a driver of several devices lets all
of them go. Four are left besides those above: `wake_one` could search when no
hart waits, the count could stay as it was when a hart is rung, which is the
count too high again, a stack that cannot grow could be looked at again, and
found as empty, and the randomness of an interrupt could leave out its source.

**A hart's number is checked once now.** The Rust checked it twice, so neither
check was missed. In the Tryst only `present` does, and without it `hartinfo`
of hart 1,000,000 panics the kernel. A test asks for harts out there.

**`hartinfo` can still go back a slice, as before.** `ktrap` clears `hart_ran`
a few instructions before it adds the stretch to `hart_user`, and a call from
another hart just then misses the stretch. It is as it was in the Rust, and
the port does not change it.

**Measured** on one hart, in steps:

| | Rust | Tryst |
| --- | ---: | ---: |
| `make benchmark` | 149,232,421 | 149,208,712 |
| info | 3,926 | 2,576 |
| hartinfo | 830 | 462 |
| log | 708 | 262 |
| drive, a device it has | 233 | 186 |
| arm | 207 | 179 |
| sleep, and its wake | 849 | 815 |
| call and reply | 1,291 | 1,287 |
| spawn, exit and wait | 22,276 | 22,277 |
| kernel code, trytes | 44,231 | 43,883 |

yield and alarm cost what they did, and the deepest chain of calls is still
1,437 trytes of 2,180.
