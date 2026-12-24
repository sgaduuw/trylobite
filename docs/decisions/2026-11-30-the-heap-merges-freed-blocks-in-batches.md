# 2026-11-30 · The heap merges freed blocks in batches

`heap::give` walked the address-ordered free list from its head to put
each block back. rsort drops its 10,000 strings in sorted order, which
is scattered in memory, so the list grew to thousands of pieces and
each free walked them: about 218M of the 656M rounds of `make
benchmark` on 3 harts (a Sherlock census), and nothing overlaps it,
since the next stage sees end of input only when rsort exits.

A freed block now goes on a second list, `PENDING`, at no cost. The
next `take` or `take_at` sorts it by address (a merge sort of the links,
no memory) and merges it into the list in one pass that stops after its
last block, joining touching neighbours. The list that pass leaves is
the one eager merging would have left (the free intervals, each as
large as it can be), so where an allocation lands is unchanged; only
the cost moves. Freeing N blocks together is N log N; a free followed
by an allocation walks as far as before. Size classes or a tree would
also have done it, but would have changed where blocks land and the
memory a program uses. `tests/test_heap.py` checks both properties;
before, twice the blocks cost 5.6 times the steps.

`make benchmark`: 830,352,027 → 645,811,971 steps on 1 hart (−22%),
655,932,476 → 436,648,514 on 3 (−33%); instructions 810.2M → 613.2M on
3. Host time on 1 hart −15%. On 3 harts host time rose about 10%: the
rounds removed were rsort running alone, which detrytus batches, and
the rest overlaps more (1.40 instructions a round, from 1.24), and a
round with two harts running costs the host about 3x.
