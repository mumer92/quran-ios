# Cross-Keyboard Arabic Search Normalization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Quran text search and autocomplete match Arabic words typed on Urdu/Farsi/Pashto keyboards by folding cross-keyboard letter variants to their Arabic canonical codepoints.

**Architecture:** Extend the existing equivalence machinery in `SearchTerm.swift`. Add a one-pass character fold inside `removeInvalidSearchCharacters()` (the single funnel both the `LIKE` search and FTS `MATCH` autocomplete paths read from), plus widen the similarity table/regex so canonical letters carry their foreign variants. Query-side only; no DB changes.

**Tech Stack:** Swift 6, SwiftPM, GRDB (SQLite), XCTest + swift-snapshot-testing. Module: `QuranTextKit` (Domain layer).

## Global Constraints

- Edit only `Domain/QuranTextKit/Sources/Search/Searchers/SearchTerm.swift` (production) and `Domain/QuranTextKit/Tests/CompositeSearcherTests.swift` (tests). No DB/schema/other-file changes.
- Direction of normalization is **foreign → Arabic** (the Quran corpus is canonical Arabic).
- Persian-only consonants (گ پ چ ژ) are intentionally NOT mapped (no Quranic equivalent).
- Test target / scheme: `QuranEngine-Package`. Tests reachable via `@testable import QuranTextKit`.
- Run tests with: `xcrun xcodebuild build test -scheme QuranEngine-Package -sdk iphonesimulator -destination "name=iPhone 17,OS=26.2" -only-testing:QuranTextKitTests/CompositeSearcherTests` (append `/<methodName>` to target one test).
- Before pushing: `make build` and `make format-lint` must pass.
- Commit message trailer on every commit: `Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>`.

---

## File Structure

| File | Responsibility | Change |
|---|---|---|
| `Domain/QuranTextKit/Sources/Search/Searchers/SearchTerm.swift` | Query normalization + Arabic similarity equivalence | Modify: add fold map + helper, widen similarity table/regex, call fold in cleaning |
| `Domain/QuranTextKit/Tests/CompositeSearcherTests.swift` | Search/autocomplete behavior tests | Modify: add unit test + behavioral parity tests |

Task order is TDD-first: each behavior is proven by a failing test before the production change that makes it pass.

---

## Task 1: Unit test + fold for foreign→Arabic letter canonicalization

**Files:**
- Modify: `Domain/QuranTextKit/Sources/Search/Searchers/SearchTerm.swift`
- Test: `Domain/QuranTextKit/Tests/CompositeSearcherTests.swift`

**Interfaces:**
- Consumes: existing internal `String.removeInvalidSearchCharacters()` (reachable via `@testable import QuranTextKit`, already imported in this test file).
- Produces: `String.canonicalizingForeignArabicLetters() -> String`; `SearchRegex.foreignLetterCanonicalization: [Character: Character]`. After this task, `removeInvalidSearchCharacters()` folds foreign letters to Arabic.

- [ ] **Step 1: Write the failing test**

Add to `CompositeSearcherTests.swift` (place after `testMatchArabicQuran`, around line 94):

```swift
func testForeignLetterCanonicalization() {
    // ی Farsi Yeh (U+06CC) → ي Arabic Yeh (U+064A)
    XCTAssertEqual("الذ\u{06cc}ن".removeInvalidSearchCharacters(), "الذين")
    // ک Keheh (U+06A9) → ك Arabic Kaf (U+0643)
    XCTAssertEqual("مل\u{06a9}".removeInvalidSearchCharacters(), "ملك")
    // heh forms ھ(06BE) ہ(06C1) ۀ(06C0) → ه Arabic Heh (U+0647)
    XCTAssertEqual("\u{06be}\u{06c1}\u{06c0}".removeInvalidSearchCharacters(), "ههه")
    // ں Noon Ghunna (U+06BA) → ن Arabic Noon (U+0646)
    XCTAssertEqual("\u{06ba}".removeInvalidSearchCharacters(), "ن")
    // ے Yeh Barree (U+06D2), ۃ Teh Marbuta Goal (U+06C3)
    XCTAssertEqual("\u{06d2}".removeInvalidSearchCharacters(), "ي")
    XCTAssertEqual("\u{06c3}".removeInvalidSearchCharacters(), "ة")
}
```

