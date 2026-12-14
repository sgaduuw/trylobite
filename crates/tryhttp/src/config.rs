//! httpd's configuration, read from the service file's keys. svcd passes
//! those keys as httpd's environment, so `config` also sees `PATH`, `HOME`
//! and the like, and ignores everything that is not `wwwroot` or `vhost.*`.

use crate::normalise_host;
use alloc::string::{String, ToString};
use alloc::vec::Vec;
use core::fmt;
use core::time::Duration;
use trynum::Word;

pub const DEFAULT_ROOT: &str = "/var/www";

#[cfg_attr(test, derive(Debug))]
#[derive(PartialEq)]
pub struct Vhost {
    pub label: String,
    /// Normalised: see [`normalise_host`].
    pub names: Vec<String>,
    pub wwwroot: String,
}

#[cfg_attr(test, derive(Debug))]
#[derive(PartialEq)]
pub struct Config {
    pub wwwroot: String,
    pub vhosts: Vec<Vhost>,
    /// Threads serving connections.
    pub workers: usize,
    /// Seconds a read or write on a connection may take.
    pub timeout: u32,
    /// Seconds an idle connection is kept for another request.
    pub keepalive: u32,
    /// Bytes of files' bodies kept in memory at most, in all (`cache`,
    /// in KiB); 0 keeps none.
    pub cache: usize,
    /// Bytes of one file's body kept at most (`cache_file`, in KiB); a
    /// longer file is read from the disk each time, in pieces.
    pub cache_file: usize,
    /// How long a kept file goes out without being looked up to see
    /// that it has not changed (`recheck`, in seconds); zero looks every
    /// time.
    pub recheck: Duration,
}

#[cfg_attr(test, derive(Debug))]
#[derive(PartialEq)]
pub enum ConfigError {
    NoName(String),
    NoRoot(String),
    TwoVhosts {
        name: String,
        first: String,
        second: String,
    },
    UnknownKey(String),
    /// The key whose root is not absolute (`wwwroot`,
    /// `vhost.LABEL.wwwroot`): the value may be empty, and the key is
    /// what to look for in the service file.
    NotAbsolute(String),
    /// The key whose value is not a whole number from `min` to `max`.
    BadNumber {
        key: String,
        min: u32,
        max: u32,
    },
}

impl fmt::Display for ConfigError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NoName(l) => write!(f, "vhost {l}: no name"),
            Self::NoRoot(l) => write!(f, "vhost {l}: no wwwroot"),
            Self::TwoVhosts {
                name,
                first,
                second,
            } => write!(f, "{name}: in vhost {first} and vhost {second}"),
            Self::UnknownKey(k) => write!(f, "{k}: unknown key"),
            Self::NotAbsolute(k) => write!(f, "{k}: not an absolute path"),
            Self::BadNumber { key, min, max } => {
                write!(f, "{key}: not a whole number from {min} to {max}")
            }
        }
    }
}

impl ConfigError {
    /// What `Display` writes, without core::fmt, given to `out` a piece
    /// at a time. It replaces `Display` in #223.
    pub fn write_message<W: FnMut(&[u8])>(&self, out: &mut W) {
        let mut all = |parts: &[&str]| parts.iter().for_each(|p| out(p.as_bytes()));
        match self {
            Self::NoName(l) => all(&["vhost ", l, ": no name"]),
            Self::NoRoot(l) => all(&["vhost ", l, ": no wwwroot"]),
            Self::TwoVhosts {
                name,
                first,
                second,
            } => all(&[name, ": in vhost ", first, " and vhost ", second]),
            Self::UnknownKey(k) => all(&[k, ": unknown key"]),
            Self::NotAbsolute(k) => all(&[k, ": not an absolute path"]),
            Self::BadNumber { key, min, max } => {
                all(&[key, ": not a whole number from "]);
                Word::new((*min).into()).write_decimal(out);
                out(b" to ");
                Word::new((*max).into()).write_decimal(out);
            }
        }
    }
}

/// A vhost as its keys arrive, before it is known to be complete.
struct Partial {
    label: String,
    names: Option<Vec<String>>,
    wwwroot: Option<String>,
}

