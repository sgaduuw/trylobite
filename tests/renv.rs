//! renv: a test of the environment from inside a program (trystd::env
//! and the kernel's environ): each check prints a line saying what it
//! found, which tests/test_env.py compares with what it should be.
#![no_std]

use trystd::prelude::*;
use trystd::process::Command;
use trystd::sys;

trystd::main!(run);

/// `label`, then the var's result as `{:?}` printed it before VarError's
/// Debug became test-only (#221): Ok("value") or Err(NotPresent).
fn var_line(label: &str, r: Result<String, env::VarError>) {
    let mut line = Line::new();
    line.str(label).str(" ");
    match r {
        Ok(v) => line.str("Ok(\"").str(&v.escape_debug().collect::<String>()).str("\")"),
        Err(env::VarError::NotPresent) => line.str("Err(NotPresent)"),
        Err(env::VarError::NotUnicode(_)) => line.str("Err(NotUnicode)"),
    };
    line.print().ok();
}

fn run() -> io::Result<()> {
    var_line("start", env::var("GREETING"));
    env::set_var("A", "one")?;
    env::set_var("B", "two")?;
    env::set_var("A", "uno")?;
    env::remove_var("GREETING")?;
    println!("vars {:?}", env::vars().collect::<Vec<_>>());
    var_line("missing", env::var("GREETING"));
    // A child gets the environment as it is now, and one Command adds.
    let out = Command::new("printenv").env("C", "three").env_remove("B").output()?;
    println!("child {:?}", String::from_utf8_lossy(&out.stdout));
    var_line("after", env::var("C"));
    for bad in ["", "x=y"] {
        println!("name {bad:?} {}", env::set_var(bad, "v").unwrap_err());
    }
    // A block past ENV_MAX does not take, and the old one stays.
    let big = vec![b'x'; sys::ENV_MAX as usize];
    println!("big {}", env::set_var("BIG", &big).unwrap_err());
    var_line("kept", env::var("A"));
    // The kernel checks the block it is given.
    println!("fault {}", sys::call(sys::SYS_ENVIRON, &[-1]) == sys::E_FAULT);
    let unended = vec![b'y'; sys::ENV_MAX as usize + 9];
    println!("unended {}", sys::call(sys::SYS_ENVIRON, &[unended.as_ptr() as i32]) == sys::E_2BIG);
    let out = Command::new("printenv").output()?;
    println!("still {:?}", String::from_utf8_lossy(&out.stdout));
    Ok(())
}