- [ ] **Step 2: Run test to verify it fails**

Run:
```bash
xcrun xcodebuild build test -scheme QuranEngine-Package -sdk iphonesimulator \
  -destination "name=iPhone 17,OS=26.2" \
  -only-testing:QuranTextKitTests/CompositeSearcherTests/testForeignLetterCanonicalization 2>&1 | tail -30
```
Expected: FAIL — assertions like `("الذ\u{06cc}ن") is not equal to ("الذين")` because foreign letters are not yet folded.

- [ ] **Step 3: Write minimal implementation**

In `SearchTerm.swift`, inside the `private enum SearchRegex` block, add the fold map (after `invalidSearchRegex`):

```swift
/// Cross-keyboard letter variants (Urdu/Farsi/Pashto keyboards) → Arabic-canonical
/// codepoint used by the Quran text. Persian-only consonants (گ پ چ ژ) have no
/// Quranic-Arabic equivalent and are intentionally omitted.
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

In the `extension String` block, add the helper and call it from `removeInvalidSearchCharacters()`:

```swift
func removeInvalidSearchCharacters() -> String {
    var cleanedTerm = replacingOccurrences(of: SearchRegex.invalidSearchRegex, with: "", options: .regularExpression)
        .replacingOccurrences(of: SearchRegex.spaceRegex, with: " ", options: .regularExpression)
        .canonicalizingForeignArabicLetters()
    if let upTo = cleanedTerm.index(cleanedTerm.startIndex, offsetBy: 1000, limitedBy: cleanedTerm.endIndex) {
        cleanedTerm = String(cleanedTerm[..<upTo])
    }
    return cleanedTerm.lowercased()
}

/// Rewrite Urdu/Farsi/Pashto letter variants to their Arabic codepoint so that
/// queries typed on non-Arabic keyboards match the canonical Arabic Quran text.
func canonicalizingForeignArabicLetters() -> String {
    String(map { SearchRegex.foreignLetterCanonicalization[$0] ?? $0 })
}
```

- [ ] **Step 4: Run test to verify it passes**

Run:
```bash
xcrun xcodebuild build test -scheme QuranEngine-Package -sdk iphonesimulator \
  -destination "name=iPhone 17,OS=26.2" \
  -only-testing:QuranTextKitTests/CompositeSearcherTests/testForeignLetterCanonicalization 2>&1 | tail -30
```
Expected: PASS (` Test Suite 'CompositeSearcherTests' passed`).

- [ ] **Step 5: Commit**

```bash
git add Domain/QuranTextKit/Sources/Search/Searchers/SearchTerm.swift \
        Domain/QuranTextKit/Tests/CompositeSearcherTests.swift
git commit -m "fix(search): fold Urdu/Farsi/Pashto letters to Arabic (#841)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Widen the similarity table/regex for equivalence-class matching

**Files:**
- Modify: `Domain/QuranTextKit/Sources/Search/Searchers/SearchTerm.swift`
- Test: `Domain/QuranTextKit/Tests/CompositeSearcherTests.swift`

**Interfaces:**
- Consumes: `String.canonicalizingForeignArabicLetters()` and the folding behavior from Task 1.
- Produces: updated `SearchRegex.arabicSimilarityRegex` and `SearchRegex.arabicSimilarityReplacements`. No new symbols.

**Why:** After folding, a typed Yeh becomes Arabic Yeh `ي`. The DB sometimes stores alef-maksura `ى` for the same word (e.g. `على`). Widening the Yeh class so `ي` matches `ى` makes those words findable, and adds Kaf/Noon classes plus the underscore-set entries used by the `LIKE` prefilter.

- [ ] **Step 1: Write the failing test**

