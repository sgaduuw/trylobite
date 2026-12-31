// Tests of config.tst.

use config::Config;
use trystd::text::next_line;

// The settings of `text`, a KEY=value a line.
fn read(text: [Tryte]) -> Result[Config, String] {
    let mut c = Config::standard();
    let mut at = 0;
    while let Some(l) = next_line(text, inout at) {
        let line = l.of(text);
        let n = line.position(fn(t) t == '=').unwrap();
        c.set(line[..n], line[n + 1..])?;
    }
    c.check()?;
    Ok(c)
}

fn refused(text: [Tryte], why: [Tryte]) -> bool {
    match read(text) {
        Ok(_) => false,
        Err(said) => said[..].same(why),
    }
}

fn numbers(c: Config, workers: Word, timeout: Word, keepalive: Word) -> bool {
    c.workers == workers && c.timeout == timeout && c.keepalive == keepalive
}

#[test]
fn what_is_not_set_is_standard() {
    let c = read("PATH=/bin\nHOME=\n").unwrap();
    assert(c.root[..].same("/var/www") && c.vhosts.is_empty());
    assert(numbers(c, 8, 10, 5));
    assert_eq(c.cache, 2048 * 1024);
    assert_eq(c.cache_file, 256 * 1024);
    assert_eq(c.recheck, 0);
}

#[test]
fn numbers_are_held_to_their_ranges() {
    assert(numbers(read("workers=24\ntimeout=600\nkeepalive=0").unwrap(), 24, 600, 0));
    assert(numbers(read("workers=1\ntimeout=1\nkeepalive=600").unwrap(), 1, 1, 600));
    assert_eq(read("workers=0000000000000000000024").unwrap().workers, 24);
    let c = read("cache=0\ncache_file=65536\nrecheck=86400").unwrap();
    assert(c.cache == 0 && c.cache_file == 65536 * 1024 && c.recheck == 86400);
    let workers = "workers: not a whole number from 1 to 24";
    assert(refused("workers=25", workers));
    assert(refused("workers=0", workers));
    assert(refused("workers=x", workers));
    assert(refused("workers=", workers));
    assert(refused("workers= 3", workers));
    assert(refused("workers=3 ", workers));
    assert(refused("workers=+3", workers));
    assert(refused("workers=99999999999999999999999999", workers));
    assert(refused("timeout=0", "timeout: not a whole number from 1 to 600"));
    assert(refused("timeout=601", "timeout: not a whole number from 1 to 600"));
    assert(refused("keepalive=601", "keepalive: not a whole number from 0 to 600"));
    assert(refused("keepalive=-0", "keepalive: not a whole number from 0 to 600"));
    assert(refused("keepalive=", "keepalive: not a whole number from 0 to 600"));
    assert(refused("cache=65537", "cache: not a whole number from 0 to 65536"));
    assert(refused("cache_file=65537", "cache_file: not a whole number from 0 to 65536"));
    assert(refused("recheck=86401", "recheck: not a whole number from 0 to 86400"));
}

#[test]
fn a_host_picks_its_root() {
    let c = read("wwwroot=/w\nvhost.s1.name=www.Eelco.nl  eelco.nl\nvhost.s1.wwwroot=/srv/eelco\nvhost.o.wwwroot=/srv/nu\nvhost.o.name=a.nl\tnu.nl").unwrap();
    assert(c.root_for("EELCO.nl:80").same("/srv/eelco"));
    assert(c.root_for("www.eelco.nl.").same("/srv/eelco"));
    assert(c.root_for("www.eelco.nl.:80").same("/srv/eelco"));
    assert(c.root_for("nu.nl").same("/srv/nu"));
    assert(c.root_for("xnu.nl").same("/w"));
    assert(c.root_for("nu.nl..").same("/w"));
    assert(c.root_for("").same("/w"));
    assert_eq(c.vhosts.len(), 2);
}

#[test]
fn a_vhost_is_whole_or_refused() {
    assert(refused("vhost.a.wwwroot=/x", "vhost a: no name"));
    assert(refused("vhost.a.name=\nvhost.a.wwwroot=/x", "vhost a: no name"));
    assert(refused("vhost.a.name=x", "vhost a: no wwwroot"));
    assert(refused("vhost.a.name=x\nvhost.a.wwwroot=/1\nvhost.b.name=y X.\nvhost.b.wwwroot=/2",
        "x: in vhost a and vhost b"));
    assert(refused("vhost.a.port=80", "vhost.a.port: unknown key"));
    assert(refused("vhost.a=x", "vhost.a: unknown key"));
    assert(refused("vhost.a.=x", "vhost.a.: unknown key"));
    assert(refused("vhost.a.b.name=x", "vhost.a.b.name: unknown key"));
    assert(refused("vhost..name=x", "vhost..name: unknown key"));
    assert(refused("vhost.name=x", "vhost.name: unknown key"));
}

#[test]
fn a_root_is_absolute() {
    assert(refused("wwwroot=w", "wwwroot: not an absolute path"));
    assert(refused("wwwroot=", "wwwroot: not an absolute path"));
    assert(refused("vhost.a.name=x\nvhost.a.wwwroot=srv/x", "vhost.a.wwwroot: not an absolute path"));
}
