# 2026-11-29 · A stack that grows, and room for arguments

The stack shared the lower half of a process's own page with its
arguments (`ARG_MAX` 243 trytes) and environment (`ENV_MAX` 729): some
4,000 trytes, and a deep recursion or a large local array ran into
them.

- **Laid out as Unix's exec does.** The environment goes at the very
  top of the stack (just below `USER_SP`, the image's first tryte), the
  argument strings below it, `argv` below those, and `sp` starts below
  `argv`, a multiple of `SP_ALIGN` under `USER_SP`. A process starts
  with `a2` = its environment, which trystd's start code keeps (there
  is no `V_ENV` or `V_ARGV` any more).
- **Pages come as the stack reaches them.** Leaf entries -1 down to
  `STACK_LEAF` are the stack's reach (some 3,260 pages, above the block
  windows and device pages and an unmapped guard page). A load or store
  page fault there maps every page from the lowest the process has down
  to the faulting one and the instruction runs again (`rk_fault`); so
  does a kernel copy (`user_at`), so a `read` into a large buffer on the
  stack works as a store would. `PCB_STACK` counts them; they go back
  with the rest.
- **No `ulimit -s`.** Linux limits growth to `RLIMIT_STACK` and only
  near `sp`; here the reach itself is the limit, and a wild pointer into
  it costs pages, not a fault. The machine's RAM and the free count
  check bound it.
- **`ARG_MAX` and `ENV_MAX` are 59,049** (3¹⁰) each: the strings are no
  longer squeezed into half a page, and spawnw reads the parent's block
  across pages. `xargs` now runs a command once for most inputs.