Add to `CompositeSearcherTests.swift` (after `testForeignLetterCanonicalization`). Also add the private helper at Step shown below. Use `على` (ends in alef-maksura `U+0649` in DB) typed with Farsi Yeh:

```swift
func testYehTypedQueryMatchesAlefMaksura() async throws {
    // Typed with Arabic Yeh and with Farsi Yeh must both find the alef-maksura word in the DB.
    try await assertSameSearchResults(arabic: "عل\u{064a}", foreign: "عل\u{06cc}")
}
```

Add this private helper in the `// MARK: Private` section (after `testSearch`, around line 162):

```swift
@MainActor
private func assertSameSearchResults(arabic: String, foreign: String, line: UInt = #line) async throws {
    let arabicResults = try await searcher.search(for: arabic, quran: quran)
    let foreignResults = try await searcher.search(for: foreign, quran: quran)
    XCTAssertFalse(
        arabicResults.flatMap(\.items).isEmpty,
        "Baseline Arabic query '\(arabic)' returned no results", line: line
    )
    XCTAssertEqual(
        EncodableSearchResults(results: foreignResults),
        EncodableSearchResults(results: arabicResults),
        "'\(foreign)' should match the same verses as '\(arabic)'", line: line
    )
}
```

- [ ] **Step 2: Run test to verify it fails**

Run:
```bash
xcrun xcodebuild build test -scheme QuranEngine-Package -sdk iphonesimulator \
  -destination "name=iPhone 17,OS=26.2" \
  -only-testing:QuranTextKitTests/CompositeSearcherTests/testYehTypedQueryMatchesAlefMaksura 2>&1 | tail -40
```
Expected: FAIL. Most likely the baseline `عل\u{064a}` (Arabic Yeh) returns nothing because Arabic Yeh `ي` is not yet in the similarity table, so it does not match DB alef-maksura `ى` → `XCTAssertFalse(... isEmpty)` fails (or the equality fails). Either failure confirms the gap.

> If `عل…` proves too broad/narrow against the real test DB, replace with a known word: verify a candidate first with
> `xcrun xcodebuild ... -only-testing:.../testMatchArabicQuran` style run, or temporarily print `searcher.search(for: "<word>")`. Pick a word whose DB form ends in `ى`. Do not finalize until the Arabic baseline is non-empty.

- [ ] **Step 3: Write minimal implementation**

In `SearchTerm.swift`, replace `arabicSimilarityRegex` and the relevant entries of `arabicSimilarityReplacements`:

```swift
// added ي(064a) ك(0643) ن(0646) so folded queries use the "_" single-char wildcard.
static let arabicSimilarityRegex =
    "[\u{0627}\u{0623}\u{0621}\u{062a}\u{0629}\u{0647}\u{0649}\u{0626}\u{064a}\u{0643}\u{0646}]"
```

```swift
static let arabicSimilarityReplacements: [Character: String] = [
    // ا → آأإاى (unchanged)
    "\u{0627}": "\u{0622}\u{0623}\u{0625}\u{0627}\u{0649}",
    "\u{0623}": "\u{0621}\u{0623}\u{0624}\u{0626}",
    "\u{0621}": "\u{0621}\u{0623}\u{0624}\u{0626}",
    "\u{062a}": "\u{062a}\u{0629}",
    // ة → ةته + ۃ
    "\u{0629}": "\u{0629}\u{062a}\u{0647}\u{06c3}",
    // ه → هة + ھ ہ ۀ
    "\u{0647}": "\u{0647}\u{0629}\u{06be}\u{06c1}\u{06c0}",
    // ى → ىي + foreign yeh
    "\u{0649}": "\u{0649}\u{064a}\u{06cc}\u{06d2}\u{06d0}\u{06cd}",
    // ئ → ئىي + foreign yeh
    "\u{0626}": "\u{0626}\u{0649}\u{064a}\u{06cc}\u{06d2}",
    // ي (NEW key) → ىي + foreign yeh; also makes typed Yeh match alef-maksura ـى
    "\u{064a}": "\u{0649}\u{064a}\u{06cc}\u{06d2}\u{06d0}\u{06cd}",
    // ك (NEW key) → ك + ک ڪ
    "\u{0643}": "\u{0643}\u{06a9}\u{06aa}",
    // ن (NEW key) → ن + ں
    "\u{0646}": "\u{0646}\u{06ba}",
]
```

