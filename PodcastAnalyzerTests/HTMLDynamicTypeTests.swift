//
//  HTMLDynamicTypeTests.swift
//  PodcastAnalyzerTests
//

#if os(iOS)
import Testing
import UIKit
import ZMarkupParser

@testable import PodcastAnalyzer

@MainActor
@Suite("Show notes text size")
struct HTMLDynamicTypeTests {

    /// Rendered by the real parser, whose fonts are already scaled: scaling
    /// them again throws an Objective-C exception and takes the app down.
    @Test("Parsed fonts are kept, and text without a font gets the body font")
    func fillsOnlyMissingFonts() {
        let parser = ZHTMLParserBuilder.initWithDefault()
            .set(rootStyle: MarkupStyle(font: MarkupStyleFont(size: 16)))
            .build()
        let parsed = parser.render("<b>bold</b>")
        let parsedFont = parsed.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        let text = NSMutableAttributedString(string: "plain")
        text.append(parsed)

        HTMLTextView.addMissingFonts(to: text)

        #expect(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont == .preferredFont(forTextStyle: .body))
        #expect(parsedFont != nil)
        #expect(text.attribute(.font, at: 5, effectiveRange: nil) as? UIFont == parsedFont)
    }
}
#endif
