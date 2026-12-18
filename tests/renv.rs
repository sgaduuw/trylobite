//! renv: a test of the environment from inside a program (trystd::env
//! and the kernel's environ): each check prints a line saying what it
//! found, which tests/test_env.py compares with what it should be.
#![no_std]

use trynum::Word;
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

/// `s` in double quotes, escaped as `{:?}` escaped it, except a single quote,
/// which none of these strings has.
fn quote(out: &mut String, s: &str) {
    out.push('"');
    out.extend(s.escape_debug());
    out.push('"');
}

/// `label`, a space, then `out`, as one write: these lines can pass the
/// 511 bytes a Line holds.
fn whole(label: &str, out: &str) {
    let line = [label, " ", out, "\n"].concat();
    let _ = io::stdout().write_all(line.as_bytes());
}

/// What a program wrote, quoted as `{:?}` quoted it.
fn quoted_output(stdout: &[u8]) -> String {
    let mut out = String::new();
    quote(&mut out, &String::from_utf8_lossy(stdout));
    out
}

fn run() -> io::Result<()> {
    var_line("start", env::var("GREETING"));
    env::set_var("A", "one")?;
    env::set_var("B", "two")?;
    env::set_var("A", "uno")?;
    env::remove_var("GREETING")?;
    // As `{:?}` wrote the list: [("NAME", "value"), ...].
    let mut vars = String::from("[");
    for (k, (name, value)) in env::vars().enumerate() {
        if k > 0 {
            vars.push_str(", ");
        }
        vars.push('(');
        quote(&mut vars, &name);
        vars.push_str(", ");
        quote(&mut vars, &value);
        vars.push(')');
    }
    vars.push(']');
    whole("vars", &vars);
    var_line("missing", env::var("GREETING"));
    // A child gets the environment as it is now, and one Command adds.
    let out = Command::new("printenv").env("C", "three").env_remove("B").output()?;
    whole("child", &quoted_output(&out.stdout));
    var_line("after", env::var("C"));
    for bad in ["", "x=y"] {
        let mut name = String::new();
        quote(&mut name, bad);
        Line::new().str("name ").str(&name).str(" ").error(&env::set_var(bad, "v").unwrap_err()).print().ok();
    }
    // A block past ENV_MAX does not take, and the old one stays.
    let big = vec![b'x'; sys::index::ENV_MAX];
    Line::new().str("big ").error(&env::set_var("BIG", &big).unwrap_err()).print().ok();
    var_line("kept", env::var("A"));
    // The kernel checks the block it is given.
    let fault = sys::call_w(sys::word::SYS_ENVIRON, &[Word::new(-1)]) == sys::word::E_FAULT;
    sayln!("fault ", if fault { "true" } else { "false" });
    let unended = vec![b'y'; sys::index::ENV_MAX + 9];
    let unended = sys::call_w(sys::word::SYS_ENVIRON, &[sys::len_w(unended.as_ptr() as usize)]) == sys::word::E_2BIG;
    sayln!("unended ", if unended { "true" } else { "false" });
    let out = Command::new("printenv").output()?;
    whole("still", &quoted_output(&out.stdout));
    Ok(())
}