/// The root `key` gives, if it is absolute.
fn absolute(key: &str, root: &str) -> Result<String, ConfigError> {
    if root.starts_with('/') {
        Ok(root.to_string())
    } else {
        Err(ConfigError::NotAbsolute(key.to_string()))
    }
}

/// The number `key` gives, if it is digits only and from `min` to `max`.
fn number(key: &str, value: &str, min: u32, max: u32) -> Result<u32, ConfigError> {
    let bad = || ConfigError::BadNumber {
        key: key.to_string(),
        min,
        max,
    };
    if value.is_empty() || !value.bytes().all(|c| c.is_ascii_digit()) {
        return Err(bad());
    }
    value
        .parse()
        .ok()
        .filter(|n| (min..=max).contains(n))
        .ok_or_else(bad)
}

pub fn config<'a>(vars: impl Iterator<Item = (&'a str, &'a str)>) -> Result<Config, ConfigError> {
    let mut wwwroot = DEFAULT_ROOT.to_string();
    let (mut workers, mut timeout, mut keepalive) = (8, 10, 5);
    // The cache in KiB: room for a small site's pages and styles, not its
    // downloads, which stream as before.
    let (mut cache, mut cache_file) = (2048, 256);
    // Look a kept file up on every request, unless told it changes
    // seldom enough to send it unchecked for a while.
    let mut recheck = 0;
    let mut partials: Vec<Partial> = Vec::new();
    for (key, value) in vars {
        match key {
            "workers" => workers = number(key, value, 1, 24)?,
            "timeout" => timeout = number(key, value, 1, 600)?,
            "keepalive" => keepalive = number(key, value, 0, 600)?,
            "cache" => cache = number(key, value, 0, 65_536)?,
            "cache_file" => cache_file = number(key, value, 0, 65_536)?,
            "recheck" => recheck = number(key, value, 0, 86_400)?,
            _ => {}
        }
        if key == "wwwroot" {
            wwwroot = absolute(key, value)?;
            continue;
        }
        let Some(rest) = key.strip_prefix("vhost.") else {
            continue;
        };
        let unknown = || ConfigError::UnknownKey(key.to_string());
        let (label, field) = rest.rsplit_once('.').ok_or_else(unknown)?;
        if label.is_empty() || label.contains('.') {
            return Err(unknown());
        }
        let at = match partials.iter().position(|p| p.label == label) {
            Some(at) => at,
            None => {
                partials.push(Partial {
                    label: label.to_string(),
                    names: None,
                    wwwroot: None,
                });
                partials.len() - 1
            }
        };
        let p = &mut partials[at];
        match field {
            "name" => {
                p.names = Some(value.split_whitespace().map(normalise_host).collect());
            }
            "wwwroot" => p.wwwroot = Some(absolute(key, value)?),
            _ => return Err(unknown()),
        }
    }
    let mut vhosts: Vec<Vhost> = Vec::new();
    for p in partials {
        let names = p
            .names
            .filter(|n| !n.is_empty())
            .ok_or_else(|| ConfigError::NoName(p.label.clone()))?;
        let root = p
            .wwwroot
            .ok_or_else(|| ConfigError::NoRoot(p.label.clone()))?;
        for name in &names {
            if let Some(first) = vhosts.iter().find(|v| v.names.contains(name)) {
                return Err(ConfigError::TwoVhosts {
                    name: name.clone(),
                    first: first.label.clone(),
                    second: p.label,
                });
            }
        }
        vhosts.push(Vhost {
            label: p.label,
            names,
            wwwroot: root,
        });
    }
    Ok(Config {
        wwwroot,
        vhosts,
        workers: workers as usize,
        timeout,
        keepalive,
        cache: cache as usize * 1024,
        cache_file: cache_file as usize * 1024,
        recheck: Duration::from_secs(recheck.into()),
    })
}

impl Config {
    /// `timeout` as a word, which replaces the field in #223.
    pub fn timeout_w(&self) -> Word {
        Word::new(self.timeout.into())
    }

    /// `keepalive` as a word, which replaces the field in #223.
    pub fn keepalive_w(&self) -> Word {
        Word::new(self.keepalive.into())
    }

