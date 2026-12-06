//! `rust-subset FILE...`: prints `FILE<TAB>LINE<TAB>RULE` for each feature
//! outside the Rust subset, sorted by file, line, rule. Exit 0 when every
//! file parsed, 2 on the first file that cannot be read or parsed.

mod rules;

use std::process::ExitCode;

fn main() -> ExitCode {
    // Sorted so the output order does not depend on how the caller
    // listed the files (a shell glob, `git ls-files`, find).
    let mut files: Vec<String> = std::env::args().skip(1).collect();
    files.sort();
    for file in &files {
        let source = match std::fs::read_to_string(file) {
            Ok(source) => source,
            Err(why) => return fail(file, &why.to_string()),
        };
        match rules::check(&source) {
            Ok(violations) => {
                for v in violations {
                    println!("{file}\t{}\t{}", v.line, v.rule);
                }
            }
            Err(why) => return fail(file, &why),
        }
    }
    ExitCode::SUCCESS
}

fn fail(file: &str, why: &str) -> ExitCode {
    eprintln!("rust-subset: {file}: {why}");
    ExitCode::from(2)
}
