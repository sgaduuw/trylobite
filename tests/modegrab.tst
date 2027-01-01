// modegrab PATH: as whoever runs it, wait for PATH and try to open it,
// for writing and for reading. Once it holds a descriptor it says
// `modegrab: held` and ends; when /done appears without that, `modegrab:
// refused, least N`, N the least length it saw the file at (a file seen
// only whole proves nothing about a window). How tests/test_permissions.py
// checks that cp and tar make a private file private from the start, not
// by a chmod after the data: the descriptor was checked once, at open, so
// it outlives the chmod.

use trystd::env;
use trystd::fs;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let path = args.at(1);
    let mut least = 3812798742493; // the largest word
    loop {
        if let Ok(s) = fs::stat(path) {
            least = least.min(s.size);
        }
        if fs::open_to_write(path).is_ok() || fs::open(path).is_ok() {
            println("modegrab: held");
            return 0;
        }
        if fs::stat("/done").is_ok() {
            println("modegrab: refused, least {}", least);
            return 0;
        }
    }
}
