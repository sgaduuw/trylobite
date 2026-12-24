// A line init says on the kernel's log: "init: ", then what is written to
// it, up to a 0 in each text (a name is a string that ends with 0). It goes
// out whole, in one call, so that no other line lands inside it, and one too
// long is cut short: a name from /etc/init may be any length.

const MOST: Word = 79; // trytes in it, before the newline

pub struct Line {
    n: Word,
    text: [Tryte; MOST + 2], // room for the newline and a 0
}

impl Line {
    pub fn new() -> Line {
        let mut line = Line { n: 0, text: [0; MOST + 2] };
        line.write("init: ");
        line
    }

    // All of it, with its newline and a 0.
    pub fn whole(inout self) -> [Tryte] from self {
        self.text[self.n] = '\n';
        self.text[self.n + 1] = 0;
        self.text[..self.n + 2]
    }
}

impl Writer for Line {
    fn write(inout self, s: [Tryte]) {
        for t in s {
            if t == 0 || self.n == MOST {
                return;
            }
            self.text[self.n] = t;
            self.n += 1;
        }
    }
}

#[test]
fn a_line_has_each_text_up_to_its_0() {
    let mut line = Line::new();
    write(inout line, "started {}, process {}", "fs\0\0x", 13);
    assert(line.whole().same("init: started fs, process 13\n\0"));
}

#[test]
fn a_long_line_is_cut_short() {
    for extra in [0, 1, 100][..] {
        let mut line = Line::new();
        for k in 0..MOST - 6 + extra {
            write(inout line, "x");
        }
        let whole = line.whole();
        assert_eq(whole.len(), MOST + 2);
        assert(whole[MOST - 1..].same("x\n\0"));
    }
}
