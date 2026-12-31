// Content types by file extension.

use ascii;
use trystd::text::next_word;

// The type of the file at `path`: that of its name's extension, the part after
// its last dot.
pub fn type_of(path: [Tryte]) -> String {
    let name = path[path.rposition(fn(t) t == '/').map(fn(i) i + 1).unwrap_or(0)..];
    let ext = name[name.rposition(fn(t) t == '.').map(fn(i) i + 1).unwrap_or(name.len())..];
    let text = "html html htm html css css js javascript mjs javascript txt plain";
    if let Some(kind) = kind_of(ext, text) {
        return format("text/{}; charset=utf-8", kind[..]);
    }
    let image = "svg svg+xml png png jpg jpeg jpeg jpeg gif gif webp webp avif avif ico x-icon";
    if let Some(kind) = kind_of(ext, image) {
        return format("image/{}", kind[..]);
    }
    if let Some(kind) = kind_of(ext, "woff2 woff2 woff woff") {
        return format("font/{}", kind[..]);
    }
    let other = kind_of(ext, "json json xml xml pdf pdf wasm wasm");
    format("application/{}", other.unwrap_or(String::of("octet-stream"))[..])
}

// What follows `ext` in `kinds`, extensions each with its kind.
fn kind_of(ext: [Tryte], kinds: [Tryte]) -> Option[String] {
    let mut at = 0;
    while let Some(known) = next_word(kinds, inout at) {
        let kind = next_word(kinds, inout at)?;
        if ascii::is(ext, known.of(kinds)) {
            return Some(String::of(kind.of(kinds)));
        }
    }
    None
}
