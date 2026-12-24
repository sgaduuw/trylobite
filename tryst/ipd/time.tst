// What every table that waits for a time needs of one. A module of its
// own, naming nothing of the server, so that lib.tst and the modules the
// test root holds (ports.tst, calls.tst, whose time is a type parameter)
// share one: lib.tst's Time is out of a test image's reach.

// The earlier of two times, either of which may be none.
pub fn earliest[T: Copy + Ord](a: Option[T], b: Option[T]) -> Option[T] {
    match a {
        Some(x) => match b {
            Some(y) => Some(if y < x { y } else { x }),
            None => a,
        },
        None => b,
    }
}
