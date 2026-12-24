// A program that must panic (make tryst-test, tools/tryst-panics): a
// field of no octets is a caller's mistake, not nothing to write, so
// put_n refuses one.
//
// panics: octets: a field is 1 to 4 octets

mod u32;
mod field;

fn main() -> Word {
    let mut o: [Tryte; 8] = [0; 8];
    field::put_n(inout o[..], 0, u32::U32::wrap(0), 0);
    0
}
