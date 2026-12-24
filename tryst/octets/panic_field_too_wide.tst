// A program that must panic (make tryst-test, tools/tryst-panics): a
// field of five octets would not fit a U32, so get_n refuses one.
//
// panics: octets: a field is 1 to 4 octets

mod u32;
mod field;

fn main() -> Word {
    let o: [Tryte; 8] = [0; 8];
    field::get_n(o[..], 0, 5).word()
}
