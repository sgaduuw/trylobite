# 2026-12-23 · Programs in Tryst: `sh`

`bin/sh` is Tryst, the largest program ported so far. It brought to
`tryst/trystd` a module `fd` (copies, pipes), an environment that changes
(`env::Environ`), waiting for a child with all the ways it can end or stop,
process groups (`process`), signals sent to a group and caught (`signal`,
`lib/tryst-catch.s`), the console's foreground (`console`) and the calls on
directories and the umask (`fs`).

**Tokens are ranges of the source.** The Rust's words were trees of boxed
pieces. Here the lexer gives each token its start and end in the text, and
the parser and the expansion take the text with them. A function keeps its
own text and tokens, and is parsed again at each call, which needs no copy
of a tree.

**No stack of its own.** The Rust moved to 177,147 trytes of heap as it
started. The kernel now maps a stack's pages as the program reaches them, so
the shell recurses on its own: 9 pages of RAM at the first prompt, not 19,
and 16, not 21, with 39 function calls nested.

**Built-ins are a list and a chain.** Tryst has no function pointers, so
`any_name` holds the names, for Tab and for the question whether a word is
one, and `call` compares them in turn. A test holds the two to the same names
(`tests/test_shell_scripting.py`).

**Why a program did not start is said after the redirections end,** as in the
Rust. Said before, `nope 2>&1 | cat` wrote it to a pipe whose reader never
starts, and it was lost. So `nope 2> f` says it on the console, unlike other
shells.

**Three faults the Rust had too,** found in review and fixed here, each with
a test:

- `hello | wc $(true)` at the prompt hung. The pipeline inside `$( )` set the
  outer job's programs going and forgot them, so the one started after it
  stayed stopped. A substitution now sets the outer job going itself, before
  it runs, as it may read from it (`hello | echo $(upper)`), and what starts
  after it starts going.
- `echo a b | upper $(hello | cat > o) | wc` lost its input. Each pipeline
  ended by closing every descriptor it did not know, the outer one's pipe
  among them. That sweep is gone: `start_all` closes what it opened.
- `wait %1` went on to the job that took the ended one's place in the list.

**`trystd::pattern`** is what the shell and `find` match names with, and
`process::search` is the walk along `$PATH` the shell shares with `xargs`.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot with
nothing typed). The image is 73,761 trytes, 105,877 in Rust, and takes 4
pages past the process's own, not 5. `loop` counts to 200 with `while [ ]`
and `$(( ))`, `for` makes ten `$(echo $i)`, and `fact` is `fact 8` by
recursion through `$( )`:

| Steps of | Rust | Tryst |
| --- | ---: | ---: |
| the boot, to `exit` | 521,310 | 509,763 |
| `echo a b c` | 262,293 | 266,139 |
| `echo /bin/*` | 777,821 | 862,377 |
| `hello` | 203,225 | 210,491 |
| `ls bin \| sort \| wc` | 2,114,379 | 2,085,125 |
| `loop` | 7,267,017 | 6,656,257 |
| `for` | 4,365,164 | 4,400,275 |
| `fact` | 3,437,230 | 3,505,711 |

Long values cost more. With 4,096 characters in `x`, the steps a character
are 117 for `y=$x` (53 in Rust), 180 for `export Y=$x$k` (107), 125 for `: $x`
(79) and 9 for `y=${#x}` (none: it copied nothing).
