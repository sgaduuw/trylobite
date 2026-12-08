//! tryfs: make and change trylobite filesystem images on the host, with
//! crates/tryfs, the code the file server runs (docs/filesystem.md).
//! tools/fs.py drives it; tests and `make` reach it through that.
//!
//!     tryfs new IMAGE BLOCKS [DISK_BLOCKS]   a new, empty filesystem
//!     tryfs mkdir IMAGE PATH                 a directory
//!     tryfs put IMAGE PATH FILE              a file holding FILE's trytes
//!     tryfs get IMAGE PATH FILE              a file's trytes, to FILE (- for stdout)
//!     tryfs rm IMAGE PATH                    remove a file
//!     tryfs rmdir IMAGE PATH                 remove an empty directory
//!     tryfs mv IMAGE FROM TO                 rename
//!     tryfs chmod IMAGE PATH MODE            permissions, in decimal
//!     tryfs chown IMAGE PATH UID GID
//!     tryfs utimes IMAGE PATH ATIME MTIME    access and modification times, in seconds
//!     tryfs ls IMAGE PATH                    a directory's entries, one JSON object a line
//!     tryfs stat IMAGE PATH                  what PATH names, as JSON, with
//!                                            "data": each file block's disk block
//!                                            (none for a file kept inline)
//!     tryfs istat IMAGE INO                  the same for an inode, by number
//!     tryfs info IMAGE                       the superblocks, the free and the
//!                                            held blocks and the reserve, as JSON
//!     tryfs check IMAGE                      check it all (fsck): what is wrong, exit 1
//!     tryfs boot IMAGE FILE PAGE ENTRY       FILE's trytes as the boot record's blocks
//!     tryfs noboot IMAGE                     no boot record
//!     tryfs batch IMAGE                      the commands on standard input, a line
//!                                            each, fields split by tabs, the image left out
//!
//! FILEs of trytes are as disk images are: each tryte a little-endian
//! i16. Paths start at the root. Times are now, or TRYFS_TIME's seconds
//! if it is set, so that a build can be repeated exactly.
//!
//! A command that changes the filesystem (in a batch, each line that
//! does) ends with two commits, the second of nothing (`Fs::commit_both`),
//! so that both superblocks name its tree: an image made here falls back
//! to the same state from either, holds no blocks for the older one, and
//! has the boot record in block 0 whichever block the first commit wrote.

use std::io::{self, BufRead, Read, Write};
use std::process::ExitCode;

use tryfs::check;
use tryfs::inline::Span;
use tryfs::key::NAME_LEN;
use tryfs::layout::*;
use tryfs::mem::MemStore;
use tryfs::tree::Item;
use tryfs::{Boot, Fs, Inode, Store, Super, Time};
use trynum::{Tryte, Word};

type Disk = Fs<MemStore>;

/// What an E_ number is called.
fn error_name(e: tryfs::Error) -> String {
    let e = e.to_i64();
    let names = [
        (E_NOFS, "no filesystem"),
        (E_NOENT, "no such file or directory"),
        (E_NOTDIR, "not a directory"),
        (E_ISDIR, "is a directory"),
        (E_INVAL, "invalid"),
        (E_NAMETOOLONG, "name too long"),
        (E_IO, "damaged"),
        (E_EXIST, "exists"),
        (E_NOSPC, "no space left"),
        (E_NOTEMPTY, "directory not empty"),
        (E_FBIG, "file too large"),
        (E_BUSY, "busy"),
    ];
    match names.iter().find(|(n, _)| *n == e) {
        Some((_, name)) => format!("{name} ({e})"),
        None => format!("error {e}"),
    }
}

/// A path's code points as trytes: one past a tryte is no name's.
fn cps(s: &str) -> tryfs::Result<Vec<Tryte>> {
    s.chars().map(|c| Word::from_i64(c as i64).and_then(Tryte::try_from_word).ok_or(tryfs::consts::E_INVAL)).collect()
}

fn text(cps: &[Tryte]) -> String {
    cps.iter().map(|&c| Word::from(c).to_u32().and_then(char::from_u32).unwrap_or('\u{fffd}')).collect()
}

