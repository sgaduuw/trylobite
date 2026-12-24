# 2026-12-03 · The file server maps its stack at boot

`tools/server.py` refused a build whose deepest chain of calls passed
`STACK = 9840 - 243` (9,597), and the server's chain had reached 9,504,
so the next change to it would have met the check. The limit was stale.
It came in with dbcf5ad (2026-11-28), when a process's stack was the
lower half of its page with `V_ARGV`'s area at its bottom and nothing
mapped below, so a deeper chain overwrote memory silently. A day later
3c16960 gave every stack growth (`rk_fault`, `grow_stack`) and removed
`V_ARGV`, and did not touch `tools/server.py`. From then on the file
server's stack grew like any other, and the check guarded nothing at
run time while still deciding the build. Later entries quoting "of
9,597" (the five pages, the full disk, small files) record the check as
it stood, not a limit the machine enforced.

What a growing stack does risk is the page itself: `grow_stack` takes
it from the kernel's free list, and with none left the fault ends the
process. For the file server that is a call half done, with every
client then without files. So `fs_main` stores a zero into the lowest
word of leaf page `-FS_STACK_PAGES` before the Rust starts, which maps
pages -1 to -N in one fault at boot; they are never given back while it
lives. A machine too small for them loses the server at boot, loudly.
`FS_STACK_PAGES` is 1: three times the old room (29,520 trytes), for a
page of RAM out of 59,049 on a default machine. The tests' RAM formulas
add it for a build with the file server.

The check now means the frame walk against what boot mapped: down to
the lowest word fs_main's store maps, `V_USER - 9840 - FS_STACK_PAGES *
PAGE` (frames are whole words, so 9,840 of the half page's 9,841 trytes
count), less the largest frame of the assembly in `user/fsd.s` and
`user/fs_sum.s` (`ASM_LEAF`, read from those files the way the
translation is read: 3 trytes, `fs_find`'s word), which the walk over
the translation cannot see. A call through a pointer counts as a call
to every function whose address the translation stores as data: the
one there is, tryfs's `Fs::fill_block` calling a `&mut dyn FnMut`,
reaches the write closures of `inline::to_blocks` and `Server::write`,
which appear only in vtables, and the bound stays 9,504 with them.
Before this, a call through a pointer was not followed at all. What
the check guarantees is that no page is taken while the server serves
a call, not that memory is safe: past the budget the stack would still
grow.
System calls use none of the user stack (`kernel/trap.s` switches to
the process record) and the server catches no signals, so nothing else
needs room; a signal handler in it would.

Rejected: raising `STACK` to 9,838 with no runtime change (one more
change's worth of room, and the page still allocated mid-call past it),
and a fixed stack in the heap (directly above the image with no guard,
so an overflow would write code).

- **Measured, 2026-12-03.** Image 92,859 trytes, the same as before:
  the start code grew by 6 trytes and the translation's alignment took
  them. Deepest chain 9,504 of 29,520, the rename that replaces a file
  with extents (`Server::rename`, `rename_into`, `drop_link`,
  `free_data`, then the tree's `put`, `up` and `insert_at`). That figure
  is the walk's bound; the real rename of
  `test_the_deepest_call_takes_no_page` reaches between 6,530 and
  8,833 trytes (with `sp` started 1,008 lower it took no page, 3,312
  lower it took one).
- **`EXT_MAX`** (12, "File data is copied on write and summed") was
  sized against the stale limit. The room is there now for a longer
  extent if it is wanted; nothing here changes it.
