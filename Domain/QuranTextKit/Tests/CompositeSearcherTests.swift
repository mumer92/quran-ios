//
//  CompositeSearcherTests.swift
//
//
//  Created by Mohamed Afifi on 2022-01-16.
//

import Localization
import QuranKit
import QuranText
import SnapshotTesting
import TranslationServiceFake
import VerseTextPersistence
import XCTest
@testable import QuranTextKit

class CompositeSearcherTests: XCTestCase {
    // MARK: Internal

    override func setUp() async throws {
        try await super.setUp()

        localTranslationsFake = LocalTranslationsFake()
        let translationsRetriever = localTranslationsFake.retriever
        try await localTranslationsFake.setTranslations(translations)

        let persistence = GRDBQuranVerseTextPersistence(mode: .arabic, fileURL: TestData.quranTextURL)

        searcher = CompositeSearcher(
            quranVerseTextPersistence: persistence,
            localTranslationRetriever: translationsRetriever,
            versePersistenceBuilder: TestData.translationsPersistenceBuilder
        )
    }

    override func tearDown() {
        super.tearDown()
        localTranslationsFake.tearDown()
        localTranslationsFake = nil
        searcher = nil
    }

    func testNumbers() async throws {
        await autocompleteNumber("4")
        await autocompleteNumber("44")
        await autocompleteNumber("444")
        await autocompleteNumber("4444")
        await autocompleteNumber("3:4")

        try await testSearch(term: "1")
        try await testSearch(term: "33")
        try await testSearch(term: "68:1") // Verse
    }

    func testSearchInvalidNumber() async throws {
        let result = try await searcher.search(for: "605", quran: quran)
        XCTAssertEqual(result, [])
    }

    func testMatchOneSura() async throws {
        await testAutocomplete(term: "Al-Ahzab")
        try await testSearch(term: "Al-Ahzab")
    }

    func testMatchMultipleSuras() async throws {
        await testAutocomplete(term: "Yu")
        try await testSearch(term: "Yu")
    }

    func testMatchSuraAndQuran() async throws {
        await testAutocomplete(term: "الفات") // Al-fatiha
        await testAutocomplete(term: "الاحۡ") // Al-Ahzab
        await testAutocomplete(term: "الأَعۡلَ") // Al-A'la

        try await testSearch(term: "الفات") // Al-fatiha
        try await testSearch(term: "الاحۡ") // Al-Ahzab
        try await testSearch(term: "الأَعۡلَ") // Al-A'la
    }

    func testMatchArabicSuraName() async throws {
        await testAutocomplete(term: "النحل")
        try await testSearch(term: "النحل")
    }

    func testMatchSuraAndQuranWithIncorrectTashkeel() async throws {
        await testAutocomplete(term: "فُتح")
        try await testSearch(term: "فُتح")
    }

    func testMatchArabicQuran() async throws {
        let term = "لكنا"
        await testAutocomplete(term: term)
        try await testSearch(term: term)
    }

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

    func testSimilarityWildcardCoversYehKafNoon() {
        // ي/ك/ن are similarity characters, so each becomes the "_" wildcard (lets a
        // typed Yeh also match the alef-maksura spelling ـى in the Quran text).
        XCTAssertEqual(SearchTerm("عل\u{064a}")?.persistenceQueryReplacingArabicSimilarityCharactersWithUnderscore(), "عل_") // علي
        XCTAssertEqual(SearchTerm("\u{0643}")?.persistenceQueryReplacingArabicSimilarityCharactersWithUnderscore(), "_") // ك
        XCTAssertEqual(SearchTerm("\u{0646}")?.persistenceQueryReplacingArabicSimilarityCharactersWithUnderscore(), "_") // ن
    }

    func testSearchAcrossKeyboards() async throws {
        // The same Arabic word typed on a non-Arabic keyboard must return the same verses (#841).
        try await assertSameSearchResults(arabic: "الذين", foreign: "الذ\u{06cc}ن") // ی Farsi Yeh
        try await assertSameSearchResults(arabic: "الملك", foreign: "المل\u{06a9}") // ک Keheh
    }

    func testAutocompleteAcrossKeyboards() async throws {
        try await assertSameAutocomplete(arabic: "الذين", foreign: "الذ\u{06cc}ن") // ی Farsi Yeh
    }

    func testMatchTranslation() async throws {
        await testAutocomplete(term: "All")
        try await testSearch(term: "All")
    }

