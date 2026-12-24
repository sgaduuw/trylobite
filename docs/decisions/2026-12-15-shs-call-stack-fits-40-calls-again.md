# 2026-12-15 · sh's call stack fits 40 calls again (#223, PR 5)

**Why.** A function call nests once per compound command it goes
through (`{ }`, while, if): each puts `pipeline`'s and `stages`'s frames
on sh's stack (`STACK`, 177,147 trytes, sh/main.rs) again. PR 5 made
those frames larger, and a function nesting through `{ }`, while and if
ran past the stack at 22 calls, short of `MAX_DEPTH` (40). Past the
stack is the heap, then sh's image: nothing guards it, so sh printed
garbage or died, never "too deep".

**Measured**, stack used per call, with the stack painted (scratch
builds only):

| Function body | main 6f61b0e | PR 5 13b82b7 | fixed |
|---|---|---|---|
| `if` only | 4,458 | 5,088 | 2,372 |
| `{ }`, while and if, with a redirect | 6,687 | ran out at 22 calls | 3,488 |

At 40 calls the fixed shell uses 102,952 trytes for `if` only (74,195
spare) and 150,832 for the three compounds (26,315 spare). Main already
overflowed at 40 with `if` only, by about 7,400 trytes, silently.

**Decision.**
- The cold parts of `pipeline` and `stages` move to `#[inline(never)]`
  helpers: `finish` (the job, waited for or left in the background) and
  `stages_many` (pipelines of two commands or more). A call recurses
  inside `pipeline` and `stages`, which before held those parts' locals.
  Frames: `pipeline` 831 to 87, `stages` 1,014 to 411. `MAX_DEPTH`
  stays 40, and function bodies stay boxed (decision 7).
- `test_functions_nest_to_the_limit_through_compound_commands` calls
  through `{ }`, while and if with a redirect, to 40, and wants "too
  deep". On 13b82b7 it stopped at x22 with garbage and never exited.
- Four compounds a call still overflow at 40. A guard that checks the
  stack left, and says "too deep" before it runs out, is #308.
