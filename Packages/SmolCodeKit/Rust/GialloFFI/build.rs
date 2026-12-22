//! Prepares the grammars the library embeds (ADR 0111). Only grammars whose licence `grammar-policy.json`
//! allows ship. Each is stored zstd-compressed, with the grammars it embeds, so the library loads a language's
//! grammars only when that language is first highlighted (memory grows with the languages in use, not with
//! the 200+ available). Needs `vendor/tm-grammars` (the npm package plus `grammars.json`, its metadata);
//! scripts/build-giallo fetches it.
use giallo::Registry;
use serde::Deserialize;
use std::collections::{BTreeSet, HashMap};
use std::fmt::Write;
use std::path::Path;

#[path = "src/roles.rs"]
#[allow(dead_code)]
mod roles;

#[derive(Deserialize)]
struct Policy {
    allowed: Vec<String>,
    overrides: HashMap<String, Override>,
    /// Hosts that load only the `core` languages they embed.
    limited_hosts: Vec<String>,
    core: Vec<String>,
}

#[derive(Deserialize)]
struct Override {
    license: String,
}

#[derive(Deserialize)]
struct Grammar {
    name: String,
    #[serde(default)]
    aliases: Option<Vec<String>>,
    license: Option<String>,
    /// Grammars this one includes.
    #[serde(default)]
    embedded: Option<Vec<String>>,
    /// For injection grammars: the grammars they're embedded in.
    #[serde(default, rename = "embeddedIn")]
    embedded_in: Option<Vec<String>>,
}

/// Stylus's `declaration` can begin on no text at all right after a `;` or `{`, and includes itself through `$self`.
/// Where nothing else matches there (`a {b;c}`), it begins again inside itself without end, using gigabytes: VS Code's
/// tokenizer stops a rule that does that, giallo 0.6.0's doesn't. `(?!\G)` keeps it from beginning where it just began.
fn without_endless_declaration(json: Vec<u8>) -> Vec<u8> {
    let mut grammar: serde_json::Value = serde_json::from_slice(&json).unwrap();
    let begin = &mut grammar["repository"]["declaration"]["begin"];
    assert_eq!(begin.as_str(), Some(r"((?<=^)[^\n\S]+)|((?<=;)[^\n\S]*)|((?<=\{)[^\n\S]*)"),
        "Stylus's `declaration` rule changed: check whether it still needs this fix");
    *begin = r"((?<=^)[^\n\S]+)|((?!\G)(?<=;)[^\n\S]*)|((?!\G)(?<=\{)[^\n\S]*)".into();
    serde_json::to_vec(&grammar).unwrap()
}

fn main() {
    let vendor = Path::new("vendor/tm-grammars");
    for path in ["grammar-policy.json", "src/roles.rs", "vendor/tm-grammars/grammars.json"] {
        println!("cargo:rerun-if-changed={path}");
    }
    let metadata = std::fs::read_to_string(vendor.join("grammars.json"))
        .expect("vendor/tm-grammars/grammars.json is missing: run scripts/build-giallo");
    let policy: Policy = serde_json::from_str(&std::fs::read_to_string("grammar-policy.json").unwrap()).unwrap();
    let grammars: Vec<Grammar> = serde_json::from_str(&metadata).unwrap();

    let shipped: HashMap<&str, &Grammar> = grammars.iter()
        .filter(|g| {
            let license = policy.overrides.get(&g.name).map(|o| &o.license).or(g.license.as_ref());
            license.is_some_and(|l| policy.allowed.contains(l))
        })
        .map(|g| (g.name.as_str(), g))
        .collect();

    // What each grammar needs loaded with it: what it embeds, and injections embedded in it, transitively.
    let mut injected_into: HashMap<&str, Vec<&str>> = HashMap::new();
    for g in shipped.values() {
        for host in g.embedded_in.iter().flatten() {
            injected_into.entry(host.as_str()).or_default().push(g.name.as_str());
        }
    }
    let dependencies = |root: &str| -> BTreeSet<&str> {
        let mut seen = BTreeSet::new();
        let mut todo = vec![root];
        while let Some(name) = todo.pop() {
            let Some(g) = shipped.get(name) else { continue };
            if !seen.insert(g.name.as_str()) { continue }
            let limited = policy.limited_hosts.contains(&g.name);
            todo.extend(g.embedded.iter().flatten().filter(|e| !limited || policy.core.contains(e)).map(String::as_str));
            todo.extend(injected_into.get(name).into_iter().flatten().copied());
        }
        seen.remove(root);
        seen
    };

    let out = std::env::var("OUT_DIR").unwrap();
    let out = Path::new(&out);
    std::fs::create_dir_all(out.join("grammars")).unwrap();
    let mut names: Vec<&str> = shipped.keys().copied().collect();
    names.sort();

    // Every grammar must load; checked here so a bad grammar fails the build, not a highlight.
    let mut check = Registry::default();
    let mut table = String::from("pub static GRAMMARS: &[GrammarEntry] = &[\n");
    for name in &names {
        let json = std::fs::read(vendor.join("package/grammars").join(format!("{name}.json"))).unwrap();
        let json = if *name == "stylus" { without_endless_declaration(json) } else { json };
        check.add_grammar_from_bytes(&json).unwrap_or_else(|e| panic!("grammar {name}: {e}"));
        std::fs::write(out.join(format!("grammars/{name}.zst")), zstd::encode_all(json.as_slice(), 19).unwrap()).unwrap();
        let deps: Vec<String> = dependencies(name).iter().map(|d| format!("{d:?}")).collect();
        writeln!(table, "    GrammarEntry {{ name: {name:?}, json: include_bytes!(concat!(env!(\"OUT_DIR\"), \"/grammars/{name}.zst\")), \
            dependencies: &[{}] }},", deps.join(", ")).unwrap();
    }
    table.push_str("];\n\npub static ALIASES: &[(&str, &str)] = &[\n");
    for name in &names {
        for alias in shipped[name].aliases.iter().flatten() {
            writeln!(table, "    ({:?}, {name:?}),", alias.to_lowercase()).unwrap();
        }
    }
    table.push_str("];\n");
    check.link_grammars();
    std::fs::write(out.join("grammars.rs"), table).unwrap();
}
