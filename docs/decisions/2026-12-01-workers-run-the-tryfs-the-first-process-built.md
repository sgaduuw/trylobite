# 2026-12-01 · Workers run the tryfs the first process built

A parallel run failed now and then with no file at
`tools/rust/tryfs/target/release/tryfs`. Each worker ran `cargo build
--release` for the host tool once, and cargo, even with nothing to
rebuild, removes that file and links it again from `deps/` (a new inode
each time, the same mtime): polling the path through 200 such builds
found it missing in 8,658 of 2.16 million looks. A worker running the
tool in that gap got ENOENT. The first process now builds it before its
workers start and hands them the path as `$TRYFS`, which
`tools/fs.py` already honours, so no worker runs cargo for it
(`tests/test_workers.py`). A plain `pytest` or `tools/fs.py` on its own
still builds it, once, in its one process.
