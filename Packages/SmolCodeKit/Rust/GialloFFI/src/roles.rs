//! The role theme: a TextMate theme whose colours stand for SmolCode's syntax roles, not colours. Role `i`
//! is painted `#0000XX` with XX = i; the app maps role names to its own (system) colours. Names match the
//! prefixes `SyntaxPalette` already uses for tree-sitter captures.

pub const ROLES: &[(&str, &[&str])] = &[
    ("", &[]), // 0: no role, the theme's default foreground
    ("comment", &["comment", "punctuation.definition.comment"]),
    ("string", &["string", "punctuation.definition.string"]),
    ("string.special", &["string.regexp"]),
    ("number", &["constant.numeric"]),
    ("constant.builtin", &["constant.language"]),
    ("constant", &["constant.other", "variable.other.constant", "variable.other.enummember", "support.constant"]),
    ("keyword", &["keyword", "storage", "storage.type", "storage.modifier", "keyword.operator.new",
                  "keyword.operator.expression", "keyword.operator.word"]),
    ("operator", &["keyword.operator"]),
    ("type", &["entity.name.type", "entity.name.class", "support.type", "support.class",
               "entity.other.inherited-class", "entity.name.namespace"]),
    ("function", &["entity.name.function", "support.function", "meta.function-call.generic"]),
    ("attribute", &["entity.other.attribute-name", "meta.decorator", "storage.modifier.attribute",
                    "punctuation.decorator"]),
    ("tag", &["entity.name.tag"]),
    ("property", &["variable.other.property", "variable.other.object.property", "support.variable.property",
                   "meta.object-literal.key", "support.type.property-name"]),
    ("variable.builtin", &["variable.language"]),
    ("escape", &["constant.character.escape"]),
    ("markup.heading", &["markup.heading", "entity.name.section"]),
];

pub const THEME_NAME: &str = "smolcode-roles";

/// The theme as VS Code theme JSON, for `Registry::add_theme_from_bytes`.
pub fn theme_json() -> String {
    let rules: Vec<String> = ROLES.iter().enumerate().skip(1).map(|(i, (_, scopes))| {
        let scopes: Vec<String> = scopes.iter().map(|s| format!("\"{s}\"")).collect();
        format!(r##"{{"scope":[{}],"settings":{{"foreground":"#0000{:02X}"}}}}"##, scopes.join(","), i)
    }).collect();
    format!(r##"{{"name":"{THEME_NAME}","type":"dark","colors":{{"editor.foreground":"#000000","editor.background":"#FFFFFF"}},"tokenColors":[{}]}}"##,
            rules.join(","))
}

/// The role for a colour from the role theme (`#0000XX`), 0 when it isn't one.
pub fn role_for_hex(hex: &str) -> u8 {
    let Some(rest) = hex.strip_prefix("#0000") else { return 0 };
    if rest.len() != 2 { return 0 }
    match u8::from_str_radix(rest, 16) {
        Ok(i) if (i as usize) < ROLES.len() => i,
        _ => 0,
    }
}
