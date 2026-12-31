// The statuses httpd answers with.

pub const OK: Word = 200;
pub const MOVED: Word = 301;
pub const NOT_MODIFIED: Word = 304;
pub const BAD_REQUEST: Word = 400;
pub const FORBIDDEN: Word = 403;
pub const NOT_FOUND: Word = 404;
pub const NOT_ALLOWED: Word = 405;
pub const TIMEOUT: Word = 408;
pub const TOO_LARGE: Word = 431;
pub const SERVER_ERROR: Word = 500;
pub const NOT_IMPLEMENTED: Word = 501;
pub const UNAVAILABLE: Word = 503;

pub fn reason(code: Word) -> String {
    match code {
        OK => String::of("OK"),
        MOVED => String::of("Moved Permanently"),
        NOT_MODIFIED => String::of("Not Modified"),
        BAD_REQUEST => String::of("Bad Request"),
        FORBIDDEN => String::of("Forbidden"),
        NOT_FOUND => String::of("Not Found"),
        NOT_ALLOWED => String::of("Method Not Allowed"),
        TIMEOUT => String::of("Request Timeout"),
        TOO_LARGE => String::of("Request Header Fields Too Large"),
        NOT_IMPLEMENTED => String::of("Not Implemented"),
        UNAVAILABLE => String::of("Service Unavailable"),
        _ => String::of("Internal Server Error"),
    }
}
