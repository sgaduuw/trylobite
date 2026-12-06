//! The checker's rules: a `syn` visit over one source file that reports each
//! feature outside trylobite's Rust subset (docs/rust-subset.md), one
//! `Violation` per occurrence. The rule names are a stable interface: the
//! ratchet keys its baseline on them.
//!
//! Choices worth knowing:
//! - Macro invocations and `macro_rules!` bodies are not parsed. Their token
//!   streams are scanned for the binary integer and float type names and
//!   literals, because `vec![0u32; 4]` is as much a `u32` as a `let`.
//! - Binary integers are not counted where the ABI forces them: foreign
//!   items, `extern "C" fn` signatures and `#[repr(...)]` (attribute
//!   arguments are never scanned). A `macro_rules!` body gets the same:
//!   its token scan follows `extern ... fn` up to the body, and an
//!   `extern` block, and skips `#[...]`.
//! - An `unsafe extern` block is a declaration, not an unsafe operation, so
//!   `unsafe-no-safety` does not count it. Its callers still are counted.
//! - `#[cfg(feature = "std")]` items are exempt from `int-binary` only; the
//!   host build may use wider integers, but not floats or `dyn`.
//! - Items and blocks under `#[cfg(test)]` or `#[test]` are skipped.
//! - `core-fmt` counts a path through `core::fmt` (or `alloc::`, `std::`)
//!   and each path that starts with a name a `use` bound to it or to an
//!   item in it (`fmt::Result` after `use core::fmt;`), one set per file.

use proc_macro2::{Delimiter, Spacing, TokenStream, TokenTree};
use syn::visit::{self, Visit};
use syn::{
    Attribute, Expr, ExprAsync, ExprAwait, ExprClosure, ExprUnsafe, ForeignItem, ImplItem, Item,
    ItemForeignMod, ItemImpl, ItemUnion, ItemUse, Lit, Local, Macro, Meta, Path,
    PathSegment, Signature, TraitItem, Type, TypeBareFn, TypeTraitObject, UseName, UsePath,
    UseRename, UseTree,
};

pub struct Violation { pub line: usize, pub rule: &'static str }

const BINARY_INTS: &[&str] = &[
    "i8", "i16", "i32", "i64", "i128", "isize", "u16", "u32", "u64", "u128",
];
const FLOATS: &[&str] = &["f32", "f64"];
// trystd's print! family is here too: it reaches core::fmt through
// format_args! in trystd's macro_rules! bodies, which are never parsed.
const FMT_MACROS: &[&str] = &[
    "format", "format_args", "write", "writeln", "print", "println", "eprint", "eprintln",
];
const ASM_MACROS: &[&str] = &["asm", "global_asm", "naked_asm"];
const FMT_ROOTS: &[&str] = &["core", "alloc", "std"];
const ALLOWED_DERIVES: &[&str] = &[
    "Clone", "Copy", "PartialEq", "Eq", "PartialOrd", "Ord", "Debug", "Default", "Hash",
];
const ALLOC_OTHER: &[&str] = &[
    "BTreeMap", "BTreeSet", "VecDeque", "BinaryHeap", "LinkedList", "Rc", "Arc", "Cow", "HashMap",
    "HashSet",
];

/// How many lines above an `unsafe` the `SAFETY` comment may sit.
const SAFETY_REACH: usize = 3;

pub fn check(source: &str) -> Result<Vec<Violation>, String> {
    let file = syn::parse_file(source).map_err(|e| {
        let at = e.span().start();
        format!("line {}, column {}: {e}", at.line, at.column + 1)
    })?;
    let mut fmt = FmtNames::default();
    fmt.visit_file(&file);
    let mut v = Checker {
        out: Vec::new(),
        lines: source.lines().collect(),
        fmt,
        abi: 0,
        foreign: 0,
        std: 0,
    };
    v.visit_file(&file);
    v.out.sort_by_key(|x| (x.line, x.rule));
    Ok(v.out)
}

struct Checker<'s> {
    out: Vec<Violation>,
    lines: Vec<&'s str>,
    fmt: FmtNames,
    /// Depth of ABI-forced positions, where binary integers are allowed.
    abi: usize,
    /// Depth of foreign blocks, whose `unsafe fn` are declarations.
    foreign: usize,
    /// Depth of `#[cfg(feature = "std")]` items.
    std: usize,
}