    /// The root serving `host` (raw, as received): the first vhost naming
    /// it, else the default.
    pub fn root_for(&self, host: Option<&str>) -> &str {
        let Some(host) = host else {
            return &self.wwwroot;
        };
        let host = normalise_host(host);
        self.vhosts
            .iter()
            .find(|v| v.names.contains(&host))
            .map_or(self.wwwroot.as_str(), |v| v.wwwroot.as_str())
    }

    /// The default root and each vhost's, for httpd's start-up checks.
    pub fn roots(&self) -> impl Iterator<Item = &str> {
        core::iter::once(self.wwwroot.as_str())
            .chain(self.vhosts.iter().map(|v| v.wwwroot.as_str()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use alloc::format;

    fn cfg(kv: &[(&'static str, &'static str)]) -> Result<Config, ConfigError> {
        config(kv.iter().copied())
    }

    #[test]
    fn default() {
        let c = cfg(&[("PATH", "/bin")]).unwrap();
        assert_eq!(c.wwwroot, "/var/www");
        assert!(c.vhosts.is_empty());
        assert_eq!((c.workers, c.timeout, c.keepalive), (8, 10, 5));
        assert_eq!((c.cache, c.cache_file), (2048 * 1024, 256 * 1024));
        assert_eq!(c.recheck, Duration::ZERO);
    }

    #[test]
    fn cache_sizes() {
        let c = cfg(&[("cache", "0"), ("cache_file", "65536")]).unwrap();
        assert_eq!((c.cache, c.cache_file), (0, 65536 * 1024));
        for key in ["cache", "cache_file"] {
            assert_eq!(
                cfg(&[(key, "65537")]),
                Err(ConfigError::BadNumber {
                    key: key.into(),
                    min: 0,
                    max: 65536
                })
            );
        }
    }

    #[test]
    fn recheck() {
        let c = cfg(&[("recheck", "86400")]).unwrap();
        assert_eq!(c.recheck, Duration::from_secs(86_400));
        assert_eq!(
            cfg(&[("recheck", "86401")]),
            Err(ConfigError::BadNumber {
                key: "recheck".into(),
                min: 0,
                max: 86400
            })
        );
    }

    #[test]
    fn numbers() {
        let c = cfg(&[("workers", "24"), ("timeout", "600"), ("keepalive", "0")]).unwrap();
        assert_eq!((c.workers, c.timeout, c.keepalive), (24, 600, 0));
        let c = cfg(&[("workers", "1"), ("timeout", "1"), ("keepalive", "600")]).unwrap();
        assert_eq!((c.workers, c.timeout, c.keepalive), (1, 1, 600));
        for v in ["25", "0", "x", "", " 3"] {
            assert_eq!(
                cfg(&[("workers", v)]),
                Err(ConfigError::BadNumber {
                    key: "workers".into(),
                    min: 1,
                    max: 24
                }),
                "{v:?}"
            );
        }
        for v in ["0", "601"] {
            assert!(matches!(
                cfg(&[("timeout", v)]),
                Err(ConfigError::BadNumber {
                    min: 1,
                    max: 600,
                    ..
                })
            ));
        }
        assert!(matches!(
            cfg(&[("keepalive", "601")]),
            Err(ConfigError::BadNumber {
                min: 0,
                max: 600,
                ..
            })
        ));
        let e = cfg(&[("workers", "0")]).unwrap_err();
        assert_eq!(format!("{e}"), "workers: not a whole number from 1 to 24");
    }

    #[test]
    fn vhosts() {
        let c = cfg(&[
            ("wwwroot", "/w"),
            ("vhost.s1.name", "www.Eelco.nl eelco.nl"),
            ("vhost.s1.wwwroot", "/srv/eelco"),
            ("vhost.o.wwwroot", "/srv/nu"),
            ("vhost.o.name", "nu.nl"),
        ])
        .unwrap();
        assert_eq!(c.root_for(Some("EELCO.nl:80")), "/srv/eelco");
        assert_eq!(c.root_for(Some("nu.nl.")), "/srv/nu");
        assert_eq!(c.root_for(Some("xnu.nl")), "/w");
        assert_eq!(c.root_for(None), "/w");
        assert_eq!(c.roots().count(), 3);
    }

    #[test]
    fn refused() {
        assert!(
            matches!(cfg(&[("vhost.a.wwwroot", "/x")]), Err(ConfigError::NoName(l)) if l == "a")
        );
        assert!(matches!(
            cfg(&[("vhost.a.name", ""), ("vhost.a.wwwroot", "/x")]),
            Err(ConfigError::NoName(_))
        ));
        assert!(matches!(cfg(&[("vhost.a.name", "x")]), Err(ConfigError::NoRoot(l)) if l == "a"));
        assert!(matches!(
            cfg(&[
                ("vhost.a.name", "x"),
                ("vhost.a.wwwroot", "/1"),
                ("vhost.b.name", "X."),
                ("vhost.b.wwwroot", "/2")
            ]),
            Err(ConfigError::TwoVhosts { .. })
        ));
        assert!(
            matches!(cfg(&[("vhost.a.port", "80")]), Err(ConfigError::UnknownKey(k)) if k == "vhost.a.port")
        );
        assert!(matches!(
            cfg(&[("vhost.a", "x")]),
            Err(ConfigError::UnknownKey(_))
        ));
        assert!(matches!(
            cfg(&[("vhost.a.b.name", "x")]),
            Err(ConfigError::UnknownKey(_))
        ));
        assert!(matches!(
            cfg(&[("vhost..name", "x")]),
            Err(ConfigError::UnknownKey(_))
        ));
        for root in ["w", ""] {
            assert!(
                matches!(cfg(&[("wwwroot", root)]), Err(ConfigError::NotAbsolute(k)) if k == "wwwroot")
            );
        }
        assert!(matches!(
            cfg(&[("vhost.a.name", "x"), ("vhost.a.wwwroot", "srv/x")]),
            Err(ConfigError::NotAbsolute(k)) if k == "vhost.a.wwwroot"
        ));
    }

    #[test]
    fn the_word_forms_say_what_the_old_ones_say() {
        let errors = [
            ConfigError::NoName("site1".into()),
            ConfigError::NoRoot("site1".into()),
            ConfigError::TwoVhosts {
                name: "nu.nl".into(),
                first: "a".into(),
                second: "b".into(),
            },
            ConfigError::UnknownKey("vhost.a.port".into()),
            ConfigError::NotAbsolute("wwwroot".into()),
            ConfigError::BadNumber {
                key: "workers".into(),
                min: 0,
                max: u32::MAX,
            },
        ];
        for e in errors {
            let mut said = alloc::vec::Vec::new();
            e.write_message(&mut |b: &[u8]| said.extend_from_slice(b));
            assert_eq!(said, format!("{e}").into_bytes(), "{e}");
        }
        let c = cfg(&[("timeout", "600"), ("keepalive", "0")]).unwrap();
        assert_eq!(
            (c.timeout_w(), c.keepalive_w()),
            (Word::new(600), Word::new(0))
        );
    }

    #[test]
    fn messages() {
        let two = cfg(&[
            ("vhost.a.name", "nu.nl"),
            ("vhost.a.wwwroot", "/1"),
            ("vhost.b.name", "nu.nl"),
            ("vhost.b.wwwroot", "/2"),
        ])
        .unwrap_err();
        assert_eq!(format!("{two}"), "nu.nl: in vhost a and vhost b");
        assert_eq!(
            format!("{}", ConfigError::NoName("site1".into())),
            "vhost site1: no name"
        );
        assert_eq!(
            format!("{}", ConfigError::NoRoot("site1".into())),
            "vhost site1: no wwwroot"
        );
        assert_eq!(
            format!("{}", ConfigError::UnknownKey("vhost.a.port".into())),
            "vhost.a.port: unknown key"
        );
        // The key, not the value, which may be empty.
        let empty = cfg(&[("wwwroot", "")]).unwrap_err();
        assert_eq!(format!("{empty}"), "wwwroot: not an absolute path");
        let vhost = cfg(&[("vhost.a.name", "x"), ("vhost.a.wwwroot", "")]).unwrap_err();
        assert_eq!(format!("{vhost}"), "vhost.a.wwwroot: not an absolute path");
    }
}
