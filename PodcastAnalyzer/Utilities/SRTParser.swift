//
//  SRTParser.swift
//  PodcastAnalyzer
//
//  Utility for parsing SRT (SubRip) transcript files
//

import Foundation

/// Utility for parsing SRT subtitle files and extracting transcript text
nonisolated struct SRTParser {

    // Pre-compiled numeric HTML entity regex (e.g. &#39;), reused across calls.
    private static let numericEntityRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: "&#(\\d+);", options: [])
    }()

    /// Decode common HTML entities that show up in RSS-sourced / host-provided
    /// transcript text. Applied once at ingestion (`parseSegments`) so every
    /// consumer of stored segments sees clean text without re-decoding.
    static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
            ("&rsquo;", "'"), ("&lsquo;", "'"), ("&rdquo;", "\""), ("&ldquo;", "\""),
            ("&ndash;", "\u{2013}"), ("&mdash;", "\u{2014}"), ("&hellip;", "\u{2026}"),
            ("&#160;", " "),
        ]
        for (entity, replacement) in entities {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        if let regex = numericEntityRegex {
            let nsString = result as NSString
            let matches = regex.matches(in: result, options: [], range: NSRange(location: 0, length: nsString.length))
            for match in matches.reversed() where match.numberOfRanges >= 2 {
                let codeRange = match.range(at: 1)
                if let code = Int(nsString.substring(with: codeRange)),
                   let scalar = Unicode.Scalar(code) {
                    let replacement = String(Character(scalar))
                    result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
                }
            }
        }
        return result
    }

    /// Serialize segments back to standard SRT text (inverse of `parseSegments`).
    /// Used where an actual SRT string is needed (e.g. the MCP "srt" format).
    static func serialize(segments: [TranscriptSegment]) -> String {
        var lines: [String] = []
        for (index, segment) in segments.enumerated() {
            lines.append("\(index + 1)")
            lines.append("\(SRTFormatter.formatTimeSafe(segment.startTime)) --> \(SRTFormatter.formatTimeSafe(segment.endTime))")
            lines.append(segment.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Reads a subtitle file the user picked. Chinese subtitle files are often
    /// Big5, GB18030 or UTF-16 rather than UTF-8.
    static func decodeText(_ data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        let candidates: [CFStringEncodings] = [.big5_HKSCS_1999, .GB_18030_2000]
        let encodings = candidates.map {
            CFStringConvertEncodingToNSStringEncoding(CFStringEncoding($0.rawValue))
        } + [String.Encoding.windowsCP1252.rawValue]
        var converted: NSString?
        let found = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: encodings,
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: nil)
        return found == 0 ? nil : converted as String?
    }

    /// SubRip files normally end lines with CRLF, and `.newlines` splits that
    /// pair into two breaks, which reads as the end of the cue.
    private static func lines(of content: String) -> [String] {
        content
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
    }

    /// Parse SRT content and extract plain text transcript
    /// - Parameter srtContent: Raw SRT file content
    /// - Returns: Plain text transcript with all text concatenated
    static func extractPlainText(from srtContent: String) -> String {
        let lines = lines(of: srtContent)
        var transcriptText: [String] = []

        var isTextLine = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Skip empty lines
            if trimmed.isEmpty {
                isTextLine = false
                continue
            }

            // Skip sequence numbers (1, 2, 3, etc.)
            if trimmed.range(of: "^\\d+$", options: .regularExpression) != nil {
                continue
            }

            // Skip timestamp lines (00:00:00,000 --> 00:00:05,230)
            if trimmed.contains("-->") {
                isTextLine = true
                continue
            }

            // This is actual transcript text
            if isTextLine {
                transcriptText.append(MusicDetectionService.stripMusicPrefix(trimmed))
            }
        }

        return CJKTextUtils.joinTexts(transcriptText)
    }

    /// Parse SRT content into structured segments with timestamps
    /// - Parameter srtContent: Raw SRT file content
    /// - Returns: Array of transcript segments with timing information
    static func parseSegments(from srtContent: String) -> [TranscriptSegment] {
        let lines = lines(of: srtContent)
        var segments: [TranscriptSegment] = []

        var currentIndex: Int?
        var currentStartTime: TimeInterval?
        var currentEndTime: TimeInterval?
        var currentText: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Empty line indicates end of segment
            if trimmed.isEmpty {
                if let index = currentIndex,
                   let start = currentStartTime,
                   let end = currentEndTime,
                   !currentText.isEmpty {
                    segments.append(TranscriptSegment(
                        id: index,
                        startTime: start,
                        endTime: end,
                        text: decodeHTMLEntities(CJKTextUtils.joinTexts(currentText))
                    ))
                }
                // Reset for next segment
                currentIndex = nil
                currentStartTime = nil
                currentEndTime = nil
                currentText = []
                continue
            }

            // Parse sequence number
            if let index = Int(trimmed), currentIndex == nil {
                currentIndex = index
                continue
            }

            // Parse timestamp line
            if trimmed.contains("-->") {
                let components = trimmed.components(separatedBy: "-->")
                if components.count == 2 {
                    currentStartTime = parseTimestamp(components[0].trimmingCharacters(in: .whitespaces))
                    currentEndTime = parseTimestamp(components[1].trimmingCharacters(in: .whitespaces))
                }
                continue
            }

            // Collect text lines
            if currentIndex != nil {
                currentText.append(trimmed)
            }
        }

        // Don't forget the last segment if file doesn't end with empty line
        if let index = currentIndex,
           let start = currentStartTime,
           let end = currentEndTime,
           !currentText.isEmpty {
            segments.append(TranscriptSegment(
                id: index,
                startTime: start,
                endTime: end,
                text: decodeHTMLEntities(currentText.joined(separator: " "))
            ))
        }

        return segments
    }

    /// Parse SRT timestamp to TimeInterval
    /// - Parameter timestamp: Timestamp string in format "00:00:05,230"
    /// - Returns: TimeInterval in seconds
    private static func parseTimestamp(_ timestamp: String) -> TimeInterval {
        // Format: 00:00:05,230 or 00:00:05.230
        let cleaned = timestamp.replacingOccurrences(of: ",", with: ".")
        let components = cleaned.components(separatedBy: ":")

        guard components.count == 3 else { return 0 }

        let hours = Double(components[0]) ?? 0
        let minutes = Double(components[1]) ?? 0
        let seconds = Double(components[2]) ?? 0

        return hours * 3600 + minutes * 60 + seconds
    }
}
