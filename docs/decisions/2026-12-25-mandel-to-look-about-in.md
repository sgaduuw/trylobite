# 2026-12-25 · `mandel`, the Mandelbrot set to look about in

`bin/rmandel` is now `bin/mandel`, in Tryst: the R was for Rust. It is
the first Tryst program here to use the machine's floats (`Float`,
detrytus isa.md 7.11). On the console it takes the whole screen and
waits for keys; with its input or output elsewhere it writes the first
picture and ends, as `rmandel` did, now 80 by 24.

**The arrows move a cursor, not the picture.** Moving the picture means
working it out again at every key, and zooming about its middle soon
fills the screen with the inside of the set. With a cursor you point at
the edge first, for nothing, and only a zoom draws.

**A zoom is by three**, which a ternary float divides by exactly, so
zooming in and out again comes back to the same scale. It stops at
3^15, where two columns are about twelve floats apart near 1.

**The shades go round** every nine steps, where `rmandel` spread them
over all 24: far in, every point outside takes many steps, and they
would all have one shade. The steps tried grow by 27 a zoom, and `]`
triples them.

**The set's two largest parts are known without a step.** A point inside
takes every step there is, and the heart and the disc beside it have
formulas. Millions of steps for a session of 80 by 24, less the
boot's, one hart:

| | without | with |
| --- | ---: | ---: |
| the first picture | 0.61 | 0.47 |
| five zooms at the start | 20.96 | 2.25 |
| three zooms at the edge | 4.79 | 3.12 |
| four, on the small copy at −1.75 | 5.54 | 5.35 |

Watching for z to come back to an earlier value would know every part,
but cost more than it saved in these four views when an earlier version
was measured. It did help with more steps after a zoom, from 15.88 to
10.66, where the formulas gave 2.66.

**Ctrl-C stays a signal**, where `less` and `vi` make it a key. Keys are
read only between pictures, and one of the small copy with the most steps
takes tens of millions of steps. So Ctrl-C, Ctrl-Z and `SIGTERM` close
the input (`signal::end_input`), which `mandel` looks at after each row.

`tests/test_mandel.py` draws each picture in `tests/ternary_float.py`'s
model, to the closest zoom. The program is 5,703 trytes; `rmandel` was
5,860.