- [ ] **Step 4: Run test to verify it passes**

Run:
```bash
xcrun xcodebuild build test -scheme QuranEngine-Package -sdk iphonesimulator \
  -destination "name=iPhone 17,OS=26.2" \
  -only-testing:QuranTextKitTests/CompositeSearcherTests/testYehTypedQueryMatchesAlefMaksura 2>&1 | tail -30
```
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Domain/QuranTextKit/Sources/Search/Searchers/SearchTerm.swift \
        Domain/QuranTextKit/Tests/CompositeSearcherTests.swift
git commit -m "fix(search): widen Arabic similarity classes for foreign variants (#841)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: End-to-end parity tests (search + autocomplete) across keyboards

**Files:**
- Test: `Domain/QuranTextKit/Tests/CompositeSearcherTests.swift`

**Interfaces:**
- Consumes: `assertSameSearchResults(arabic:foreign:line:)` from Task 2; existing `searcher.autocomplete(term:quran:)`.
- Produces: nothing (tests only).

**Why:** Lock in the user-facing guarantee from the issue: a real Arabic word typed on Urdu/Farsi/Pashto keyboards returns the same results as on an Arabic keyboard, for both search and autocomplete.

- [ ] **Step 1: Write the failing test**

Add to `CompositeSearcherTests.swift`. Pick words confirmed non-empty in the test DB (verify before finalizing, see note). Candidates: `الملك` (has Kaf ك), `الذين` (has Yeh ي).

```swift
func testSearchAcrossKeyboards() async throws {
    try await assertSameSearchResults(arabic: "الملك", foreign: "المل\u{06a9}")   // ک Keheh
    try await assertSameSearchResults(arabic: "الذين", foreign: "الذ\u{06cc}ن")   // ی Farsi Yeh
}

func testAutocompleteAcrossKeyboards() async throws {
    try await assertSameAutocomplete(arabic: "المل\u{0643}", foreign: "المل\u{06a9}") // ک Keheh
}
```

Add the autocomplete helper next to `assertSameSearchResults` in the private section:

```swift
@MainActor
private func assertSameAutocomplete(arabic: String, foreign: String, line: UInt = #line) async {
    let arabicResults = await searcher.autocomplete(term: arabic, quran: quran).sorted()
    let foreignResults = await searcher.autocomplete(term: foreign, quran: quran).sorted()
    XCTAssertFalse(arabicResults.isEmpty, "Baseline Arabic autocomplete '\(arabic)' returned nothing", line: line)
    XCTAssertEqual(foreignResults, arabicResults,
                   "Autocomplete '\(foreign)' should match '\(arabic)'", line: line)
}
```

- [ ] **Step 2: Run test to verify it fails or passes**

Run:
```bash
xcrun xcodebuild build test -scheme QuranEngine-Package -sdk iphonesimulator \
  -destination "name=iPhone 17,OS=26.2" \
  -only-testing:QuranTextKitTests/CompositeSearcherTests/testSearchAcrossKeyboards \
  -only-testing:QuranTextKitTests/CompositeSearcherTests/testAutocompleteAcrossKeyboards 2>&1 | tail -40
```
Expected: PASS (Tasks 1–2 already implement the behavior). If a chosen word's Arabic baseline is empty, the `XCTAssertFalse(... isEmpty)` guard fails — replace the word with one verified present in the test DB and re-run. This guard is intentional: it prevents a vacuously-passing parity test.

- [ ] **Step 3: (only if a test failed) fix test data**

If a baseline was empty, swap the word for a verified one (e.g. confirm with a one-off print or reuse `لكنا`/`الملك` known to exist) and re-run Step 2 until PASS. No production change expected here; if a real production gap is found, return to Task 2.

- [ ] **Step 4: Commit**