fn now() -> Time {
    if let Some(secs) = std::env::var("TRYFS_TIME").ok().and_then(|s| s.parse().ok()) {
        return Time { secs, nanos: 0 };
    }
    let d = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
    Time { secs: d.as_secs() as i64, nanos: d.subsec_nanos() as i64 }
}

fn read_trytes(file: &str) -> Result<Vec<i64>, String> {
    let data = if file == "-" {
        let mut v = Vec::new();
        io::stdin().read_to_end(&mut v).map_err(|e| e.to_string())?;
        v
    } else {
        std::fs::read(file).map_err(|e| format!("{file}: {e}"))?
    };
    let trytes: Vec<i64> = data.chunks_exact(2).map(|c| i16::from_le_bytes([c[0], c[1]]) as i64).collect();
    // A tryte is within ±9,841: a file that holds anything else is not
    // trytes, and its words would not be words.
    if trytes.iter().any(|t| t.abs() > (PAGE - 1) / 2) {
        return Err(format!("{file}: not a file of trytes (one is past ±9,841)"));
    }
    Ok(trytes)
}

fn write_trytes(file: &str, trytes: &[i64]) -> Result<(), String> {
    let data: Vec<u8> = trytes.iter().flat_map(|&t| (t as i16).to_le_bytes()).collect();
    if file == "-" {
        io::stdout().write_all(&data).map_err(|e| e.to_string())
    } else {
        std::fs::write(file, data).map_err(|e| format!("{file}: {e}"))
    }
}

fn load(image: &str) -> Result<Disk, String> {
    let data = std::fs::read(image).map_err(|e| format!("{image}: {e}"))?;
    let store = MemStore::from_image(&data).map_err(|e| format!("{image}: {}", error_name(e)))?;
    let mut fs = Fs::new(store);
    fs.mount().map_err(|e| format!("{image}: {}", error_name(e)))?;
    fs.now = now();
    Ok(fs)
}

fn save(fs: &Disk, image: &str) -> Result<(), String> {
    std::fs::write(image, fs.store.image()).map_err(|e| format!("{image}: {e}"))
}

/// The directory a path's last name is in, and that name.
fn parent(fs: &mut Disk, path: &str) -> tryfs::Result<(i64, Vec<Tryte>)> {
    let p = cps(path)?;
    if p.len() > PATH_MAX as usize {
        return Err(tryfs::consts::E_NAMETOOLONG); // as the file server has it
    }
    let last = fs.walk_path(ROOT_INO, &p)?;
    Ok((last.dir, p[last.start..last.end].to_vec()))
}

/// Make `path` a file holding `trytes`, made if missing: with MODE_FILE,
/// or MODE_PROGRAM (0o755) for a program file.
fn put(fs: &mut Disk, path: &str, trytes: &[i64]) -> tryfs::Result<()> {
    let (dir, name) = parent(fs, path)?;
    let node = fs.iget(dir)?;
    let ino = match fs.lookup(&node, &name)? {
        Some(ino) => {
            if fs.iget(ino)?.is_dir() {
                return Err(tryfs::consts::E_ISDIR);
            }
            fs.truncate(ino)?;
            ino
        }
        None => {
            let program = trytes.len() >= 3 && tryfs::mem::join([trytes[0], trytes[1], trytes[2]]) == EXEC_MAGIC;
            fs.create(dir, &name, T_FILE, if program { MODE_PROGRAM } else { MODE_FILE })?.ino
        }
    };
    // Through write_at, as the file server writes, a block's worth a
    // call: a file of at most INLINE_MAX trytes is kept inline.
    for (k, chunk) in trytes.chunks(PAGE as usize).enumerate() {
        fs.write_at(ino, k as i64 * PAGE, chunk.len() as i64, |st, s, at| {
            st.set_trytes_at(s, at, chunk);
            Ok(())
        })?;
    }
    let mut node = fs.iget(ino)?;
    node.size = trytes.len() as i64;
    node.mtime = fs.now;
    node.ctime = fs.now;
    fs.iput(&node)
}

