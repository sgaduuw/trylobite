// Memory that is asked for, never taken for granted: a plain `push` that
// finds none ends the program.

// Trytes always left free: the names, paths and lists that writing and
// rotating a log make, here and in trystd, which cannot fail. The most of it
// is a rotation's, with `keep` at its highest: a list of 243 numbers, while
// it doubles.
pub const SPARE: Word = 8192;

// Room in `v` for `n` more, or false: only if SPARE is left beside it, in one
// piece. The heap never gives memory back to the kernel, so what is found free
// here stays logd's, whatever the rest of the machine takes.
//
// ponytail: the check holds the spare for a moment, in which the other thread
// could find nothing; a heap that says what it has free would not.
pub fn grow[T](inout v: Vec[T], n: Word) -> bool {
    if v.capacity() - v.len() >= n {
        return true;
    }
    // SAFETY: it reads nothing: the size is the type's.
    let size = unsafe { builtin::size(0 as *const T) };
    // A Vec doubles, to four at least.
    let most = 2 * (v.len() + n).max(4) * size;
    let mut spare: Vec[Tryte] = Vec::new();
    let there = spare.try_reserve(most + SPARE);
    drop(spare);
    there && v.try_reserve(n)
}

// Take the first `n` trytes off `v`.
pub fn drop_front(inout v: Vec[Tryte], n: Word) {
    for i in n..v.len() {
        v[i - n] = v[i];
    }
    v.truncate(v.len() - n);
}

#[test]
fn room_is_made_only_beside_the_spare() {
    // Take all there is but less than SPARE, in a list that need not grow:
    // what it grew from would be free.
    let mut held: Vec[Vec[Tryte]] = Vec::new();
    assert(held.try_reserve(300));
    let mut size = 10000000;
    while size >= SPARE {
        let mut v: Vec[Tryte] = Vec::new();
        if v.try_reserve(size) { held.push(v); } else { size /= 2; }
    }
    assert(held.len() <= 300);
    let mut few: Vec[Word] = Vec::new();
    assert(!grow(inout few, 1));
    assert(few.try_reserve(1)); // there was some
    // What it has room for already asks for nothing.
    let more = few.capacity();
    assert(grow(inout few, more));
    assert(!grow(inout few, more + 1));
    held.truncate(0);
    assert(grow(inout few, more + 1));
    assert(few.capacity() > more);
}

#[test]
fn the_front_goes_and_the_rest_moves_up() {
    for n in 0..6 {
        let mut v = Vec::of("abcde");
        drop_front(inout v, n);
        assert(v[..].same("abcde"[n..]));
    }
}
