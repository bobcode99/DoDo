//
//  CatalogLocalizationTests.swift
//  PodcastAnalyzerTests
//
//  Text that reaches the screen through code instead of a literal in a view,
//  read from the built app in Chinese: a missing key falls back to English
//  without any warning.
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Chinese text")
struct CatalogLocalizationTests {

    private nonisolated static let languages = ["zh-Hant", "zh-Hans"]

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private func table(_ name: String, _ language: String) throws -> [String: String] {
        let url = try #require(try bundle(language).url(forResource: name, withExtension: "strings"))
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    private func placeholders(in text: String) -> [String] {
        text.matches(of: /\$\{\w+\}/).map { String($0.output) }.sorted()
    }

    // MARK: - Names shown from a stored value

    @Test("Names of stored values have a translation", arguments: languages)
    func displayNames(language: String) throws {
        let bundle = try bundle(language)
        let names = SearchTab.allCases.map(\.title.key)
            + CloudAnalysisTab.allCases.map(\.displayName.key)
            + AnalysisView.Filter.allCases.map(\.title.key)
            + ["High", "Medium", "Low", "System Default", "Auto-detect", "Auto"]
        for name in names {
            let translated = bundle.localizedString(forKey: name, value: "missing", table: nil)
            #expect(translated != "missing", "\(name) has no \(language) text")
            #expect(translated != name, "\(name) is still English in \(language)")
        }
    }

    @Test("Only a rating the app knows is translated")
    func ratings() {
        #expect(ModelRating.title("HIGH") == String.appLocalizedNonisolated("High"))
        #expect(ModelRating.title("very lively") == "Very Lively")
    }

    @Test("Countries are named in the app's language")
    func regionNames() throws {
        let taiwan = try #require(Storefront.named("tw"))
        #expect(taiwan.localizedName(in: Locale(identifier: "zh-Hant")) == "台灣")
        #expect(taiwan.localizedName(in: Locale(identifier: "en")) == "Taiwan")
    }

    // MARK: - Siri phrases

    @Test("Every Siri phrase is translated and keeps its placeholders", arguments: languages)
    func siriPhrases(language: String) throws {
        let phrases = try table("AppShortcuts", language)
        #expect(phrases.count >= 38)
        for (english, translated) in phrases {
            #expect(translated != english, "\(english) is still English in \(language)")
            #expect(translated.contains("${applicationName}"), "Siri drops \(translated)")
            #expect(placeholders(in: translated) == placeholders(in: english), "\(translated)")
        }
        #expect(Set(phrases.values).count == phrases.count, "two phrases read the same in \(language)")
    }

    @Test("Both languages have the same Siri phrases")
    func siriPhrasesMatch() throws {
        #expect(try Set(table("AppShortcuts", "zh-Hant").keys) == Set(table("AppShortcuts", "zh-Hans").keys))
    }

    // MARK: - Permission prompts

    @Test("Every permission text in Info.plist is translated", arguments: languages)
    func permissionTexts(language: String) throws {
        let translated = try table("InfoPlist", language)
        let permissions = try #require(Bundle.main.infoDictionary).keys.filter { $0.hasSuffix("UsageDescription") }
        #expect(!permissions.isEmpty)
        for key in permissions {
            #expect(translated[key]?.isEmpty == false, "\(key) has no \(language) text")
        }
    }
}