/// The trytes of the file `path` names.
fn get(fs: &mut Disk, path: &str) -> tryfs::Result<Vec<i64>> {
    let ino = fs.resolve(ROOT_INO, &cps(path)?)?;
    let node = fs.iget(ino)?;
    if node.is_dir() {
        return Err(tryfs::consts::E_ISDIR);
    }
    let mut out = Vec::with_capacity(node.size as usize);
    while (out.len() as i64) < node.size {
        // Through read_at, as the file server reads: trytes only if they
        // are what was written, inline or in a block, and E_IO for damage.
        // To the end of the block or the file, whichever comes first.
        let pos = out.len() as i64;
        let n = (PAGE - pos % PAGE).min(node.size - pos) as usize;
        match fs.read_at(ino, pos)? {
            // A MemStore's slot is its block.
            Span::At(s, at) => out.extend_from_slice(&fs.store.trytes(s as i64)[at..at + n]),
            Span::Zeros => out.extend(std::iter::repeat_n(0, n)),
        }
    }
    Ok(out)
}

fn time_json(t: Time) -> String {
    format!("[{}, {}]", t.secs, t.nanos)
}

fn inode_json(fs: &mut Disk, name: Option<&str>, node: &Inode) -> tryfs::Result<String> {
    let mut blocks = 0;
    let mut it = Item::new();
    let mut k = tryfs::Key::extent(Word::new(node.ino), -Word::ONE);
    while fs.seek(&k, true, &mut it)? && it.key.ino().to_i64() == node.ino && it.key.kind().to_i64() == K_EXTENT {
        blocks += it.value[EX_LEN as usize].to_i64();
        k = it.key;
    }
    let name = match name {
        Some(n) => format!("\"name\": {:?}, ", n),
        None => String::new(),
    };
    Ok(format!(
        "{{{name}\"ino\": {}, \"type\": {}, \"mode\": {}, \"uid\": {}, \"gid\": {}, \"links\": {}, \"size\": {}, \"blocks\": {}, \"parent\": {}, \"atime\": {}, \"mtime\": {}, \"ctime\": {}, \"btime\": {}}}",
        node.ino,
        node.typ,
        node.mode,
        node.uid,
        node.gid,
        node.links,
        node.size,
        blocks,
        node.parent,
        time_json(node.atime),
        time_json(node.mtime),
        time_json(node.ctime),
        time_json(node.btime),
    ))
}

/// The boot record's blocks: (first, count), if there is one.
fn boot_record(fs: &Disk) -> Option<(i64, i64)> {
    fs.boot.map(|b| (b.first, b.count))
}

/// No boot record: its blocks are free again.
fn noboot(fs: &mut Disk) {
    if let Some((first, n)) = boot_record(fs) {
        for b in first..first + n {
            fs.release(b);
        }
    }
    fs.boot = None;
}

/// Put `image`'s trytes in the first run of free blocks long enough, and
/// make the boot record name them.
fn boot(fs: &mut Disk, image: &[i64], page: i64, entry: i64) -> tryfs::Result<()> {
    noboot(fs);
    let n = (image.len() as i64 + PAGE - 1) / PAGE;
    let mut first = FS_SUPERS;
    let mut run = 0;
    let mut b = FS_SUPERS;
    while run < n && b < fs.blocks {
        if fs.in_use(b) {
            run = 0;
            first = b + 1;
        } else {
            run += 1;
        }
        b += 1;
    }
    if run < n {
        return Err(tryfs::consts::E_NOSPC);
    }
    for (k, chunk) in image.chunks(PAGE as usize).enumerate() {
        let b = first + k as i64;
        if !fs.alloc_at(b) {
            return Err(tryfs::consts::E_NOSPC); // the run is free, but filling it would take the reserve
        }
        let s = fs.store.zero(trynum::Word::new(b))?;
        fs.store.set_trytes(s, chunk);
    }
    fs.boot = Some(Boot { first, count: n, page, entry });
    Ok(())
}

/// What one superblock holds, as JSON: its state and its commit.
fn super_json(found: Super) -> String {
    let (state, seq) = match found {
        Super::Missing => ("missing", None),
        Super::Damaged => ("damaged", None),
        Super::Newer => ("newer", None), // the mount refuses it, so info never says it
        Super::Good(seq) => ("good", Some(seq)),
        Super::TreeDamaged(seq) => ("tree damaged", Some(seq)),
    };
    let seq = seq.map_or(String::from("null"), |s| s.to_string());
    format!("{{\"state\": \"{state}\", \"seq\": {seq}}}")
}

