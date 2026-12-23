// date [-u] [-d @SECONDS] [+FORMAT]: the time of day, from the
// machine's real-time clock, in UTC (trylobite has no time zones, so
// -u changes nothing). -d @SECONDS shows that moment instead, seconds
// since 1970-01-01 00:00:00 UTC (at most 12 digits). FORMAT is as Unix's
// date and strftime: %Y %y %m %d %e %j %H %M %S %s %a %b %F %T %Z %n %t
// %%. Without one it is "%a %b %e %H:%M:%S %Z %Y", as Unix's date prints
// in the C locale.

use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::time;
use trystd::time::Utc;

fn usage() -> Word {
    io::eprint("usage: date [-u] [-d @SECONDS] [+FORMAT]");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut format = 0; // the argument it is, if any
    let mut at: Option[Word] = None;
    let mut i = 1;
    while i < args.count() {
        let arg = args.at(i);
        if arg.same("-d") {
            i += 1;
            if i == args.count() {
                return usage();
            }
            at = seconds(args.at(i));
            if at.is_none() {
                return usage();
            }
        } else if arg.len() > 0 && arg[0] == '+' {
            format = i;
        } else if !arg.same("-u") {
            return usage();
        }
        i += 1;
    }
    let secs = match at {
        Some(n) => n,
        None => time::now(),
    };
    let mut out = Out::to(io::STDOUT);
    if format > 0 {
        render(inout out, args.at(format)[1..], secs);
    } else {
        render(inout out, "%a %b %e %H:%M:%S %Z %Y", secs);
    }
    let _ = out.line();
    0
}

// @ and a whole number of seconds, perhaps negative: at most 12 digits, so
// that it stays within a word.
fn seconds(text: [Tryte]) -> Option[Word] {
    if text.len() == 0 || text[0] != '@' {
        return None;
    }
    let negative = text.len() > 1 && text[1] == '-';
    let n = env::number(text[if negative { 2 } else { 1 }..], 10, 12)?;
    Some(if negative { -n } else { n })
}

// FORMAT with each %-conversion replaced by its part of `secs`.
fn render(inout out: Out, format: [Tryte], secs: Word) {
    let weekdays = "SunMonTueWedThuFriSat";
    let months = "JanFebMarAprMayJunJulAugSepOctNovDec";
    let t = Utc::of(secs);
    let mut i = 0;
    while i < format.len() {
        let c = format[i];
        i += 1;
        // A lone % at the end is kept as written.
        if c != '%' || i == format.len() {
            out.put(c);
            continue;
        }
        let what = format[i];
        i += 1;
        match what {
            'Y' => write(inout out, "{}", t.year),
            'y' => write(inout out, "{:02}", (t.year % 100 + 100) % 100),
            'm' => write(inout out, "{:02}", t.month),
            'd' => write(inout out, "{:02}", t.day),
            'e' => write(inout out, "{:>2}", t.day),
            'j' => write(inout out, "{:03}", t.yday),
            'H' => write(inout out, "{:02}", t.hour),
            'M' => write(inout out, "{:02}", t.minute),
            'S' => write(inout out, "{:02}", t.second),
            's' => write(inout out, "{}", secs),
            'a' => out.str(weekdays[3 * t.weekday..3 * t.weekday + 3]),
            'b' => out.str(months[3 * t.month - 3..3 * t.month]),
            'F' => write(inout out, "{}-{:02}-{:02}", t.year, t.month, t.day),
            'T' => write(inout out, "{:02}:{:02}:{:02}", t.hour, t.minute, t.second),
            'Z' => out.str("UTC"),
            'n' => out.put('\n'),
            't' => out.put('\t'),
            '%' => out.put('%'),
            _ => {
                // Unknown: kept as written.
                out.put('%');
                out.put(what);
            }
        }
    }
}
