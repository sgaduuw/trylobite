# 2026-12-24 · Programs in Tryst: `tar`

`bin/tar` is Tryst: the header's format (`header.tst`), making an archive
(`create.tst`), reading one (`members.tst`), and what is said
(`report.tst`). It brought `fs::make_dir_as` and `fs::set_modified` to
`tryst/trystd`.

**Data moves 12 records at a time,** not one. Each write to a file has the
file server copy and sum a block whole (`io::COPY_CHUNK`), so a file in
writes of 512 trytes cost four to five times the steps.

**Differences.** A file cut short by the end of the archive keeps the part
of its last record that was there. A size past 4,294,967,295 is a
size, where the Rust, whose sizes were 32 bits, said `not a tar archive`. A
file whose header has a mode past 32 bits, which no tar writes, gets that
mode's permission bits, less the umask's; the Rust gave it none.
The checksum of a header with a name past Latin-1 is kept within its six
digits.

**Left as it was: a directory's time and mode are given back when it is
made,** not after its members, as GNU tar does. So a directory that gets
members has the time they were taken out, and one its owner may not write
to refuses them, unless root runs tar.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
without the command). `big` is a file of 39,000 trytes, `d` a directory of
20 files of 200:

| | Rust | Tryst |
| --- | ---: | ---: |
| image, trytes | 22,937 | 14,070 |
| `tar cf a.tar big` | 3,529,338 | 864,254 |
| `tar xf a.tar`, `big` | 3,461,041 | 734,862 |
| `tar cf a.tar d` | 3,256,241 | 3,211,453 |
| `tar tf a.tar`, `d` | 680,019 | 672,918 |
| `tar xf a.tar`, `d` | 3,921,860 | 3,926,406 |
