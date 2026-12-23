# 2026-11-28 · The shell in Rust, from the disk

Eelco asked for the shell to be rewritten in Rust, the last large
assembly program of userland, with what it does kept and room left for
variables and scripting next. `user/sh.s` is gone; the shell is
`bin/sh.rs`, with its parts in `bin/sh/` (the line editor, the lexer,
running a line, the built-ins), over trystd.

- **On the disk, not in the image.** A program of the kernel image has
  one page for its code, data and stack, and the shell is some 20,000
  trytes of Rust; embedding it would also have meant building Rust into
  every assembled kernel, with core's symbols clashing with the kernel's
  own Rust. Init already starts programs from the disk for `/etc/init`
  through the file server, and the kernel itself boots from the disk, so
  init now starts `/bin/sh` the same way, with "sh" as its argument for
  ps. Without a file server or `/bin/sh` there is no shell: init says
  `init: cannot start /bin/sh` and exits with 1. Before, a shell with no
  filesystem could only run pingpong. Tests that want a shell of their
  own give init a program of the image (`INIT_SH`, 0 for the disk).
- **Five pages, no heap.** The image is over half a page, so it takes a
  fifth page (assembly's took four); everything it keeps is in fixed
  buffers (the line, 16 history lines, tokens), so it never grows a
  sixth. The image's page that `sh.s` held is free RAM now, which pays
  for that, but the file server also maps two more block windows sooner,
  having read the shell's file, and `xargs < words | wc` (xargs with a
  heap, its echo, wc and the shell) no longer fit on 81 pages: on main
  it fitted only because the file server had not grown yet when the test
  ran. Eelco: "the test machine should have enough pages to do anything
  comfortably", so `SHELL_RAM_PAGES` is 243 (3^5) now, which reverses
  the earlier choice to keep it tight to show what costs memory; boot
  touches no free page, so a larger machine costs the tests nothing.
  `bin_disk` is 60 blocks, for the shell's two. trystd gained what that needed without the heap: `process::spawn_file`
  (FS_SPAWN with an argument block) and `spawn_image`, descriptors by
  number (`fs::dup2`, `close`, `is_open`, `set_inherit`),
  `File::read_name`, `env::current_dir_in`, and a `console` module (open,
  foreground).
- **Same keys, words and messages.** The tests of the assembly shell
  pass unchanged but for the disks they boot (they need `/bin/sh` now,
  and `ls /` shows `bin/`). One deliberate change: `|`, `<` and `>` are
  operators wherever they stand unquoted, as in a Unix shell, so
  `hello>out` redirects (the assembly shell only saw words starting with
  them), and a line of redirections alone makes its files.
- **Shaped for what comes next.** The lexer keeps tokens with their kind
  (word, |, <, >, >>) and the spaces before each, so `;`, `&&`, `||`
  and `&` are new kinds there; `Runner::line` runs one pipeline and
  waits, so lists and `if`/`for` call it per pipeline; expansion
  (variables, globbing) goes between lexing and running, and needs the
  lexer to remember which characters were quoted. A shell given
  standard input keeps it, where reading a script (`sh < script`) starts.
- **Still 60 characters a line**, as the tests pin; a longer line is a
  constant now (`LINE_MAX`).
