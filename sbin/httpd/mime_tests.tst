// Tests of mime.tst.

use mime;

fn is(path: [Tryte], type_: [Tryte]) -> bool { mime::type_of(path)[..].same(type_) }

#[test]
fn the_last_extension_counts_in_any_case() {
    assert(is("/var/www/index.HTML", "text/html; charset=utf-8"));
    assert(is("/a.tar.svg", "image/svg+xml"));
    assert(is("/.png", "image/png"));
    assert(is("/x.woff2", "font/woff2"));
}

#[test]
fn others_are_octets() {
    assert(is("/site.html/file", "application/octet-stream")); // its directory's
    assert(is("/woff2", "application/octet-stream"));
    assert(is("/x.unknown", "application/octet-stream"));
    assert(is("/x.", "application/octet-stream"));
}
