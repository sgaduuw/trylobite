// Binary data as the network moves it: octets, one per tryte, as the
// devices put them (detrytus isa.md 11). Tryst has no binary types
// (detrytus docs/tryst.md section 3), and IP needs few: big-endian
// fields of 1 to 4 octets (field.tst), a 32-bit value that wraps
// (u32.tst), and the Internet checksum (sum.tst). The rest of trynum's
// B32 and B64, bitwise operations, rotations and multiplication, waits
// for the first program that needs them (#371).
//
// No kernel calls, so a server names it with --crate, as fsd names
// tryfs, and a program can later reach it through trystd.

pub mod u32;
pub mod field;
pub mod sum;