/// The names a file's `use` items bind to `core::fmt` (or `alloc::fmt`,
/// `std::fmt`) and to items inside it. After `use core::fmt;` every
/// `fmt::Result` reaches the formatting machinery as surely as the `use`
/// does, so `core-fmt` counts paths that start with these names too.
/// One set per file rather than per module: the tree binds them only at
/// file level, and a name bound twice would not compile in one module.
#[derive(Default)]
struct FmtNames {
    /// Names for the module itself: `fmt`, or a rename of it.
    modules: Vec<String>,
    /// Names for items in it: `Formatter`, `Display`, or their renames.
    items: Vec<String>,
}

impl FmtNames {
    fn bind(&mut self, tree: &UseTree, prefix: &mut Vec<String>) {
        match tree {
            UseTree::Path(p) => {
                prefix.push(p.ident.to_string());
                self.bind(&p.tree, prefix);
                prefix.pop();
            }
            UseTree::Name(n) => self.add(prefix, &n.ident, &n.ident),
            UseTree::Rename(r) => self.add(prefix, &r.ident, &r.rename),
            UseTree::Glob(_) => {}
            UseTree::Group(g) => {
                for t in &g.items {
                    self.bind(t, prefix);
                }
            }
        }
    }

    /// Records `name`, the binding of `prefix::ident` (`self` meaning the
    /// prefix itself), if that path is `fmt` or inside it.
    fn add(&mut self, prefix: &[String], ident: &proc_macro2::Ident, name: &proc_macro2::Ident) {
        if name == "_" {
            return;
        }
        let mut target = prefix.to_vec();
        if ident != "self" {
            target.push(ident.to_string());
        }
        let in_fmt = target.len() >= 2
            && FMT_ROOTS.contains(&target[0].as_str())
            && target[1] == "fmt";
        if !in_fmt {
            return;
        }
        let list = if target.len() == 2 { &mut self.modules } else { &mut self.items };
        list.push(name.to_string());
    }

    /// Whether `path` reaches `fmt` through a bound name. A module name
    /// counts only with a segment after it: on its own, `fmt` is a value
    /// (a local or a parameter), never the module.
    fn reaches(&self, path: &Path) -> bool {
        let Some(first) = path.segments.first() else { return false };
        let first = first.ident.to_string();
        self.items.contains(&first) || (path.segments.len() > 1 && self.modules.contains(&first))
    }
}

impl<'ast> Visit<'ast> for FmtNames {
    // Test code is skipped here as in the checker, so a binding made in a
    // test module does not count paths outside it.
    fn visit_item(&mut self, i: &'ast Item) {
        if !is_test_only(item_attrs(i)) {
            visit::visit_item(self, i);
        }
    }
    fn visit_impl_item(&mut self, i: &'ast ImplItem) {
        if !is_test_only(impl_item_attrs(i)) {
            visit::visit_impl_item(self, i);
        }
    }
    fn visit_item_use(&mut self, i: &'ast ItemUse) {
        self.bind(&i.tree, &mut Vec::new());
    }
}

fn is_group(tree: &TokenTree, delimiter: Delimiter) -> bool {
    matches!(tree, TokenTree::Group(g) if g.delimiter() == delimiter)
}

/// Where a macro body's tokens stand relative to an `extern` item, so the
/// ABI-forced positions parsed code exempts (`extern "C" fn` signatures,
/// `extern` blocks) are exempt in a `macro_rules!` body too.
#[derive(Clone, Copy)]
enum MacroAbi {
    Code,
    /// After `extern`, and its ABI string if any.
    Extern,
    /// After `extern ... fn`, up to the body or the `;`.
    Signature,
}

impl MacroAbi {
    /// Whether binary integers in `tree` are the ABI's.
    fn forces(self, tree: &TokenTree) -> bool {
        match self {
            MacroAbi::Code => false,
            // `extern "C" { ... }`: a foreign block, all of it declarations.
            MacroAbi::Extern => is_group(tree, Delimiter::Brace),
            // The body that follows a signature is the code's own.
            MacroAbi::Signature => !is_group(tree, Delimiter::Brace),
        }
    }

