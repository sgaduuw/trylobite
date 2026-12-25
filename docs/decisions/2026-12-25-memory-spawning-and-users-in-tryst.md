# 2026-12-25 · Memory, spawning and users in Tryst (#214)

The sixth part of the kernel to become Tryst, after [signals and
threads](2026-12-25-signals-and-threads-in-tryst.md): `mm.rs` and `cred.rs` are
gone. What a process sees is as it was, but for one page count (below). What is left
in Rust is the dispatch and the small calls (`syscall.rs`), the shutdown (`down.rs`),
the entropy pool (`random.rs`) and what those stand on.

**One module became three.** `mm.rs` did three jobs, and every caller wanted one of
them: `pages` has the page allocator and the images the build loaded, `space` a
process's page tables, stack, block windows and heap, and `spawn` starts programs.
`cred` kept its name. Releasing a process went to `wait`, beside burying it: the two
are one path, and only the boundary kept them apart.

**Most of the boundary is gone.** The Rust had fourteen entries into the Tryst that
only `mm.rs` and `cred.rs` used, and the Tryst called four functions of theirs. All
are calls within the Tryst now. In their place the Tryst tells `down.rs` when init
has died and when a process has ended, and the Rust asks for a longer stack, when
`puts` reads a string from one.

**Words that wrap.** The Rust worked in 64 bits, where a program's 27-trit word plus
or minus a page cannot overflow. In Tryst it wraps, so an argument that may be any
word is compared before anything is added to it: `brk`'s end against the heap's
start, not their difference against 0, and a program file's size against the largest
an address space holds, before it is rounded up to pages. Tests ask for
`brk` with the lowest and largest words there are, and for a file of the largest
size.

**`spawnas` reads its record last.** The Rust read the record of ids
before it checked anything else, so a record on a stack page the caller had not
reached yet got its page even when the call was then refused. The Tryst reads it
after the window, the parent and the arguments. The answer is the same; only how
many pages the caller has differs.

**One walk over the strings.** The Rust went through the arguments with a closure,
once to count them and again to note where each starts. `spawn::strings` does both.

**The rules were tested before the port.** The Rust was broken in 284 ways,
one at a time, and 75 went unnoticed by the tests closest to it. Then the Tryst
was broken in 317 ways, and what survived was tried again on more of the suite.
What a program can see has a test now, on both kernels. Most are at the ends of a
range: the last free page, for a heap, a stack and a window; the last window; an
image that just fills its pages; the longest environment, and one that starts within
a page; the last free slot. Others are about who is meant: a thread's call acts for
its process, and only a program's own loader's end ends it.

One more no program could be made to show: that a process's memory goes back when
the last of its threads has ended, not the first. An assertion says so now, and with
`FSD_CHECKS=1` two tests fail when it is broken.

Eighteen of the 317 are still unnoticed:

- Two are how `spawn` tells the boot code that init could not start. That path
  has a bug of its own, as old as the Rust
  ([sgaduuw/trylobite#419](https://github.com/sgaduuw/trylobite/issues/419)), and
  its test comes with the fix. A third asks for one page of RAM too many at boot,
  which shows only there too.
- Two are about sizes at the very limit: an image in the build of exactly as many
  pages as an address space holds, and RAM that is just enough for the kernel's own
  tables.
- The other thirteen change nothing a program can see: work done twice or a
  little later, a check another one covers, or a field nobody reads by then.

**Measured** on one hart, in steps, a call's over 1,000 of them (a program file's over
200):

| | Rust | Tryst |
| --- | ---: | ---: |
| `make benchmark` | 140,618,774 | 140,461,530 |
| getcred | 483 | 341 |
| getcred, no such process | 210 | 204 |
| setuid | 429 | 297 |
| setgid | 464 | 302 |
| setuid, refused | 394 | 242 |
| setgroups, none | 436 | 339 |
| setgroups, nine | 1,148 | 686 |
| brk, asking where the heap ends | 243 | 214 |
| brk, refused | 254 | 209 |
| window, one it has | 243 | 210 |
| window, refused | 199 | 188 |
| phys | 305 | 243 |
| environ | 349 | 268 |
| spawn, refused | 196 | 183 |
| spawnw, refused | 314 | 239 |
| spawnas, a bad record | 457 | 379 |
| loadw, refused | 220 | 190 |
| spawn, exit and wait | 18,180 | 17,367 |
| spawnw, exit and wait | 23,174 | 20,595 |
| the same, three pages more | 25,637 | 22,834 |
| kernel code, trytes | 42,413 | 36,536 |

The deepest chain of calls is still 1,437 trytes of 2,180.
