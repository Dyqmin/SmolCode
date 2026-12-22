//! Every language's registry is a copy of one empty registry, sharing its compiled regexes: a language must colour
//! exactly as with a registry of its own, whatever was compiled for other languages first.
use super::*;

/// Text touching what many languages have: comments, strings, numbers, keywords, tags, embedded code (only the
/// `core` languages, which every limited host embeds too), templates, regexes.
const SINK: &str = r#"// line comment
# hash comment
/* block comment */ <!-- html comment --> -- sql comment ; lisp comment
"double string" 'single' `template ${x + 1} done` """triple"""
let x = 42; const y = 3.14e10; var z = 0xFF; fn main() -> i32 { return x; }
def f(a, b=2): return a + b
class Foo<T> extends Bar implements Baz { private int x = 0; public static void main(String[] args) {} }
@decorator
func swift(_ value: Int) async throws -> String { guard value > 0 else { return "" }; return "\(value)" }
<div class="a" id='b' onclick="go()"><script>let a = 1; console.log(`x`);</script><style>.a { color: red; margin: 0 }</style></div>
<template><p v-if="ok">{{ message }}</p></template>
SELECT id, name FROM users WHERE id = 1 AND name LIKE '%a%' ORDER BY id;
{"key": [1, true, null, {"nested": "value"}]}
key: value
list:
  - item: 1
## Heading *emphasis* **strong** [link](http://example.com)
```js
const a = `x`; function f() { return /re[a-z]+/g.test(a); }
```
```python
import os
print(f"{os.getcwd()}")
```
```css
.a > .b:hover { color: #fff; }
```
```ts
type T = { a: number }; export const t: T = { a: 1 };
```
$var = "interp ${x}"; echo "$HOME" | grep -E 'a|b' && exit 1
#include <stdio.h>
int main(void) { printf("%d\n", 1); return 0; }
<?php echo $x; ?> {{ mustache }} {% tag %} <%= erb %>
- [ ] task
> quote
| a | b |
|---|---|
| 1 | 2 |
"#;

/// A registry of the language's own, as before: nothing shared.
fn alone(index: usize) -> Registry {
    let mut registry = Registry::default();
    registry.add_theme_from_bytes(roles::theme_json().as_bytes()).unwrap();
    let entry = &GRAMMARS[index];
    for name in std::iter::once(entry.name).chain(entry.dependencies.iter().copied()) {
        let grammar = GRAMMARS.iter().find(|g| g.name == name).unwrap();
        registry.add_grammar_from_bytes(&zstd::decode_all(grammar.json).unwrap()).unwrap();
    }
    registry.link_grammars();
    registry
}

/// This repository's own files of a language, for real text to compare on.
fn samples(index: usize) -> Vec<String> {
    let extension = match GRAMMARS[index].name {
        "swift" => "swift", "rust" => "rs", "markdown" => "md", "json" => "json", "shellscript" => "sh",
        "python" => "py", "yaml" => "yml", "toml" => "toml", "html" => "html", "css" => "css", "javascript" => "js",
        _ => return vec![],
    };
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let mut found = Vec::new();
    let mut todo = vec![root.join("Packages/SmolCodeKit/Sources"), root.join("docs"), root.join("scripts"),
                        root.join("Packages/SmolCodeKit/Rust/GialloFFI/src")];
    while let Some(dir) = todo.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else { continue };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() { todo.push(path); continue }
            if found.len() < 6 && path.extension().is_some_and(|e| e == extension)
                && let Ok(text) = std::fs::read_to_string(&path) && text.len() < 60_000 {
                found.push(text);
            }
        }
    }
    found
}

/// The texts a language is compared on.
fn texts(index: usize) -> Vec<String> {
    std::iter::once(SINK.to_string()).chain(samples(index)).collect()
}

fn coloured(registry: &Registry, index: usize, text: &str) -> Option<Vec<(u32, u32, u8)>> {
    spans(registry, index, text).map(|s| s.iter().map(|g| (g.location, g.length, g.role)).collect())
}

#[test]
fn every_language_colours_as_with_a_registry_of_its_own() {
    // Every language highlighted first, so the shared regexes are all compiled, some for other languages.
    let shared: Vec<Registry> = (0..GRAMMARS.len()).map(|i| own_registry(i).expect("registry")).collect();
    for (index, registry) in shared.iter().enumerate() {
        for text in texts(index) { let _ = coloured(registry, index, &text); }
    }
    let mut differ = Vec::new();
    for index in (0..GRAMMARS.len()).rev() {
        let alone = alone(index);
        if texts(index).iter().any(|text| coloured(&alone, index, text) != coloured(&shared[index], index, text)) {
            differ.push(GRAMMARS[index].name);
        }
    }
    assert!(differ.is_empty(), "coloured differently with the shared regexes: {differ:?}");
}

/// Text on which Stylus's `declaration` rule began inside itself without end (build.rs, `without_endless_declaration`),
/// also through a language that embeds Stylus. If the fix is lost, this never finishes.
#[test]
fn stylus_finishes_on_any_text() {
    for language in ["stylus", "vue-vine"] {
        let index = index_of(language).unwrap();
        let registry = own_registry(index).unwrap();
        for text in ["a {b;c}\n", "{\"\n", "a;1\n", "a{-x\n", "{+\n", "data:image/png;base64,AAAA\n", "`  ;1(echo \n"] {
            assert!(coloured(&registry, index, text).is_some(), "{language}: {text:?}");
        }
    }
}