    fn next(self, tree: &TokenTree) -> MacroAbi {
        match (self, tree) {
            (_, TokenTree::Ident(i)) if i == "extern" => MacroAbi::Extern,
            (MacroAbi::Extern, TokenTree::Literal(_)) => MacroAbi::Extern,
            (MacroAbi::Extern, TokenTree::Ident(i)) if i == "fn" => MacroAbi::Signature,
            (MacroAbi::Signature, TokenTree::Punct(p)) if p.as_char() == ';' => MacroAbi::Code,
            (MacroAbi::Signature, t) if !is_group(t, Delimiter::Brace) => MacroAbi::Signature,
            _ => MacroAbi::Code,
        }
    }
}

fn is_cfg(attr: &Attribute, arg: &str) -> bool {
    attr.path().is_ident("cfg")
        && matches!(&attr.meta, Meta::List(l) if l.tokens.to_string() == arg)
}

fn is_test_only(attrs: &[Attribute]) -> bool {
    attrs.iter().any(|a| a.path().is_ident("test") || is_cfg(a, "test"))
}

fn is_std_only(attrs: &[Attribute]) -> bool {
    attrs.iter().any(|a| is_cfg(a, "feature = \"std\""))
}

fn item_attrs(item: &Item) -> &[Attribute] {
    match item {
        Item::Const(i) => &i.attrs,
        Item::Enum(i) => &i.attrs,
        Item::ExternCrate(i) => &i.attrs,
        Item::Fn(i) => &i.attrs,
        Item::ForeignMod(i) => &i.attrs,
        Item::Impl(i) => &i.attrs,
        Item::Macro(i) => &i.attrs,
        Item::Mod(i) => &i.attrs,
        Item::Static(i) => &i.attrs,
        Item::Struct(i) => &i.attrs,
        Item::Trait(i) => &i.attrs,
        Item::TraitAlias(i) => &i.attrs,
        Item::Type(i) => &i.attrs,
        Item::Union(i) => &i.attrs,
        Item::Use(i) => &i.attrs,
        _ => &[],
    }
}

fn impl_item_attrs(item: &ImplItem) -> &[Attribute] {
    match item {
        ImplItem::Const(i) => &i.attrs,
        ImplItem::Fn(i) => &i.attrs,
        ImplItem::Type(i) => &i.attrs,
        ImplItem::Macro(i) => &i.attrs,
        _ => &[],
    }
}

fn trait_item_attrs(item: &TraitItem) -> &[Attribute] {
    match item {
        TraitItem::Const(i) => &i.attrs,
        TraitItem::Fn(i) => &i.attrs,
        TraitItem::Type(i) => &i.attrs,
        TraitItem::Macro(i) => &i.attrs,
        _ => &[],
    }
}

fn foreign_item_attrs(item: &ForeignItem) -> &[Attribute] {
    match item {
        ForeignItem::Fn(i) => &i.attrs,
        ForeignItem::Static(i) => &i.attrs,
        ForeignItem::Type(i) => &i.attrs,
        ForeignItem::Macro(i) => &i.attrs,
        _ => &[],
    }
}

fn expr_attrs(expr: &Expr) -> &[Attribute] {
    match expr {
        Expr::Block(e) => &e.attrs,
        Expr::Unsafe(e) => &e.attrs,
        Expr::Async(e) => &e.attrs,
        _ => &[],
    }
}

