// Variables: the shell's own, and those it exports, which are the
// environment its programs start with.
//
// The shell starts with its environment's variables, all exported, and
// gives PATH and HOME a value if they came without one. A variable set
// with NAME=value is the shell's alone until `export` exports it; an
// exported one's every change goes to the environment at once, so a
// program the shell starts later sees it.

use lex::is_digit;
use shell::fail;
use trystd::env;
use trystd::env::Environ;

// Where programs are looked for without a $PATH.
pub fn default_path() -> Vec[Tryte] { Vec::of("/bin:/sbin") }

pub struct Var { pub name: Vec[Tryte], pub value: Vec[Tryte], pub exported: bool }

pub struct Vars { pub list: Vec[Var], pub environ: Environ }

// Whether `c` can start a variable's name.
pub fn starts_name(c: Tryte) -> bool {
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
}

// How much of the start of `s` can go on in a name: letters, digits and _.
pub fn name_part(s: [Tryte]) -> Word {
    s.position(fn(c) !starts_name(c) && !is_digit(c)).unwrap_or(s.len())
}

// Whether `name` can name a variable.
pub fn is_name(name: [Tryte]) -> bool {
    name.len() > 0 && starts_name(name[0]) && name_part(name) == name.len()
}

impl Vars {
    // The environment's variables, and PATH and HOME.
    pub fn import() -> Vars {
        let mut vars = Vars { list: Vec::new(), environ: Environ::new() };
        let own = env::vars();
        for i in 0..own.count() {
            let entry = own.at(i);
            let n = entry.position(fn(c) c == '=').unwrap_or(entry.len());
            vars.add(entry[..n], env::value(entry), true);
        }
        vars.default("PATH", default_path()[..]);
        vars.default("HOME", "/");
        vars
    }

    fn default(inout self, name: [Tryte], value: [Tryte]) {
        if self.find(name).is_none() {
            self.set(name, value);
            self.export(name);
        }
    }

    fn add(inout self, name: [Tryte], value: [Tryte], exported: bool) {
        self.list.push(Var { name: Vec::of(name), value: Vec::of(value), exported: exported });
    }

    fn find(self, name: [Tryte]) -> Option[Word] {
        self.list[..].position(fn(v) v.name[..].same(name))
    }

    // A copy of what `name` holds, if it is set.
    pub fn get(self, name: [Tryte]) -> Option[Vec[Tryte]] {
        let k = self.find(name)?;
        Some(Vec::of(self.list[k].value[..]))
    }

    // Give `name` the value `value`; an exported one changes in the
    // environment too. False, having said why, if it would not fit there.
    pub fn set(inout self, name: [Tryte], value: [Tryte]) -> bool {
        match self.find(name) {
            Some(k) => {
                if self.list[k].exported && !put(inout self.environ, name, value) {
                    return false;
                }
                self.list[k].value = Vec::of(value);
            }
            None => self.add(name, value, false),
        }
        true
    }

    // Export `name`: from now on it is in the environment. One not set yet
    // gets an empty value.
    pub fn export(inout self, name: [Tryte]) -> bool {
        match self.find(name) {
            Some(k) => {
                if !self.list[k].exported {
                    if !put(inout self.environ, name, self.list[k].value[..]) {
                        return false;
                    }
                    self.list[k].exported = true;
                }
            }
            None => {
                if !put(inout self.environ, name, "") {
                    return false;
                }
                self.add(name, "", true);
            }
        }
        true
    }

    // Forget `name`, and take it out of the environment.
    pub fn unset(inout self, name: [Tryte]) {
        if let Some(k) = self.find(name) {
            if self.list.remove(k).exported {
                let _ = self.environ.remove(name);
            }
        }
    }
}

// Put `name` in the environment, or say why it would not go.
pub fn put(inout environ: Environ, name: [Tryte], value: [Tryte]) -> bool {
    match environ.set(name, value) {
        Ok(_) => true,
        Err(e) => {
            fail(name, e);
            false
        }
    }
}
