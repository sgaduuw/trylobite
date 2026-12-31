// httpd's test image (make tryst-test): the modules that need no kernel. The
// others are tested by tests/test_httpd.py, on the machine.

mod ascii;
mod body;
mod cache;
mod cache_tests;
mod config;
mod config_tests;
mod date;
mod date_tests;
mod escape;
mod escape_tests;
mod mime;
mod mime_tests;
mod path;
mod path_tests;
mod request;
mod request_tests;
mod status;
mod utf8;
mod utf8_tests;