impl Checker<'_> {
    fn push(&mut self, span: proc_macro2::Span, rule: &'static str) {
        self.out.push(Violation { line: span.start().line, rule });
    }

    fn binary_int(&mut self, span: proc_macro2::Span) {
        if self.abi == 0 && self.std == 0 {
            self.push(span, "int-binary");
        }
    }

    /// Runs `f` on a node unless it is test code, with the std exemption
    /// active for its attributes.
    fn scoped<'a, T: ?Sized>(
        &mut self,
        attrs: &[Attribute],
        node: &'a T,
        f: impl FnOnce(&mut Self, &'a T),
    ) {
        if is_test_only(attrs) {
            return;
        }
        let std = usize::from(is_std_only(attrs));
        self.std += std;
        f(self, node);
        self.std -= std;
    }

    /// Like `scoped`, with binary integers allowed throughout.
    fn abi_forced<'a, T: ?Sized>(&mut self, node: &'a T, f: impl FnOnce(&mut Self, &'a T)) {
        self.abi += 1;
        f(self, node);
        self.abi -= 1;
    }

    fn ident(&mut self, ident: &proc_macro2::Ident) {
        let name = ident.to_string();
        if BINARY_INTS.contains(&name.as_str()) {
            self.binary_int(ident.span());
        } else if FLOATS.contains(&name.as_str()) {
            self.push(ident.span(), "float");
        }
    }

    fn literal(&mut self, lit: &Lit) {
        match lit {
            Lit::Float(_) => self.push(lit.span(), "float"),
            Lit::Int(i) if BINARY_INTS.contains(&i.suffix()) => self.binary_int(lit.span()),
            Lit::Int(i) if FLOATS.contains(&i.suffix()) => self.push(lit.span(), "float"),
            _ => {}
        }
    }

    fn tokens(&mut self, stream: TokenStream) {
        let mut after_dot = false;
        let mut joint_dot = false; // the previous tree was the first `.` of `..`
        let mut after_hash = false; // the previous tree was the `#` (or `#!`) of an attribute
        let mut abi = MacroAbi::Code;
        for tree in stream {
            let dot = matches!(&tree, TokenTree::Punct(p) if p.as_char() == '.');
            let next_joint = matches!(&tree, TokenTree::Punct(p) if dot && p.spacing() == Spacing::Joint);
            // An attribute's arguments are not scanned in parsed code
            // (visit_attribute), so not in a macro either: `#[repr(u32)]`.
            let attribute = after_hash && is_group(&tree, Delimiter::Bracket);
            let hash = matches!(&tree, TokenTree::Punct(p)
                if p.as_char() == '#' || (after_hash && p.as_char() == '!'));
            let forced = abi.forces(&tree);
            abi = abi.next(&tree);
            self.abi += usize::from(forced);
            match tree {
                _ if attribute => {}
                TokenTree::Ident(i) => self.ident(&i),
                // `x.0.1` lexes its tail as the float `0.1`; after a dot a
                // literal is a tuple index, not a float.
                TokenTree::Literal(_) if after_dot => {}
                TokenTree::Literal(l) => self.literal(&Lit::new(l)),
                TokenTree::Group(g) => self.tokens(g.stream()),
                TokenTree::Punct(_) => {}
            }
            self.abi -= usize::from(forced);
            // The second `.` of a range is not a field access.
            after_dot = dot && !joint_dot;
            joint_dot = next_joint;
            after_hash = hash;
        }
    }

    fn needs_safety(&mut self, span: proc_macro2::Span) {
        let line = span.start().line; // 1-based
        let first = line.saturating_sub(SAFETY_REACH + 1);
        let found = self.lines[first..line.min(self.lines.len())]
            .iter()
            .any(|l| l.contains("SAFETY"));
        if !found {
            self.push(span, "unsafe-no-safety");
        }
    }

    fn use_tree(&mut self, tree: &UseTree, prefix: &[String]) {
        match tree {
            UseTree::Path(UsePath { ident, tree, .. }) => {
                self.core_fmt_segment(ident, prefix);
                let mut next = prefix.to_vec();
                next.push(ident.to_string());
                self.use_tree(tree, &next);
            }
            UseTree::Name(n) => self.core_fmt_segment(&n.ident, prefix),
            UseTree::Rename(r) => self.core_fmt_segment(&r.ident, prefix),
            UseTree::Glob(_) => {}
            UseTree::Group(g) => {
                for t in &g.items {
                    self.use_tree(t, prefix);
                }
            }
        }
    }

    fn core_fmt_segment(&mut self, ident: &proc_macro2::Ident, prefix: &[String]) {
        if ident == "fmt" && prefix.len() == 1 && FMT_ROOTS.contains(&prefix[0].as_str()) {
            self.push(ident.span(), "core-fmt");
        }
    }
}

