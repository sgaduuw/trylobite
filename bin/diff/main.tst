// diff [-u] FILE1 FILE2: say how the lines of FILE1 must change to
// become those of FILE2, as Unix's diff does; `-` for either is
// standard input. Without -u the output is diff's own: for each change
// a line such as `3c3,4`, `5d4` or `7a9`, the lines of FILE1 taken away
// after `< `, then `---` between them and the lines of FILE2 put in
// after `> `. With -u it is a unified diff, as patch reads: `--- FILE1`
// and `+++ FILE2`, then hunks headed `@@ -l,n +l,n @@` holding three
// lines of context around the changes, the lines taken away after `-`
// and those put in after `+`. A last line with no newline is followed
// by `\ No newline at end of file`. Exit with 0 if the files are the
// same, 1 if they differ, and 2 if one cannot be read (said on standard
// error) or output fails.
//
// Both files are held whole, on the heap.

mod changes;

use changes::Change;
use changes::Span;
use changes::Text;
use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::io::Out;

// Lines of context around a change in a unified diff.
const CONTEXT: Word = 3;

fn read(name: [Tryte]) -> Result[Text, Word] {
    let mut text: Vec[Tryte] = Vec::new();
    if name.same("-") {
        io::read_to_end(io::STDIN, inout text)?;
    } else {
        let file = fs::open(name)?;
        io::read_to_end(file.fd(), inout text)?;
    }
    Ok(Text::of(text))
}

// The same, a failure said: None for one.
fn read_or_say(name: [Tryte]) -> Option[Text] {
    match read(name) {
        Ok(t) => Some(t),
        Err(e) => {
            error::complain("diff", name, e);
            None
        }
    }
}

// The lines `s` as diff numbers them: `3`, or `3,5`, or for no lines the
// line before them.
fn range(inout out: Out, s: Span) {
    if s.len() > 1 {
        write(inout out, "{},", s.start + 1);
    }
    write(inout out, "{}", s.end);
}

// The same for a unified hunk's header: the line alone for one, and
// otherwise `line,count`, with the line before for none.
fn hunk_range(inout out: Out, s: Span) {
    match s.len() {
        0 => write(inout out, "{},0", s.start),
        1 => write(inout out, "{}", s.end),
        n => write(inout out, "{},{}", s.start + 1, n),
    }
}

// The lines `s` of `t`, each after `mark`, with the note one with no
// newline gets.
fn put(inout out: Out, mark: [Tryte], t: Text, s: Span) {
    for i in s.start..s.end {
        let line = t.line(i);
        out.str(mark);
        out.str(line);
        if line[line.len() - 1] != '\n' {
            out.str("\n\\ No newline at end of file\n");
        }
    }
}

fn normal(inout out: Out, a: Text, b: Text, changes: [Change]) {
    for c in changes {
        range(inout out, c.old);
        out.put(if c.old.len() == 0 { 'a' } else if c.new.len() == 0 { 'd' } else { 'c' });
        range(inout out, c.new);
        out.put('\n');
        put(inout out, "< ", a, c.old);
        if c.old.len() > 0 && c.new.len() > 0 {
            out.str("---\n");
        }
        put(inout out, "> ", b, c.new);
    }
}

// `first` to `last`, with `before` and `after` more lines around them.
fn around(first: Span, last: Span, before: Word, after: Word) -> Span {
    Span { start: first.start - before, end: last.end + after }
}

fn unified(inout out: Out, a: Text, b: Text, changes: [Change]) {
    let mut first = 0;
    while first < changes.len() {
        // A hunk: the changes whose context would touch or overlap.
        let mut last = first;
        while last + 1 < changes.len()
            && changes[last + 1].old.start - changes[last].old.end <= 2 * CONTEXT
        {
            last += 1;
        }
        let begin = changes[first];
        let end = changes[last];
        let before = CONTEXT.min(begin.old.start);
        let after = CONTEXT.min(a.len() - end.old.end);
        let old = around(begin.old, end.old, before, after);
        out.str("@@ -");
        hunk_range(inout out, old);
        out.str(" +");
        hunk_range(inout out, around(begin.new, end.new, before, after));
        out.str(" @@\n");
        let mut at = old.start;
        for c in changes[first..last + 1] {
            put(inout out, " ", a, Span { start: at, end: c.old.start });
            put(inout out, "-", a, c.old);
            put(inout out, "+", b, c.new);
            at = c.old.end;
        }
        put(inout out, " ", a, Span { start: at, end: old.end });
        first = last + 1;
    }
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let first = if args.count() > 1 && args.at(1).same("-u") { 2 } else { 1 };
    if args.count() != first + 2 {
        io::eprint("usage: diff [-u] FILE1 FILE2");
        return 2;
    }
    // Both are read, so that both can be complained of.
    let old = read_or_say(args.at(first));
    let new = read_or_say(args.at(first + 1));
    let (a, b) = match (old, new) {
        (Some(a), Some(b)) => (a, b),
        _ => return 2,
    };
    let found = changes::between(a, b);
    if found.is_empty() {
        return 0;
    }
    let mut out = Out::to(io::STDOUT);
    if first == 2 {
        write(inout out, "--- {}\n+++ {}\n", args.at(2), args.at(3));
        unified(inout out, a, b, found[..]);
    } else {
        normal(inout out, a, b, found[..]);
    }
    if out.flush().is_ok() { 1 } else { 2 }
}