    func test_autocomplete_allSuras_prefixed() async {
        await enumerateAllSuras { sura, language in
            // Autocomplete sura name unchanged.
            let suraName = sura.localizedName(withPrefix: false, language: language)
            let suraNamePrefix = prefixSuraName(suraName)
            let result = await searcher.autocomplete(term: suraNamePrefix, quran: quran)
                .map { $0.removeInvalidSearchCharacters() }
            let strippedSuraName = suraName.removeInvalidSearchCharacters()
            XCTAssertTrue(result.contains(strippedSuraName), "[\(language)] \(result) doesn't contain \(strippedSuraName)")
        }
    }

    func test_match_allSuras_removeInvalidSearchCharacters() async throws {
        try await enumerateAllSuras { sura, language in
            let suraName = sura.localizedName(withPrefix: false, language: language)
            let fullSuraName = sura.localizedName(withPrefix: true, language: language)
            let cleanedSuraName = suraName.removeInvalidSearchCharacters()
            let cleanedSuraNamePrefix = prefixSuraName(cleanedSuraName)

            // Check autocomplete partial pure letters and spaces sura name results contains the full sura name.
            let autocompleteResult = await searcher.autocomplete(term: cleanedSuraNamePrefix, quran: quran)
                .map { $0.removeInvalidSearchCharacters() }
            XCTAssertTrue(autocompleteResult.contains(cleanedSuraName), "[\(language)] \(autocompleteResult) doesn't contain \(cleanedSuraName)")

            // Check search partial pure letters and spaces sura name results contains the full sura name.
            let searchResult = try await searcher.search(for: cleanedSuraNamePrefix, quran: quran)
                .flatMap { $0.items.map(\.text) }
            XCTAssertTrue(searchResult.contains(fullSuraName), "[\(language)] \(searchResult) doesn't contain \(fullSuraName)")
        }
    }

    // MARK: Private

    private var searcher: CompositeSearcher!
    private var localTranslationsFake: LocalTranslationsFake!
    private let quran = Quran.hafsMadani1405

    private let translations = [
        TestData.khanTranslation,
        TestData.sahihTranslation,
    ]

    @MainActor
    private func assertSameSearchResults(arabic: String, foreign: String, line: UInt = #line) async throws {
        let arabicResults = try await searcher.search(for: arabic, quran: quran)
        let foreignResults = try await searcher.search(for: foreign, quran: quran)
        XCTAssertFalse(
            arabicResults.flatMap(\.items).isEmpty,
            "Baseline Arabic query '\(arabic)' returned no results", line: line
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let arabicJSON = try encoder.encode(EncodableSearchResults(results: arabicResults))
        let foreignJSON = try encoder.encode(EncodableSearchResults(results: foreignResults))
        XCTAssertEqual(
            arabicJSON,
            foreignJSON,
            "'\(foreign)' should match the same verses as '\(arabic)'",
            line: line
        )
    }

    @MainActor
    private func assertSameAutocomplete(arabic: String, foreign: String, line: UInt = #line) async throws {
        // Exclude the self-echo of the typed term (الذين vs الذین); compare actual completions.
        let arabicResults = await searcher.autocomplete(term: arabic, quran: quran).filter { $0 != arabic }.sorted()
        let foreignResults = await searcher.autocomplete(term: foreign, quran: quran).filter { $0 != foreign }.sorted()
        XCTAssertFalse(
            arabicResults.isEmpty,
            "Baseline Arabic autocomplete '\(arabic)' returned no completions", line: line
        )
        XCTAssertEqual(
            foreignResults,
            arabicResults,
            "Autocomplete '\(foreign)' should surface the same completions as '\(arabic)'",
            line: line
        )
    }

    private func autocompleteNumber(_ number: String) async {
        let result = await searcher.autocomplete(term: number, quran: quran)
        XCTAssertEqual(result, [number])
    }

    @MainActor
    private func testAutocomplete(term: String, record: Bool = false, testName: String = #function) async {
        let result = await searcher.autocomplete(term: term, quran: quran)

        // assert the text
        assertSnapshot(matching: result.sorted(), as: .json, record: record, testName: testName)
    }

    @MainActor
    private func testSearch(term: String, record: Bool = false, testName: String = #function) async throws {
        let result = try await searcher.search(for: term, quran: quran)

        // assert the text
        assertSnapshot(matching: EncodableSearchResults(results: result), as: .json, record: record, testName: testName)
    }

    private func enumerateAllSuras(_ block: (Sura, Language) async throws -> Void) async rethrows {
        for language in [Language.arabic, Language.english] {
            for sura in quran.suras {
                try await block(sura, language)
            }
        }
    }

    private func prefixSuraName(_ suraName: String) -> String {
        suraName.count == 1 ? suraName : String(suraName.prefix(suraName.count - 1))
    }
}
