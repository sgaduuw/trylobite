// A line as it stands on the disk.

use queue;
use queue::Line;
use trystd::time::Utc;

// What a line's stamp and newline take at most.
pub const STAMP_MAX: Word = 64;

// Add `n`, 0 or more, in at least `width` digits.
fn digits(inout text: Vec[Tryte], n: Word, width: Word) {
    let mut unit = 1;
    let mut places = 1;
    while places < width || n / unit >= 10 {
        unit *= 10;
        places += 1;
    }
    while unit > 0 {
        text.push('0' + (n / unit % 10) as Tryte);
        unit /= 10;
    }
}

// Add `2026-12-18T10:15:42.123Z 412 the line` and a newline to `text`; `412+`
// for a line that continues a cut one.
pub fn stamp(inout text: Vec[Tryte], line: Line) {
    let at = Utc::of(line.origin.seconds);
    digits(inout text, at.year, 4);
    text.push('-');
    digits(inout text, at.month, 2);
    text.push('-');
    digits(inout text, at.day, 2);
    text.push('T');
    digits(inout text, at.hour, 2);
    text.push(':');
    digits(inout text, at.minute, 2);
    text.push(':');
    digits(inout text, at.second, 2);
    text.push('.');
    digits(inout text, line.origin.millis, 3);
    text.append("Z ");
    digits(inout text, line.origin.process, 1);
    if line.continues { text.push('+'); }
    text.push(' ');
    text.append(line.text);
    text.push('\n');
}

#[test]
fn as_the_design_has_it() {
    let mut got = Vec::of("before ");
    let origin = queue::Origin { seconds: 1797588942, millis: 123, process: 412 };
    stamp(inout got, Line { origin: origin, continues: false, text: "the text" });
    let origin = queue::Origin { seconds: 97445, millis: 6, process: 7 };
    stamp(inout got, Line { origin: origin, continues: true, text: "+x" });
    let origin = queue::Origin { seconds: 0, millis: 0, process: 10 };
    stamp(inout got, Line { origin: origin, continues: false, text: "" });
    assert(got[..].same("before 2026-12-18T10:15:42.123Z 412 the text\n1970-01-02T03:04:05.006Z 7+ +x\n1970-01-01T00:00:00.000Z 10 \n"));
}
