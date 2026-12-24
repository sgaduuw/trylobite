// The console server's test image (make tryst-test): the modules that need
// no kernel. lib.tst, the server's root, is tested on the machine, by
// tests/test_console.py and the tests of getc, signals and job control.

mod readers;
mod typed;
mod foreground;