fn list(blocks: impl Iterator<Item = i64>) -> String {
    blocks.map(|b| b.to_string()).collect::<Vec<_>>().join(", ")
}

/// The superblocks, and the blocks: "free" those the mounted tree and
/// boot record leave, held ones included, since the next commit frees
/// them; "held" those the older superblock alone still needs; and
/// "reserve", how many free blocks only a change that frees space may
/// take (`Fs::reserve`).
fn info(fs: &mut Disk) -> tryfs::Result<String> {
    let supers: Vec<String> = fs.supers.iter().map(|&s| super_json(s)).collect();
    let free = list((FS_SUPERS..fs.blocks).filter(|&b| !fs.in_use(b) || fs.is_held(b)));
    let held = list((FS_SUPERS..fs.blocks).filter(|&b| fs.is_held(b)));
    let boot = match boot_record(fs) {
        Some((first, n)) => format!("[{first}, {n}]"),
        None => String::from("null"),
    };
    let reserve = fs.reserve();
    Ok(format!(
        "{{\"blocks\": {}, \"disk_blocks\": {}, \"supers\": [{}], \"super\": {}, \"free\": [{free}], \"held\": [{held}], \"reserve\": {reserve}, \"inodes\": {}, \"next_ino\": {}, \"root\": {}, \"seq\": {}, \"boot\": {boot}}}",
        fs.blocks,
        fs.store.len(),
        supers.join(", "),
        fs.super_used,
        fs.inodes,
        fs.next_ino,
        fs.root,
        fs.seq,
    ))
}

fn number(s: &str) -> Result<i64, String> {
    s.parse().map_err(|_| format!("not a number: {s}"))
}

