# 2026-12-25 · The console server prints through the kernel

On several harts a kernel line could land inside a program's. The console
server stored each tryte of a write to the console's output register
itself, from user mode, while the kernel prints its own lines (a process's
ending, a fault) from whichever hart it runs on, under its lock. Nothing
ordered the two, so `trylobite: process 16 exited with code 0` came out
one tryte at a time between the trytes of a `ps` row.
`test_ps_writes_each_row_whole` caught it once the per-state process times
moved the timing (#234): nothing in that change was wrong, the race was
always there.

**The kernel prints the server's output.** `conout(buffer, n)`, system call
70, prints the caller's `n` trytes under the kernel lock, as the kernel
prints its own lines, so a kernel line and a chunk of a write never mix. The
server makes one call for each chunk it copies in (243 trytes), and no
longer writes the output register. A line longer than a chunk can still
have a kernel line between two chunks, but not inside one.

**Not `puts`.** `puts` writes the kernel's log as well as the console, and
the log keeps the last `LOG_SIZE` code points the kernel printed, for
`dmesg`. Every program's output going there would push the kernel's own
lines out of it. `conout` prints and keeps nothing.

**Only the console's driver may call it.** Anyone else would get round the
server, its foreground and its descriptors, so the kernel answers
`E_PERM` (−21) unless the caller drives `SRC_CONSOLE`, the same rule that
`arm` has. A buffer with any part outside the caller's memory is `E_RANGE`
and prints nothing: the kernel checks every page before it prints any.

**What it costs.** One system call a chunk, and the kernel lock held while
the chunk prints, up to 243 stores to the register, which other harts wait
out. The kernel's loop takes four steps a tryte, as the server's did.
Measured in the emulator: ticks for init to write 300 lines of 240 trytes
through the server, on main and with `conout` (one boot each, so a few
percent is noise):

| harts | busy children | main | conout | |
|---|---|---|---|---|
| 1 | 0 | 949,421 | 1,051,117 | +10.7% |
| 1 | 2 | 13,378,162 | 13,479,862 | +0.8% |
| 3 | 0 | 1,065,202 | 1,167,497 | +9.6% |
| 3 | 2 | 1,268,696 | 1,488,367 | +17.3% |

The busy children loop on `getpid`, so on 3 harts they contend for the
lock the prints now hold. About 340 ticks a write is the call's own way in
and out; a program that writes a line at a time pays it once a line, as it
pays the call to the server. Console output is seldom what a program waits
for, and a correct line is worth it.

**Rejected: a lock in user mode around the server's prints.** The kernel's
lines would have to take it too, and the kernel takes no user lock.
**Rejected: the kernel's lines through the server.** The kernel prints when
the server cannot run (a fault in it, a panic), and its lines are its log.
