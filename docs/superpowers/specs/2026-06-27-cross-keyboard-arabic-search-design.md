# Cross-Keyboard Arabic Search Normalization — Design

**Issue:** [quran/quran-ios#841](https://github.com/quran/quran-ios/issues/841) — *"Searching for any Arabic word only works with Arabic keyboard. It should work with keyboards that have same letters with Arabic like Urdu Farsi Pashto and etc."*

**Date:** 2026-06-27
**Type:** Bug fix (labeled "Starter Task" upstream)
**Scope:** ~1 production file + tests. No DB or schema changes.

---

## 1. Problem

Quran text search only matches when the user types on an **Arabic** keyboard. Users on **Urdu / Farsi / Pashto** keyboards type letters that look identical but are *different Unicode codepoints*, so nothing matches.

| User types (foreign keyboard) | Quran DB stores (Arabic) | Today |
|---|---|---|
| ی Farsi Yeh `U+06CC` | ي Arabic Yeh `U+064A` (or ى `U+0649`) | ❌ no match |
| ک Keheh `U+06A9` | ك Arabic Kaf `U+0643` | ❌ no match |
| ھ Heh Doachashmee `U+06BE` | ه Arabic Heh `U+0647` | ❌ no match |

### Root cause (verified in code)

The search pipeline funnels through `Domain/QuranTextKit/Sources/Search/Searchers/SearchTerm.swift`:

- `SearchTerm.init` → `removeInvalidSearchCharacters()` builds `persistenceQuery` (line 61).
- **Search** path (`PersistenceSearcher.swift:23`) → `persistenceQueryReplacingArabicSimilarityCharactersWithUnderscore()` → SQL `LIKE`.
- **Autocomplete** path (`PersistenceSearcher.swift:17`) → `term.persistenceQuery` → SQLite FTS `MATCH`.

The existing equivalence machinery (`arabicSimilarityReplacements`, `arabicSimilarityRegex`, lines 17–50) contains **only Arabic-script codepoints**. Foreign-keyboard letters are not marks/punctuation, so they survive `removeInvalidSearchCharacters()` untouched, are absent from the similarity table, and therefore never match the Arabic text.

Unicode normalization cannot fix this automatically — these are semantically distinct codepoints, not compatibility variants. Verified empirically: NFC/NFD/NFKC/NFKD all leave `U+06CC`, `U+06A9`, `U+06BE` unchanged. The codebase already applies `decomposedStringWithCompatibilityMapping` (NFKD) at `SearchTerm.swift:99,124`; that is *why* the bug persists. An explicit mapping is unavoidable.

---

## 2. Approach

Implement the **missing half of the standard Lucene Arabic+Persian normalization pipeline**.

Apache Lucene's `PersianAnalyzer` chains `ArabicNormalizationFilter` (alef / teh-marbuta / alef-maksura / tatweel / diacritics — **already handled** by this codebase) **+** `PersianNormalizationFilter` (the cross-keyboard letters — **missing**). Lucene's `PersianNormalizer` does precisely: *"farsi yeh and yeh barree → arabic yeh; persian keheh → arabic kaf; heh + hamza forms and heh goal → heh."*

**Direction = fold toward Arabic**, because you always normalize toward the script your corpus uses, and the Quran DB is canonical Arabic (Uthmani). (Wikimedia folds toward Persian only because *their* corpus is Persian — same principle, opposite target.)

This is also the codebase's **own existing convention**: extend the equivalence table rather than introduce a new mechanism.

### Two complementary steps (both in `SearchTerm.swift`)

**Step 1 — Canonicalization fold (the core fix).**
Add a one-pass character fold inside `removeInvalidSearchCharacters()` mapping each foreign variant to its Arabic codepoint. Because both the `LIKE` and FTS `MATCH` paths read from `persistenceQuery` (built by this single function), this one step fixes **both** search and autocomplete — including the FTS path, which cannot use the existing wildcard trick.

**Step 2 — Extend equivalence classes (correctness + no regression).**
Add the now-canonical letters to `arabicSimilarityReplacements` and `arabicSimilarityRegex` so that:
- a typed Yeh also matches alef-maksura `ـى` (e.g. `علی` → finds `على`), and
- searching **Urdu/Farsi translation** databases (which natively contain `ی`/`ک`) keeps working — no regression on translation search (the equivalence class + `_` wildcard match the foreign forms present in those corpora).

### Mapping table

| Family | Foreign source → | Arabic target | Source |
|---|---|---|---|
| Yeh | ی `U+06CC`, ے `U+06D2`, ې `U+06D0`, ۍ `U+06CD` | ي `U+064A` | Lucene PersianNormalizer + Pashto |
| Kaf | ک `U+06A9`, ڪ `U+06AA` | ك `U+0643` | Lucene PersianNormalizer + Sindhi |
| Heh | ھ `U+06BE`, ہ `U+06C1`, ۀ `U+06C0` | ه `U+0647` | Lucene (heh+hamza / heh goal) |
| Teh Marbuta | ۃ `U+06C3` | ة `U+0629` | Urdu orthography |
| Noon | ں `U+06BA` | ن `U+0646` | Urdu orthography |

Persian-only consonants (گ پ چ ژ) are intentionally **omitted** — they have no Quranic-Arabic counterpart and never appear in the corpus.

---

## 3. Implementation

### 3.1 `SearchRegex` additions (`SearchTerm.swift`)

```swift
// Widen the "underscore" set used by the LIKE prefilter to include the
// canonical letters that now have foreign variants: ي(064a) ك(0643) ن(0646).
static let arabicSimilarityRegex =
    "[\u{0627}\u{0623}\u{0621}\u{062a}\u{0629}\u{0647}\u{0649}\u{0626}\u{064a}\u{0643}\u{0646}]"

// NEW: cross-keyboard variants → Arabic-canonical codepoint.
static let foreignLetterCanonicalization: [Character: Character] = [
    "\u{06cc}": "\u{064a}", // ی Farsi Yeh        → ي
    "\u{06d2}": "\u{064a}", // ے Yeh Barree       → ي
    "\u{06d0}": "\u{064a}", // ې Pashto E (Yeh)   → ي
    "\u{06cd}": "\u{064a}", // ۍ Yeh with Tail    → ي
    "\u{06a9}": "\u{0643}", // ک Keheh            → ك
    "\u{06aa}": "\u{0643}", // ڪ Swash Kaf        → ك
    "\u{06be}": "\u{0647}", // ھ Heh Doachashmee  → ه
    "\u{06c1}": "\u{0647}", // ہ Heh Goal         → ه
    "\u{06c0}": "\u{0647}", // ۀ Heh + Yeh Hamza  → ه
    "\u{06c3}": "\u{0629}", // ۃ Teh Marbuta Goal → ة
    "\u{06ba}": "\u{0646}", // ں Noon Ghunna      → ن
]
```

`arabicSimilarityReplacements` extended so canonical letters carry their variants
(used by the highlight regex `regexForArabicSimilarityCharacters` and translation matching):

```swift
"\u{0629}": "\u{0629}\u{062a}\u{0647}\u{06c3}",                 // ة  + ۃ
"\u{0647}": "\u{0647}\u{0629}\u{06be}\u{06c1}\u{06c0}",          // ه  + ھ ہ ۀ
"\u{0649}": "\u{0649}\u{064a}\u{06cc}\u{06d2}\u{06d0}\u{06cd}",  // ى  + foreign yeh
"\u{0626}": "\u{0626}\u{0649}\u{064a}\u{06cc}\u{06d2}",          // ئ  + foreign yeh
"\u{064a}": "\u{0649}\u{064a}\u{06cc}\u{06d2}\u{06d0}\u{06cd}",  // ي  (NEW key) → also matches ـى
"\u{0643}": "\u{0643}\u{06a9}\u{06aa}",                          // ك  (NEW key) + ک ڪ
"\u{0646}": "\u{0646}\u{06ba}",                                  // ن  (NEW key) + ں
```

### 3.2 Apply the fold (`String` extension)

```swift
func removeInvalidSearchCharacters() -> String {
    var cleanedTerm = replacingOccurrences(of: SearchRegex.invalidSearchRegex, with: "", options: .regularExpression)
        .replacingOccurrences(of: SearchRegex.spaceRegex, with: " ", options: .regularExpression)
        .canonicalizingForeignArabicLetters()          // NEW
    if let upTo = cleanedTerm.index(cleanedTerm.startIndex, offsetBy: 1000, limitedBy: cleanedTerm.endIndex) {
        cleanedTerm = String(cleanedTerm[..<upTo])
    }
    return cleanedTerm.lowercased()
}

/// Rewrite Urdu/Farsi/Pashto letter variants to their Arabic codepoint.
func canonicalizingForeignArabicLetters() -> String {
    String(map { SearchRegex.foreignLetterCanonicalization[$0] ?? $0 })
}
```

---

## 4. How it works (trace)

User types `علی` (Farsi keyboard, last char `ی U+06CC`); DB stores `على` (alef-maksura `U+0649`).

| Stage | Before | After |
|---|---|---|
| `removeInvalidSearchCharacters` (fold) | `علی` (06CC) | `علي` (064A) |
| LIKE term | `%علی%` (literal, not in set) → no match | `عل_` (064A in underscore set) → matches `على` ✅ |
| Highlight regex | — | `ع ل [ىيیے…]` highlights `ى` ✅ |
| Autocomplete (FTS `MATCH`) | `علی*` no Arabic token ❌ | `علي*` matches ✅ |

---

## 5. Testing

File: `Domain/QuranTextKit/Tests/CompositeSearcherTests.swift`.

**A. Fast unit test of the fold (no DB):**

```swift
func testForeignLetterCanonicalization() {
    XCTAssertEqual("الذ\u{06cc}ن".removeInvalidSearchCharacters(), "الذين")   // ی → ي
    XCTAssertEqual("مل\u{06a9}".removeInvalidSearchCharacters(),   "ملك")     // ک → ك
    XCTAssertEqual("\u{06be}\u{06c1}\u{06c0}".removeInvalidSearchCharacters(), "ههه") // heh forms → ه
    XCTAssertEqual("\u{06ba}".removeInvalidSearchCharacters(), "ن")           // ں → ن
}
```

`removeInvalidSearchCharacters()` is an internal `String` extension reachable via the
existing `@testable import QuranTextKit` (already used at test line 107) — no access changes.

**B. Behavioral equality test (proves the fix end-to-end, robust vs snapshot churn):**
A word typed on a foreign keyboard must return the *same non-empty* results as the Arabic-typed word.

```swift
func testMatchArabicQuranFromNonArabicKeyboards() async throws {
    try await assertSameSearchResults(arabic: "الذين", foreign: "الذ\u{06cc}ن")  // ی Farsi Yeh
    try await assertSameSearchResults(arabic: "الملك", foreign: "المل\u{06a9}")  // ک Keheh
}

private func assertSameSearchResults(arabic: String, foreign: String, line: UInt = #line) async throws {
    let arabicResults  = try await searcher.search(for: arabic,  quran: quran)
    let foreignResults = try await searcher.search(for: foreign, quran: quran)
    XCTAssertFalse(arabicResults.flatMap(\.items).isEmpty,
                   "Baseline '\(arabic)' returned nothing", line: line)
    XCTAssertEqual(EncodableSearchResults(results: foreignResults),
                   EncodableSearchResults(results: arabicResults),
                   "'\(foreign)' should match the same verses as '\(arabic)'", line: line)
}
```

**C. Autocomplete parity** (same idea, via `searcher.autocomplete`).

**D. Regression net:** existing snapshot tests (`testMatchArabicQuran` "لكنا", the all-suras tests) must still pass. Because results stay filtered by the precise regex, they should be unchanged — *except* any that legitimately gain alef-maksura matches now. Any snapshot diff will be inspected to confirm it is an improvement before re-recording.

**Test words must be verified** against the real test DB (`TestData.quranTextURL`) so the Arabic baseline is genuinely non-empty before asserting parity.

---

## 6. Risks & mitigations

| Risk | Mitigation |
|---|---|
| Snapshot churn from widened Yeh class | Inspect each diff; re-record only confirmed improvements |
| Over-folding causes false positives | Query-side only; DB unchanged; foreign letters mapped only to genuine Quranic equivalents |
| Translation search regression | Equivalence classes include foreign forms so foreign-orthography corpora still match |
| Chosen test words return nothing in test DB | Verify against `TestData.quranTextURL` before finalizing assertions |

---

## 7. Out of scope

- Digit normalization (Persian/Urdu numerals) — handled separately by `NumberSearcher`; issue is about letters.
- Refactoring the equivalence table to generated groups — larger behavior change; keep this PR surgical.
- DB / FTS schema changes.

---

## References

- [Lucene PersianNormalizer 9.12.1](https://lucene.apache.org/core/9_12_1/analysis/common/org/apache/lucene/analysis/fa/PersianNormalizer.html)
- [Lucene PersianAnalyzer (filter chain)](https://lucene.apache.org/core/8_11_1/analyzers-common/org/apache/lucene/analysis/fa/PersianAnalyzer.html)
- [Wikimedia T72899 – Arabic-family search normalization](https://phabricator.wikimedia.org/T72899)
- [Urduhack normalization reference](https://urduhack.akkefa.com/en/py3.8/reference/normalization.html)
