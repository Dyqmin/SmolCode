// C interface to giallo (TextMate highlighting) for SmolCode's Highlighting module.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// One highlighted range, in UTF-16 code units of the text passed in.
typedef struct {
    uint32_t location;
    uint32_t length;
    /// Index into the role names (giallo_role_name); never 0.
    uint8_t role;
} GialloSpan;

typedef struct {
    GialloSpan *spans;
    size_t count;
} GialloSpans;

typedef enum {
    GialloStatusOK = 0,
    GialloStatusUnknownLanguage = 1,
    GialloStatusInvalidInput = 2,
    GialloStatusFailed = 3,
} GialloStatus;

/// Loads the grammars (about 25 ms). Optional: the first call that needs them does it too.
void giallo_warm_up(void);
/// Whether `lang` (a grammar name or alias, e.g. "ts", "angular-html") is known.
bool giallo_has_language(const char *lang);
/// Highlights UTF-8 `text`. On GialloStatusOK, free `out` with giallo_spans_free.
GialloStatus giallo_highlight(const uint8_t *text, size_t length, const char *lang, GialloSpans *out);
void giallo_spans_free(GialloSpans spans);
/// The name for a role index ("keyword", "string", ...), or NULL. Static; don't free.
const char *giallo_role_name(uint8_t role);