/// Run one command on a mounted filesystem: what to print.
fn command(fs: &mut Disk, args: &[&str]) -> Result<String, String> {
    let fail = |e: tryfs::Error| error_name(e);
    let arg = |i: usize| args.get(i).copied().ok_or_else(|| format!("{}: too few arguments", args[0]));
    let out = match args[0] {
        "mkdir" => {
            let (dir, name) = parent(fs, arg(1)?).map_err(fail)?;
            fs.create(dir, &name, T_DIR, MODE_DIR).map_err(fail)?;
            String::new()
        }
        "put" => {
            let trytes = read_trytes(arg(2)?)?;
            put(fs, arg(1)?, &trytes).map_err(fail)?;
            String::new()
        }
        "get" => {
            let trytes = get(fs, arg(1)?).map_err(fail)?;
            write_trytes(arg(2)?, &trytes)?;
            String::new()
        }
        "rm" => {
            let (dir, name) = parent(fs, arg(1)?).map_err(fail)?;
            fs.unlink(dir, &name).map_err(fail)?;
            String::new()
        }
        "rmdir" => {
            let (dir, name) = parent(fs, arg(1)?).map_err(fail)?;
            fs.rmdir(dir, &name).map_err(fail)?;
            String::new()
        }
        "mv" => {
            let (fdir, from) = parent(fs, arg(1)?).map_err(fail)?;
            let (tdir, to) = parent(fs, arg(2)?).map_err(fail)?;
            fs.rename(fdir, &from, tdir, &to).map_err(fail)?;
            String::new()
        }
        "chmod" | "chown" | "utimes" => {
            let ino = fs.resolve(ROOT_INO, &cps(arg(1)?).map_err(fail)?).map_err(fail)?;
            let mut node = fs.iget(ino).map_err(fail)?;
            match args[0] {
                "chmod" => node.mode = number(arg(2)?)?,
                "chown" => {
                    node.uid = number(arg(2)?)?;
                    node.gid = number(arg(3)?)?;
                }
                _ => {
                    node.atime = Time { secs: number(arg(2)?)?, nanos: 0 };
                    node.mtime = Time { secs: number(arg(3)?)?, nanos: 0 };
                }
            }
            node.ctime = fs.now;
            fs.iput(&node).map_err(fail)?;
            String::new()
        }
        "ls" => {
            let dir = fs.resolve(ROOT_INO, &cps(arg(1)?).map_err(fail)?).map_err(fail)?;
            if !fs.iget(dir).map_err(fail)?.is_dir() {
                return Err(fail(tryfs::consts::E_NOTDIR));
            }
            let mut lines = String::new();
            let mut it = Item::new();
            let mut after = None;
            while fs.next_entry(dir, after.as_ref(), &mut it).map_err(fail)? {
                let mut name = [Tryte::ZERO; NAME_LEN];
                let n = it.key.name(&mut name);
                let key = it.key;
                let node = fs.iget(it.value[DE_INO as usize].to_i64()).map_err(fail)?;
                lines += &inode_json(fs, Some(&text(&name[..n])), &node).map_err(fail)?;
                lines.push('\n');
                after = Some(key);
            }
            lines
        }
        "stat" | "istat" => {
            let ino = match args[0] {
                "stat" => fs.resolve(ROOT_INO, &cps(arg(1)?).map_err(fail)?).map_err(fail)?,
                _ => number(arg(1)?)?,
            };
            let node = fs.iget(ino).map_err(fail)?;
            let json = inode_json(fs, None, &node).map_err(fail)?;
            let mut data = Vec::new();
            // An inline file has no data blocks, not one hole.
            let inline = fs.get(&tryfs::Key::inline(Word::new(ino)), &mut Item::new()).map_err(fail)?;
            let files = if node.is_dir() || inline { 0 } else { (node.size + PAGE - 1) / PAGE };
            for fb in 0..files {
                data.push(fs.bmap(ino, fb).map_err(fail)?.to_string());
            }
            format!("{}, \"data\": [{}]}}\n", &json[..json.len() - 1], data.join(", "))
        }
        "info" => info(fs).map_err(fail)? + "\n",
        "check" => {
            let bad = check::check(fs);
            if !bad.is_empty() {
                return Err(bad.join("\n"));
            }
            String::new()
        }
        "boot" => {
            let image = read_trytes(arg(1)?)?;
            boot(fs, &image, number(arg(2)?)?, number(arg(3)?)?).map_err(fail)?;
            String::new()
        }
        "noboot" => {
            noboot(fs);
            String::new()
        }
        other => return Err(format!("no command {other}")),
    };
    Ok(out)
}

fn run(args: &[String]) -> Result<(), String> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args.as_slice() {
        ["new", image, blocks, rest @ ..] => {
            let blocks = number(blocks)?;
            let disk = match rest.first() {
                Some(n) => number(n)?,
                None => blocks,
            };
            if disk < blocks {
                return Err(String::from("the disk is smaller than the filesystem"));
            }
            let mut fs = Fs::new(MemStore::new(disk as usize));
            fs.now = now();
            fs.format(blocks).map_err(error_name)?;
            save(&fs, image)
        }
        ["batch", image] => {
            let mut fs = load(image)?;
            for line in io::stdin().lock().lines() {
                let line = line.map_err(|e| e.to_string())?;
                if line.is_empty() {
                    continue;
                }
                let fields: Vec<&str> = line.split('\t').collect();
                match command(&mut fs, &fields) {
                    Ok(out) => {
                        print!("{out}");
                        if fs.changed() {
                            fs.commit_both().map_err(error_name)?;
                        }
                    }
                    Err(e) => {
                        fs.abort();
                        return Err(format!("{line}: {e}"));
                    }
                }
            }
            save(&fs, image)
        }
        [cmd, image, rest @ ..] => {
            let mut fs = load(image)?;
            let mut all = vec![*cmd];
            all.extend_from_slice(rest);
            let out = command(&mut fs, &all)?;
            print!("{out}");
            if fs.changed() {
                fs.commit_both().map_err(error_name)?;
                save(&fs, image)?;
            }
            Ok(())
        }
        _ => Err(String::from("usage: tryfs COMMAND IMAGE ARGS... (see tools/rust/tryfs/src/main.rs)")),
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("tryfs: {e}");
            ExitCode::FAILURE
        }
    }
}