```bash
git add Domain/QuranTextKit/Tests/CompositeSearcherTests.swift
git commit -m "test(search): cross-keyboard search & autocomplete parity (#841)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Full regression run + snapshot reconciliation

**Files:**
- Possibly update: `Domain/QuranTextKit/Tests/__Snapshots__/CompositeSearcherTests/*.json` (only if diffs are confirmed improvements)

**Interfaces:**
- Consumes: all prior tasks.
- Produces: green full test suite.

**Why:** Widening the Yeh class can legitimately add alef-maksura matches to existing snapshot tests. Confirm the whole suite is green and any snapshot change is an improvement, not a regression.

- [ ] **Step 1: Run the full CompositeSearcher + SearchTerm suite**

Run:
```bash
xcrun xcodebuild build test -scheme QuranEngine-Package -sdk iphonesimulator \
  -destination "name=iPhone 17,OS=26.2" \
  -only-testing:QuranTextKitTests/CompositeSearcherTests 2>&1 | tail -50
```
Expected: PASS. If any snapshot test fails, proceed to Step 2; otherwise skip to Step 4.

- [ ] **Step 2: Inspect each failing snapshot diff**

For each failure, read the failure output (it prints the JSON diff) and confirm every change is an *added* correct match (e.g. a verse with alef-maksura now included) — never a removed or wrong verse. Use:
```bash
git status Domain/QuranTextKit/Tests/__Snapshots__/CompositeSearcherTests/
```
If any diff drops a previously-correct result or adds a wrong verse, STOP — that is a real regression; revisit Task 2's class definitions.

- [ ] **Step 3: Re-record confirmed-good snapshots**

Only after confirming diffs are improvements, temporarily set `record: true` for the affected test call (e.g. `try await testSearch(term: term, record: true)`), run that single test once to rewrite the JSON, then set `record` back to `false` and re-run to confirm green.

- [ ] **Step 4: Run the broader package test target once**

Run:
```bash
make test 2>&1 | tail -40
```
Expected: build + tests succeed (CI parity). `make test` uses `xcbeautify`, already installed.

- [ ] **Step 5: Format + build gates**

Run:
```bash
make format-lint 2>&1 | tail -20
make build 2>&1 | tail -20
```
Expected: both succeed. If `format-lint` reports changes, run `make format-autocorrect`, review, and include in the commit.

- [ ] **Step 6: Commit any snapshot/format updates**

```bash
git add Domain/QuranTextKit/Tests/__Snapshots__/ Domain/QuranTextKit/Tests/CompositeSearcherTests.swift
git commit -m "test(search): reconcile snapshots for foreign-letter matches (#841)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```
(If nothing changed, skip the commit.)

---

## Self-Review (completed by plan author)

**1. Spec coverage:**
- Step 1 fold (spec §2 Step 1, §3.2) → Task 1 ✓
- Equivalence-class widening (spec §2 Step 2, §3.1) → Task 2 ✓
- Unit test of fold (spec §5.A) → Task 1 ✓
- Behavioral parity search (spec §5.B) → Tasks 2 & 3 ✓
- Autocomplete parity (spec §5.C) → Task 3 ✓
- Regression/snapshot reconciliation (spec §5.D) → Task 4 ✓
- Verify test words non-empty (spec §6 risk) → guard built into helpers + Task 2/3 notes ✓
- Out-of-scope items (spec §7) → not implemented ✓

**2. Placeholder scan:** No TBD/TODO; all code shown in full; the only conditional step (Task 3 Step 3 / Task 4 Step 2) gives concrete decision criteria, not vague instructions.

**3. Type consistency:** `assertSameSearchResults(arabic:foreign:line:)` defined in Task 2, reused in Task 3. `canonicalizingForeignArabicLetters()` defined in Task 1, consumed in Task 2. `EncodableSearchResults(results:)` matches existing usage at test line 161. `searcher.autocomplete(term:quran:)` / `searcher.search(for:quran:)` match existing signatures. `arabicSimilarityRegex` / `arabicSimilarityReplacements` / `foreignLetterCanonicalization` names consistent across tasks.
