// httpd's settings, read from its environment, which svcd makes of the keys
// of its service file. PATH, HOME and the like are there too, so a key it does
// not know is passed over, but for one that starts with `vhost.`.

use ascii;
use trystd::text::next_word;

// A site of its own for some names: vhost.LABEL.name and vhost.LABEL.wwwroot.
pub struct Vhost {
    label: Vec[Tryte],
    names: Vec[Vec[Tryte]], // as `host_name` makes them
    pub root: Vec[Tryte],   // empty until its key comes
}

pub struct Config {
    pub root: Vec[Tryte],
    pub vhosts: Vec[Vhost],
    pub workers: Word,    // threads that serve connections
    pub timeout: Word,    // seconds a read or a write may take
    pub keepalive: Word,  // seconds an idle connection is kept
    pub cache: Word,      // trytes of files kept in memory at most, in all
    pub cache_file: Word, // and of one file; a longer one is read each time
    pub recheck: Word,    // seconds a kept file goes out without a look at it
}

impl Config {
    pub fn standard() -> Config {
        Config {
            root: Vec::of("/var/www"),
            vhosts: Vec::new(),
            workers: 8,
            timeout: 10,
            keepalive: 5,
            // Room for a small site's pages and styles, not its downloads.
            cache: 2048 * 1024,
            cache_file: 256 * 1024,
            recheck: 0,
        }
    }

    // Take one setting, or say why not.
    pub fn set(inout self, key: [Tryte], value: [Tryte]) -> Result[(), String] {
        if key.same("workers") {
            self.workers = number(key, value, 1, 24)?;
        } else if key.same("timeout") {
            self.timeout = number(key, value, 1, 600)?;
        } else if key.same("keepalive") {
            self.keepalive = number(key, value, 0, 600)?;
        } else if key.same("cache") {
            self.cache = number(key, value, 0, 65536)? * 1024;
        } else if key.same("cache_file") {
            self.cache_file = number(key, value, 0, 65536)? * 1024;
        } else if key.same("recheck") {
            self.recheck = number(key, value, 0, 86400)?;
        } else if key.same("wwwroot") {
            self.root = absolute(key, value)?;
        } else if key.len() >= 6 && key[..6].same("vhost.") {
            return self.set_vhost(key, value);
        }
        Ok(())
    }

    fn set_vhost(inout self, key: [Tryte], value: [Tryte]) -> Result[(), String] {
        let rest = key[6..];
        // One dot, with something before it.
        let dot = rest.position(fn(t) t == '.').unwrap_or(0);
        let field = rest[(dot + 1).min(rest.len())..];
        let is_name = field.same("name");
        if dot == 0 || !(is_name || field.same("wwwroot")) {
            return Err(format("{}: unknown key", key));
        }
        let label = rest[..dot];
        let i = match self.vhosts[..].position(fn(v) v.label[..].same(label)) {
            Some(i) => i,
            None => {
                self.vhosts.push(Vhost { label: Vec::of(label), names: Vec::new(), root: Vec::new() });
                self.vhosts.len() - 1
            }
        };
        if is_name {
            self.vhosts[i].names = names(value);
        } else {
            self.vhosts[i].root = absolute(key, value)?;
        }
        Ok(())
    }

    // Whether what was set holds together, or why not.
    pub fn check(self) -> Result[(), String] {
        for i in 0..self.vhosts.len() {
            let label = self.vhosts[i].label[..];
            if self.vhosts[i].names.is_empty() {
                return Err(format("vhost {}: no name", label));
            }
            if self.vhosts[i].root.is_empty() {
                return Err(format("vhost {}: no wwwroot", label));
            }
            for name in self.vhosts[i].names[..] {
                if let Some(j) = self.vhosts[..i].position(fn(v) v.has(name[..])) {
                    let first = self.vhosts[j].label[..];
                    return Err(format("{}: in vhost {} and vhost {}", name[..], first, label));
                }
            }
        }
        Ok(())
    }

    // The root that serves `host` as a request gives it, empty for none.
    pub fn root_for(self, host: [Tryte]) -> [Tryte] from self {
        let name = host_name(host);
        for v in self.vhosts[..] {
            if v.has(name[..]) {
                return v.root[..];
            }
        }
        self.root[..]
    }
}

impl Vhost {
    fn has(self, name: [Tryte]) -> bool { self.names[..].any(fn(n) n[..].same(name)) }
}

// A host's name to compare: without its port or a dot at its end, in lower
// case.
fn host_name(host: [Tryte]) -> Vec[Tryte] {
    let mut end = host.position(fn(t) t == ':').unwrap_or(host.len());
    if end > 0 && host[end - 1] == '.' {
        end -= 1;
    }
    let mut name: Vec[Tryte] = Vec::new();
    for t in host[..end] {
        name.push(ascii::lower(t));
    }
    name
}

// The names in `value`, with spaces or tabs between.
fn names(value: [Tryte]) -> Vec[Vec[Tryte]] {
    let mut text = Vec::of(value);
    for inout t in text[..] {
        if t == '\t' {
            t = ' ';
        }
    }
    let mut names: Vec[Vec[Tryte]] = Vec::new();
    let mut at = 0;
    while let Some(word) = next_word(text[..], inout at) {
        names.push(host_name(word.of(text[..])));
    }
    names
}

fn absolute(key: [Tryte], root: [Tryte]) -> Result[Vec[Tryte], String] {
    // The key, and not the value, which may be empty.
    if root.len() > 0 && root[0] == '/' { Ok(Vec::of(root)) } else { Err(format("{}: not an absolute path", key)) }
}

fn number(key: [Tryte], value: [Tryte], min: Word, max: Word) -> Result[Word, String] {
    let mut n = if value.len() == 0 { max + 1 } else { 0 };
    for t in value {
        // Held just past max, so that no run of digits leaves a word.
        n = if t < '0' || t > '9' { max + 1 } else { (n * 10 + t as Word - '0').min(max + 1) };
        if n > max {
            break;
        }
    }
    if n < min || n > max {
        return Err(format("{}: not a whole number from {} to {}", key, min, max));
    }
    Ok(n)
}
