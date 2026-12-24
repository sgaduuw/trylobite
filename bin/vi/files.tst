// Reading the file, writing it, and saving changes nobody wrote.

use editor::Editor;
use layout::E_NOENT;
use text::Text;
use trystd::error;
use trystd::fs;
use trystd::io;

fn read_file(name: [Tryte]) -> Result[Vec[Tryte], Word] {
    let file = fs::open(name)?;
    let mut all: Vec[Tryte] = Vec::new();
    io::read_to_end(file.fd(), inout all)?;
    Ok(all)
}

fn write_file(name: [Tryte], all: [Tryte]) -> Result[(), Word] {
    let file = fs::create(name)?;
    io::write_all(file.fd(), all)
}

// The permission bits of a saved copy, 0o600: its owner's alone, as the
// file itself may be.
const SAVED_MODE: Word = 384;

impl Editor {
    // Read the file `name` in, or start it empty when there is none.
    pub fn load(inout self, name: [Tryte]) -> Result[(), Word] {
        self.name = String::of(name);
        self.quoted_name();
        match read_file(name) {
            Ok(all) => {
                self.text = Text::of(all[..]);
                write(inout self.msg, " {}L, {}B", self.text.lines.len(), all.len());
            }
            Err(E_NOENT) => self.msg.append(" [New]"),
            Err(e) => return Err(e),
        }
        Ok(())
    }

    // The message: the file's name.
    pub fn quoted_name(inout self) {
        let name = String::of(if self.name.is_empty() { "[No Name]" } else { self.name.as_str() });
        self.msg = format("\"{}\"", name);
    }

    // Write the text to `to`, or to the file's own name when that is empty.
    // True if written.
    pub fn write(inout self, to: [Tryte]) -> bool {
        if self.name.is_empty() {
            self.name = String::of(to);
        }
        if self.name.is_empty() {
            self.say("No file name");
            return false;
        }
        let name = String::of(if to.len() == 0 { self.name.as_str() } else { to });
        let all = self.text.whole();
        if let Err(e) = write_file(name.as_str(), all[..]) {
            self.msg = format("{}: ", name);
            error::say(inout self.msg, e);
            return false;
        }
        if name.as_str().same(self.name.as_str()) {
            // Every text undo goes back to differs from the file now.
            self.changed = false;
            self.undo[..].for_each_mut(fn(s) s.changed = true);
            self.redo[..].for_each_mut(fn(s) s.changed = true);
        }
        self.msg = format("\"{}\" {}L, {}B written", name, self.text.lines.len(), all.len());
        true
    }

    // Save the text beside the file, since the editor ends with changes not
    // written: as NAME.save, or NAME.save.1 and on, so that what an earlier
    // end saved stays. The name it has.
    pub fn rescue(self) -> Result[String, Word] {
        let base = format("{}.save", if self.name.is_empty() { "vi" } else { self.name.as_str() });
        let mut name = String::of(base.as_str());
        let mut n = 0;
        loop {
            match fs::stat(name.as_str()) {
                Ok(_) => {
                    n += 1;
                    name = format("{}.{}", base, n);
                }
                Err(E_NOENT) => break,
                Err(e) => return Err(e),
            }
        }
        let file = fs::create_as(name.as_str(), SAVED_MODE)?;
        let all = self.text.whole();
        io::write_all(file.fd(), all[..])?;
        Ok(name)
    }
}