impl<'ast> Visit<'ast> for Checker<'_> {
    fn visit_item(&mut self, i: &'ast Item) {
        self.scoped(item_attrs(i), i, |s, i| visit::visit_item(s, i));
    }
    fn visit_impl_item(&mut self, i: &'ast ImplItem) {
        self.scoped(impl_item_attrs(i), i, |s, i| visit::visit_impl_item(s, i));
    }
    fn visit_trait_item(&mut self, i: &'ast TraitItem) {
        self.scoped(trait_item_attrs(i), i, |s, i| visit::visit_trait_item(s, i));
    }
    fn visit_foreign_item(&mut self, i: &'ast ForeignItem) {
        self.scoped(foreign_item_attrs(i), i, |s, i| visit::visit_foreign_item(s, i));
    }
    fn visit_local(&mut self, i: &'ast Local) {
        self.scoped(&i.attrs, i, |s, i| visit::visit_local(s, i));
    }

    fn visit_expr(&mut self, i: &'ast Expr) {
        self.scoped(expr_attrs(i), i, |s, i| visit::visit_expr(s, i));
    }

    fn visit_item_foreign_mod(&mut self, i: &'ast ItemForeignMod) {
        self.foreign += 1;
        self.abi_forced(i, |s, i| visit::visit_item_foreign_mod(s, i));
        self.foreign -= 1;
    }
    fn visit_type_bare_fn(&mut self, i: &'ast TypeBareFn) {
        if i.abi.is_some() {
            self.abi_forced(i, |s, i| visit::visit_type_bare_fn(s, i));
        } else {
            visit::visit_type_bare_fn(self, i);
        }
    }

    fn visit_signature(&mut self, i: &'ast Signature) {
        if let Some(a) = &i.asyncness {
            self.push(a.span, "async");
        }
        if let Some(u) = &i.unsafety
            && self.foreign == 0
        {
            self.needs_safety(u.span);
        }
        // Only the signature is ABI-forced, not the body that follows it.
        if i.abi.is_some() {
            self.abi_forced(i, |s, i| visit::visit_signature(s, i));
        } else {
            visit::visit_signature(self, i);
        }
    }
    fn visit_item_impl(&mut self, i: &'ast ItemImpl) {
        if let Some(u) = &i.unsafety {
            self.needs_safety(u.span);
        }
        visit::visit_item_impl(self, i);
    }
    fn visit_expr_unsafe(&mut self, i: &'ast ExprUnsafe) {
        self.needs_safety(i.unsafe_token.span);
        visit::visit_expr_unsafe(self, i);
    }

    fn visit_expr_async(&mut self, i: &'ast ExprAsync) {
        self.push(i.async_token.span, "async");
        visit::visit_expr_async(self, i);
    }
    fn visit_expr_closure(&mut self, i: &'ast ExprClosure) {
        if let Some(a) = &i.asyncness {
            self.push(a.span, "async");
        }
        visit::visit_expr_closure(self, i);
    }
    fn visit_expr_await(&mut self, i: &'ast ExprAwait) {
        self.push(i.await_token.span, "async");
        visit::visit_expr_await(self, i);
    }
    fn visit_item_union(&mut self, i: &'ast ItemUnion) {
        self.push(i.union_token.span, "union");
        visit::visit_item_union(self, i);
    }
    fn visit_const_param(&mut self, i: &'ast syn::ConstParam) {
        let is_usize = matches!(&i.ty, Type::Path(p) if p.path.is_ident("usize"));
        if !is_usize {
            self.push(i.ident.span(), "const-generic");
        }
        visit::visit_const_param(self, i);
    }
    fn visit_type_trait_object(&mut self, i: &'ast TypeTraitObject) {
        self.push(
            i.dyn_token.map_or_else(proc_macro2::Span::call_site, |d| d.span),
            "dyn-trait",
        );
        visit::visit_type_trait_object(self, i);
    }

    fn visit_path(&mut self, i: &'ast Path) {
        if let Some(first) = i.segments.first() {
            self.ident(&first.ident);
            let second = i.segments.iter().nth(1);
            if let Some(second) = second
                && FMT_ROOTS.contains(&first.ident.to_string().as_str())
                && second.ident == "fmt"
            {
                self.push(first.ident.span(), "core-fmt");
            } else if self.fmt.reaches(i) {
                self.push(first.ident.span(), "core-fmt");
            }
        }
        visit::visit_path(self, i);
    }
    fn visit_path_segment(&mut self, i: &'ast PathSegment) {
        if ALLOC_OTHER.contains(&i.ident.to_string().as_str()) {
            self.push(i.ident.span(), "alloc-other");
        }
        visit::visit_path_segment(self, i);
    }

    fn visit_item_use(&mut self, i: &'ast ItemUse) {
        self.use_tree(&i.tree, &[]);
        visit::visit_item_use(self, i);
    }
    fn visit_use_name(&mut self, i: &'ast UseName) {
        if ALLOC_OTHER.contains(&i.ident.to_string().as_str()) {
            self.push(i.ident.span(), "alloc-other");
        }
    }
    fn visit_use_rename(&mut self, i: &'ast UseRename) {
        if ALLOC_OTHER.contains(&i.ident.to_string().as_str()) {
            self.push(i.ident.span(), "alloc-other");
        }
    }

    fn visit_lit(&mut self, i: &'ast Lit) {
        self.literal(i);
    }

    fn visit_macro(&mut self, i: &'ast Macro) {
        if let Some(last) = i.path.segments.last() {
            let name = last.ident.to_string();
            if FMT_MACROS.contains(&name.as_str()) {
                self.push(last.ident.span(), "fmt-macro");
            } else if ASM_MACROS.contains(&name.as_str()) {
                self.push(last.ident.span(), "asm");
            }
        }
        visit::visit_macro(self, i);
        self.tokens(i.tokens.clone());
    }

    fn visit_attribute(&mut self, i: &'ast Attribute) {
        if i.path().is_ident("derive") {
            let derives = i.parse_args_with(
                syn::punctuated::Punctuated::<Path, syn::Token![,]>::parse_terminated,
            );
            for path in derives.iter().flatten() {
                let Some(last) = path.segments.last() else { continue };
                let name = last.ident.to_string();
                if name == "Debug" {
                    self.push(last.ident.span(), "derive-debug");
                }
                if !ALLOWED_DERIVES.contains(&name.as_str()) {
                    self.push(last.ident.span(), "derive-nonstd");
                }
            }
        }
        // Arguments of other attributes (`repr(u32)`) are deliberately not
        // scanned, and visit::visit_attribute would not reach them anyway.
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rules(src: &str) -> Vec<&'static str> {
        check(src).unwrap().into_iter().map(|v| v.rule).collect()
    }

    #[test] fn dyn_in_box_and_ref() { assert_eq!(rules("fn f(a: &dyn T, b: Box<dyn T>) {}"), ["dyn-trait", "dyn-trait"]); }
    #[test] fn binary_ints_as_type_cast_path_and_suffix() {
        assert_eq!(rules("fn f(x: u32) -> i64 { let y = x as u64; i64::MAX + 5u16 as i64 }"),
                   ["int-binary"; 6]);
    }
    #[test] fn u8_and_usize_are_fine() { assert!(rules("fn f(b: u8, i: usize) -> usize { i + b as usize }").is_empty()); }
    #[test] fn lookalike_identifiers_do_not_count() {
        assert!(rules(r#"fn f(u32_count: u8) { let f64s = "u64"; let _ = (u32_count, f64s); }"#).is_empty());
    }
    #[test] fn floats() { assert_eq!(rules("fn f() -> f64 { 1.5 }"), ["float", "float"]); }
    #[test] fn tokens_inside_macros() {
        assert_eq!(rules("fn f() { let v = vec![0u32; 4]; }"), ["int-binary"]);
        assert_eq!(rules("macro_rules! m { () => { 0i64 } }"), ["int-binary"]);
    }
    #[test] fn fmt() {
        assert_eq!(rules("use core::fmt::Write; fn f(s: &mut S) { let _ = write!(s, \"x\"); let _ = format!(\"y\"); }"),
                   ["core-fmt", "fmt-macro", "fmt-macro"]);
    }
    #[test] fn print_macros_are_fmt_macros() {
        // trystd's print! family expands to format_args! inside trystd's
        // macro_rules! bodies, which are never parsed for macro names.
        assert_eq!(rules("fn f() { print!(\"a\"); println!(\"{}\", 1); eprint!(\"b\"); trystd::eprintln!(); }"),
                   ["fmt-macro"; 4]);
    }
    #[test] fn derives() {
        assert_eq!(rules("#[derive(Clone, Debug, Serialize)] struct S;"), ["derive-debug", "derive-nonstd"]);
    }
    #[test] fn test_code_is_skipped() {
        assert!(rules("#[cfg(test)] mod tests { fn f(x: u32) {} } #[test] fn t() { let _: f64 = 1.0; }").is_empty());
    }
    #[test] fn abi_forced_ints_are_allowed() {
        assert!(rules("unsafe extern \"C\" { fn lw32(p: *const u8) -> i32; } #[repr(u32)] enum E { A } \
                       #[unsafe(no_mangle)] pub extern \"C\" fn main(argc: i32) -> i32 { 0 }").is_empty());
    }
    #[test] fn std_feature_items_skip_int_rule_only() {
        assert_eq!(rules("#[cfg(feature = \"std\")] fn f(x: u64) -> f64 { 0.0 }"), ["float", "float"]);
    }
    #[test] fn unsafe_needs_safety_comment() {
        assert_eq!(rules("fn f() { unsafe { g() } }"), ["unsafe-no-safety"]);
        assert!(rules("fn f() {\n    // SAFETY: g has no preconditions.\n    unsafe { g() }\n}").is_empty());
    }
    #[test] fn the_rest() {
        assert_eq!(rules("fn f<const N: u8>() {} async fn g() { h().await } union U { a: u8 } \
                          fn k(m: BTreeMap<u8, u8>) {} fn a() { core::arch::asm!(\"nop\") }"),
                   ["alloc-other", "asm", "async", "async", "const-generic", "union"]); // one line: sorted by rule
    }
    #[test] fn tuple_indexing_in_macros_is_not_a_float() {
        assert!(rules("fn f() { m!(x.0.1); let v = vec![t.1.0, 5]; }").is_empty());
    }
    #[test] fn float_after_range_in_macros_still_counts() { assert_eq!(rules("fn f() { m!(0.0..1.0); let v = vec![0..1.5]; m!(0..=2.5); }"), ["float"; 4]); }
    #[test] fn foreign_unsafe_fn_is_a_declaration() {
        assert!(rules("unsafe extern \"C\" { pub unsafe fn b(x: u32) -> u32; }").is_empty());
        assert_eq!(rules("unsafe extern \"C\" fn f() {}"), ["unsafe-no-safety"]);
    }
    #[test] fn macro_token_cases() {
        assert!(rules(r#"fn f() { m!(u32_count, "u64", f64s); }"#).is_empty());
        assert_eq!(rules("fn f() { m!(1.5); }"), ["float"]);
        assert_eq!(rules("fn f() { m!([3u64]); }"), ["int-binary"]);
    }
    #[test] fn parse_error_is_an_error() { assert!(check("fn (").is_err()); }
    #[test] fn parse_error_names_its_line() {
        let why = check("fn f() {}\n\nfn (").err().unwrap();
        assert!(why.starts_with("line 3, column 4:"), "{why}");
    }

    // Granny's reproductions from the final review.
    #[test] fn fmt_paths_after_a_use_are_core_fmt() {
        assert_eq!(rules("use core::fmt; struct S; impl fmt::Display for S { fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result { Ok(()) } }"),
                   ["core-fmt"; 4]);
    }
    #[test] fn fmt_bindings_by_group_rename_and_leaf() {
        assert_eq!(rules("use std::{fmt::{self as f, Formatter}}; fn g(x: &mut Formatter) -> f::Result { Ok(()) }"),
                   ["core-fmt"; 3]); // the use's `fmt`, then Formatter and f::Result
        // `as _` binds nothing; a local named `fmt` is a value, not the module.
        assert_eq!(rules("use core::fmt::Write as _; use core::fmt; fn g(fmt: u8) -> u8 { fmt }"),
                   ["core-fmt", "core-fmt"]);
    }
    #[test] fn fmt_bindings_in_test_code_do_not_leak() {
        assert!(rules("#[cfg(test)] mod tests { use core::fmt::Display; } fn g<T: Display>() {}").is_empty());
    }
    #[test] fn abi_forced_ints_inside_macro_rules_are_allowed() {
        assert!(rules("macro_rules! main { ($run:path) => { #[unsafe(no_mangle)] pub extern \"C\" fn main() -> i32 { 0 } } }").is_empty());
    }

    #[test] fn macro_abi_ints_stop_at_the_body() {
        // The signature's ints are the ABI's; the body's are the code's.
        assert_eq!(rules("macro_rules! m { () => { pub extern \"C\" fn f(a: i32) -> i64 { let b: u32 = 0; 0 } } }"),
                   ["int-binary"]);
        assert_eq!(rules("macro_rules! m { () => { #[repr(u32)] enum E { A } } }"), Vec::<&str>::new());
    }
}
