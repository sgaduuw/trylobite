// What tar says as it goes, and what can be wrong with the archive itself,
// which ends the run; what is wrong with one file is said and passed over.

use trystd::error;
use trystd::io::Out;

pub enum Bad {
    // A call on the archive failed, with this error.
    Call(Word),
    NotTar,
    Checksum,
    // It ends before a record or a member does.
    InRecord,
    InMember,
}

pub struct Report {
    // The descriptor -v says each name on.
    pub names: Option[Word],
    pub failed: bool,
}

impl Report {
    pub fn complain(inout self, what: [Tryte], e: Word) {
        error::complain("tar", what, e);
        self.failed = true;
    }

    pub fn because(inout self, what: [Tryte], why: [Tryte]) {
        error::because("tar", what, why);
        self.failed = true;
    }

    pub fn broken(inout self, archive: [Tryte], bad: Bad) {
        match bad {
            Bad::Call(e) => self.complain(archive, e),
            Bad::NotTar => self.because(archive, "not a tar archive"),
            Bad::Checksum => self.because(archive, "a header's checksum is wrong"),
            Bad::InRecord => self.because(archive, "the archive ends inside a record"),
            Bad::InMember => self.because(archive, "the archive ends inside a member"),
        }
    }

    // Say a member's name, with -v: a line at a time, to stay in order
    // with the complaints.
    pub fn name(self, name: [Tryte]) {
        if let Some(fd) = self.names {
            let mut o = Out::to(fd);
            o.str(name);
            let _ = o.line();
        }
    }
}
