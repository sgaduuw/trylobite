# 2026-11-28 · flat_map was slow, not wrong

Stage 3 blamed `detrytus ll` for a `flat_map` scan in `desc::unref` that
seemed never to find a handle closed. Rebuilding stage 3 with it, on
the `ll` it pinned and on today's, fails the same test,
`test_descriptors_go_with_their_process`. But the scan's answer matches
the nested loops on every call, and the run simply stops: the test ran
out of its 2 million steps. With a larger budget it passes, taking 2.46
million steps where the loops take 1.66 million (+49%), and each
`unref` scan costs tens of thousands of steps. The flattening iterator
keeps its inner range in memory, behind a pointer, so every step stores
two 32-bit halves through `ll$st4`, and stage 3 still multiplied indices
as 64-bit words. Today's kernel with the same `flat_map` passes all 712
tests and the benchmark moves by 0.07%, as `unref` is rare there. A new
`ll` test of a `flat_map` scan (records of descriptors, as here) also
gives the right answers. So there is no translation bug to find. The
lesson is to read a step-limit failure as one: "no power-off after N
steps" in the run, not a wrong result. Plain loops stay the rule on hot
paths for speed.
