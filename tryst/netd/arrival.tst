// The frame in window 1, and who is told that it waits there.

pub struct Arrival {
    // Window 1 holds a frame: it is the device's again only once a reader
    // has it.
    pub held: bool,
    // The process that listens, if one does: one at a time.
    listener: Option[Word],
    // The listener has been told of the frame.
    told: bool,
}

impl Arrival {
    pub fn none() -> Arrival {
        Arrival { held: false, listener: None, told: false }
    }

    // Process `who` listens now, in place of any other. A frame that
    // waits is news to it.
    pub fn listen(inout self, who: Word) {
        self.listener = Some(who);
        self.told = false;
    }

    pub fn has_listener(self) -> bool {
        self.listener.is_some()
    }

    // Process `who` has ended.
    pub fn ended(inout self, who: Word) {
        if self.listener == Some(who) {
            self.listener = None;
        }
    }

    // A reader has the frame, or it was none: window 1 is free.
    pub fn given(inout self) {
        self.held = false;
        self.told = false;
    }

    // A reader could not have the frame, which stays for the next, and is
    // news to the listener again.
    pub fn kept(inout self) {
        self.told = false;
    }

    // Nobody reads the frame that waits: the listener to tell of it, the
    // first time only.
    pub fn to_tell(inout self) -> Option[Word] {
        if self.told || self.listener.is_none() {
            return None;
        }
        self.told = true;
        self.listener
    }
}

#[test]
fn a_listener_is_told_once_of_each_frame() {
    let mut a = Arrival::none();
    a.listen(5);
    a.held = true;
    assert(a.to_tell() == Some(5));
    assert(a.to_tell().is_none());
    a.given();
    assert(!a.held);
    a.held = true;
    assert(a.to_tell() == Some(5));
}

#[test]
fn a_frame_kept_is_news_again() {
    let mut a = Arrival::none();
    a.listen(5);
    a.held = true;
    assert(a.to_tell() == Some(5));
    a.kept();
    assert(a.held);
    assert(a.to_tell() == Some(5));
}

#[test]
fn a_frame_nobody_was_told_of_is_news_to_the_next_listener() {
    let mut a = Arrival::none();
    a.held = true;
    assert(a.to_tell().is_none());
    a.listen(0);
    assert(a.to_tell() == Some(0));
    a.listen(6); // in its place, and not told yet
    assert(a.to_tell() == Some(6));
}

#[test]
fn a_listener_that_ends_listens_no_more() {
    let mut a = Arrival::none();
    a.ended(0);
    a.listen(5);
    a.ended(4); // another's end
    assert(a.has_listener());
    a.ended(5);
    assert(!a.has_listener());
    a.held = true;
    assert(a.to_tell().is_none());
}
