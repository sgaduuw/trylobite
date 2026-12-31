// What httpd's threads share.

use cache::Cache;
use config::Config;
use conns::Conns;
use log::Log;
use trystd::sync::Mutex;

pub struct Shared {
    pub config: Config,
    pub cache: Mutex[Cache],
    pub conns: Conns,
    pub log: Log,
    count: Option[Word], // requests to answer before httpd ends, if it does
    claimed: AtomicWord, // answered, or about to be
    running: AtomicWord, // workers that have not stopped
    held: AtomicWord,    // connections accepted and not yet closed
    limit: Word,         // the most the port may hold
}

impl Shared {
    pub fn new(sink config: Config, count: Option[Word], limit: Word) -> Shared {
        let cache = Mutex::new(Cache::new(config.cache, config.cache_file));
        let conns = Conns::new(config.workers);
        let running = AtomicWord::new(config.workers);
        Shared {
            config: config,
            cache: cache,
            conns: conns,
            log: Log::new(),
            count: count,
            claimed: AtomicWord::new(0),
            running: running,
            held: AtomicWord::new(0),
            limit: limit,
        }
    }

    // Take a number for a request about to be answered: false once `count` are
    // taken, so that exactly that many are, however the workers race.
    pub fn claim(self) -> bool {
        self.count.is_none_or(fn(n) self.claimed.fetch_add(1, Order::Relaxed) < n)
    }

    // Whether every request there is to answer has been claimed.
    pub fn has_ended(self) -> bool {
        self.count.is_some_and(fn(n) self.claimed.load(Order::Relaxed) >= n)
    }

    pub fn accepted(self) { self.held.fetch_add(1, Order::Relaxed); }

    pub fn closed(self) { self.held.fetch_add(-1, Order::Relaxed); }

    // Whether the port holds all it may: ipd then drops who comes next, so
    // nobody can be seen waiting in line.
    pub fn is_full(self) -> bool { self.held.load(Order::Relaxed) >= self.limit }

    // A worker stops: whether it is the last.
    pub fn stopped(self) -> bool { self.running.fetch_add(-1, Order::AcqRel) == 1 }
}
