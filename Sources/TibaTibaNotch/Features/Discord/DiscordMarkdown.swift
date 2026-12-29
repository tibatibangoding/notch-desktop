import AppKit
import Foundation
import SwiftUI

// MARK: - Discord Markdown IR

public struct DiscordMarkdownStyle: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let bold = DiscordMarkdownStyle(rawValue: 1 << 0)
    public static let italic = DiscordMarkdownStyle(rawValue: 1 << 1)
    public static let underline = DiscordMarkdownStyle(rawValue: 1 << 2)
    public static let strikethrough = DiscordMarkdownStyle(rawValue: 1 << 3)
    public static let code = DiscordMarkdownStyle(rawValue: 1 << 4)
    public static let mention = DiscordMarkdownStyle(rawValue: 1 << 5)
}

public struct DiscordMarkdownSpan: Equatable, Sendable {
    public let text: String
    public let style: DiscordMarkdownStyle
    public let linkURL: URL?

    public init(
        text: String,
        style: DiscordMarkdownStyle = [],
        linkURL: URL? = nil
    ) {
        self.text = text
        self.style = style
        self.linkURL = linkURL
    }
}

public enum DiscordMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, spans: [DiscordMarkdownSpan])
    case subtext(spans: [DiscordMarkdownSpan])
    case quote(spans: [DiscordMarkdownSpan])
    case codeBlock(language: String?, code: String)
    case paragraph(spans: [DiscordMarkdownSpan])
}

// MARK: - Pure Sendable Parser

public enum DiscordMarkdownParser {
    private static let escapableCharacters: Set<Character> = [
        "_", "*", "`", "~", "|", "[", "]", "\\", "#", "-", ">"
    ]
    private static let trailingTrimPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "'", "\""
    ]

    public nonisolated static func parseBlocks(
        _ raw: String,
        mentionNames: [String] = []
    ) -> [DiscordMarkdownBlock] {
        guard !raw.isEmpty else { return [] }

        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var blocks: [DiscordMarkdownBlock] = []
        var pendingParagraphLines: [String] = []
        var pendingQuoteLines: [String] = []

        func flushParagraph() {
            guard !pendingParagraphLines.isEmpty else { return }
            let joined = pendingParagraphLines.joined(separator: "\n")
            pendingParagraphLines.removeAll(keepingCapacity: true)
            let spans = parseInline(joined, mentionNames: mentionNames)
            if !spans.isEmpty {
                blocks.append(.paragraph(spans: spans))
            }
        }

        func flushQuote() {
            guard !pendingQuoteLines.isEmpty else { return }
            let joined = pendingQuoteLines.joined(separator: "\n")
            pendingQuoteLines.removeAll(keepingCapacity: true)
            let spans = parseInline(joined, mentionNames: mentionNames)
            blocks.append(.quote(spans: spans))
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmedLeading = line.drop(while: { $0 == " " || $0 == "\t" })

            // Fenced code block ```lang ... ```
            if trimmedLeading.hasPrefix("```") {
                flushParagraph()
                flushQuote()
                let langRaw = String(trimmedLeading.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let language = langRaw.isEmpty ? nil : langRaw
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index]
                    let candidateTrimmed = candidate.drop(while: { $0 == " " || $0 == "\t" })
                    if candidateTrimmed.hasPrefix("```") {
                        index += 1
                        break
                    }
                    codeLines.append(candidate)
                    index += 1
                }
                blocks.append(.codeBlock(language: language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Discord subtext: -# <rest>
            if line.hasPrefix("-# ") {
                flushParagraph()
                flushQuote()
                let rest = String(line.dropFirst(3))
                blocks.append(.subtext(spans: parseInline(rest, mentionNames: mentionNames)))
                index += 1
                continue
            }

            // Headings: ### / ## / #
            if line.hasPrefix("### ") {
                flushParagraph()
                flushQuote()
                let rest = String(line.dropFirst(4))
                blocks.append(.heading(level: 3, spans: parseInline(rest, mentionNames: mentionNames)))
                index += 1
                continue
            }
            if line.hasPrefix("## ") {
                flushParagraph()
                flushQuote()
                let rest = String(line.dropFirst(3))
                blocks.append(.heading(level: 2, spans: parseInline(rest, mentionNames: mentionNames)))
                index += 1
                continue
            }
            if line.hasPrefix("# ") {
                flushParagraph()
                flushQuote()
                let rest = String(line.dropFirst(2))
                blocks.append(.heading(level: 1, spans: parseInline(rest, mentionNames: mentionNames)))
                index += 1
                continue
            }

            // Blockquote: > <rest>
            if line.hasPrefix("> ") {
                flushParagraph()
                pendingQuoteLines.append(String(line.dropFirst(2)))
                index += 1
                continue
            }
            if line == ">" {
                flushParagraph()
                pendingQuoteLines.append("")
                index += 1
                continue
            }

            // Blank line separates paragraphs / quotes
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flushParagraph()
                flushQuote()
                index += 1
                continue
            }

            flushQuote()
            pendingParagraphLines.append(convertBulletPrefixIfNeeded(line))
            index += 1
        }

        flushParagraph()
        flushQuote()
        return blocks
    }

    public nonisolated static func parseInline(
        _ raw: String,
        mentionNames: [String] = []
    ) -> [DiscordMarkdownSpan] {
        guard !raw.isEmpty else { return [] }

        let sortedMentions = Array(
            Set(
                mentionNames
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        ).sorted { lhs, rhs in
            if lhs.count != rhs.count {
                return lhs.count > rhs.count
            }
            return lhs < rhs
        }

        var result: [DiscordMarkdownSpan] = []
        let chars = Array(raw)
        parseInlineChars(
            chars,
            start: 0,
            end: chars.count,
            style: [],
            linkURL: nil,
            sortedMentions: sortedMentions,
            into: &result
        )
        return result
    }

    public nonisolated static func singleLinkURL(in spans: [DiscordMarkdownSpan]) -> URL? {
        var sharedURL: URL?
        var foundNonEmpty = false

        for span in spans {
            let trimmed = span.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            foundNonEmpty = true
            guard let url = span.linkURL else {
                return nil
            }
            if let existing = sharedURL {
                if existing != url {
                    return nil
                }
            } else {
                sharedURL = url
            }
        }

        return foundNonEmpty ? sharedURL : nil
    }

    public nonisolated static func containsLink(in spans: [DiscordMarkdownSpan]) -> Bool {
        spans.contains { $0.linkURL != nil }
    }

    public nonisolated static func splitSpansByNewline(_ spans: [DiscordMarkdownSpan]) -> [[DiscordMarkdownSpan]] {
        guard !spans.isEmpty else { return [] }
        var lines: [[DiscordMarkdownSpan]] = [[]]

        for span in spans {
            let parts = span.text.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, part) in parts.enumerated() {
                if index > 0 {
                    lines.append([])
                }
                if !part.isEmpty {
                    lines[lines.count - 1].append(
                        DiscordMarkdownSpan(
                            text: String(part),
                            style: span.style,
                            linkURL: span.linkURL
                        )
                    )
                }
            }
        }

        return lines
    }

    // MARK: - Block Helpers

    private nonisolated static func convertBulletPrefixIfNeeded(_ line: String) -> String {
        var leadingSpaces = 0
        let chars = Array(line)
        while leadingSpaces < chars.count && chars[leadingSpaces] == " " {
            leadingSpaces += 1
        }
        guard leadingSpaces + 1 < chars.count else {
            return line
        }
        let marker = chars[leadingSpaces]
        if (marker == "-" || marker == "*") && chars[leadingSpaces + 1] == " " {
            let prefix = String(repeating: " ", count: leadingSpaces)
            let rest = String(chars[(leadingSpaces + 2)...])
            return "\(prefix)• \(rest)"
        }
        return line
    }

    // MARK: - Inline Recursive Scanner

    private nonisolated static func appendSpan(
        _ text: String,
        style: DiscordMarkdownStyle,
        linkURL: URL?,
        into output: inout [DiscordMarkdownSpan]
    ) {
        guard !text.isEmpty else { return }
        if let last = output.last, last.style == style, last.linkURL == linkURL {
            output[output.count - 1] = DiscordMarkdownSpan(
                text: last.text + text,
                style: style,
                linkURL: linkURL
            )
        } else {
            output.append(DiscordMarkdownSpan(text: text, style: style, linkURL: linkURL))
        }
    }

    private nonisolated static func parseInlineChars(
        _ chars: [Character],
        start: Int,
        end: Int,
        style: DiscordMarkdownStyle,
        linkURL: URL?,
        sortedMentions: [String],
        into output: inout [DiscordMarkdownSpan]
    ) {
        var i = start
        var plainBuffer = ""

        func flushPlain() {
            if !plainBuffer.isEmpty {
                appendSpan(plainBuffer, style: style, linkURL: linkURL, into: &output)
                plainBuffer.removeAll(keepingCapacity: true)
            }
        }

        while i < end {
            let ch = chars[i]

            // 1. Backslash escape
            if ch == "\\", i + 1 < end, escapableCharacters.contains(chars[i + 1]) {
                plainBuffer.append(chars[i + 1])
                i += 2
                continue
            }

            // 2. Inline code `...` (no markdown parsing inside)
            if ch == "`", let closeIndex = findClosingBacktick(in: chars, from: i + 1, end: end) {
                flushPlain()
                let codeText = String(chars[(i + 1)..<closeIndex])
                appendSpan(codeText, style: style.union(.code), linkURL: linkURL, into: &output)
                i = closeIndex + 1
                continue
            }

            // 3. Custom Discord emoji <:name:123456> or <a:name:123456>
            if ch == "<", let emojiMatch = matchCustomEmoji(in: chars, from: i, end: end) {
                plainBuffer.append(":\(emojiMatch.name):")
                i = emojiMatch.nextIndex
                continue
            }

            // 4. Markdown link [label](url) with balanced nested brackets & parens
            if ch == "[", linkURL == nil,
               let linkMatch = matchMarkdownLink(in: chars, from: i, end: end) {
                flushPlain()
                parseInlineChars(
                    chars,
                    start: linkMatch.labelStart,
                    end: linkMatch.labelEnd,
                    style: style,
                    linkURL: linkMatch.url,
                    sortedMentions: sortedMentions,
                    into: &output
                )
                i = linkMatch.nextIndex
                continue
            }

            // 5. Bold + Italic ***...***
            if ch == "*", matchesPrefix(chars, at: i, end: end, token: "***"),
               let close = findClosingDelimiter(in: chars, from: i + 3, end: end, token: "***") {
                flushPlain()
                parseInlineChars(
                    chars,
                    start: i + 3,
                    end: close,
                    style: style.union([.bold, .italic]),
                    linkURL: linkURL,
                    sortedMentions: sortedMentions,
                    into: &output
                )
                i = close + 3
                continue
            }

            // 6. Bold **...**
            if ch == "*", matchesPrefix(chars, at: i, end: end, token: "**"),
               let close = findClosingBold(in: chars, from: i + 2, end: end) {
                flushPlain()
                parseInlineChars(
                    chars,
                    start: i + 2,
                    end: close,
                    style: style.union(.bold),
                    linkURL: linkURL,
                    sortedMentions: sortedMentions,
                    into: &output
                )
                i = close + 2
                continue
            }

            // 7. Underline __...__ (Discord underline, NOT bold)
            if ch == "_", matchesPrefix(chars, at: i, end: end, token: "__"),
               let close = findClosingDelimiter(in: chars, from: i + 2, end: end, token: "__") {
                flushPlain()
                parseInlineChars(
                    chars,
                    start: i + 2,
                    end: close,
                    style: style.union(.underline),
                    linkURL: linkURL,
                    sortedMentions: sortedMentions,
                    into: &output
                )
                i = close + 2
                continue
            }

            // 8. Strikethrough ~~...~~
            if ch == "~", matchesPrefix(chars, at: i, end: end, token: "~~"),
               let close = findClosingDelimiter(in: chars, from: i + 2, end: end, token: "~~") {
                flushPlain()
                parseInlineChars(
                    chars,
                    start: i + 2,
                    end: close,
                    style: style.union(.strikethrough),
                    linkURL: linkURL,
                    sortedMentions: sortedMentions,
                    into: &output
                )
                i = close + 2
                continue
            }

            // 9. Italic *...*
            if ch == "*", !(i + 1 < end && chars[i + 1] == "*"),
               let close = findClosingSingleAsterisk(in: chars, from: i + 1, end: end) {
                flushPlain()
                parseInlineChars(
                    chars,
                    start: i + 1,
                    end: close,
                    style: style.union(.italic),
                    linkURL: linkURL,
                    sortedMentions: sortedMentions,
                    into: &output
                )
                i = close + 1
                continue
            }

            // 10. Italic _..._ with strict word-boundary guards (never intra-word)
            if ch == "_", !(i + 1 < end && chars[i + 1] == "_"),
               isWordBoundaryBefore(chars, at: i, sliceStart: start),
               let close = findClosingWordBoundaryUnderscore(in: chars, from: i + 1, end: end) {
                flushPlain()
                parseInlineChars(
                    chars,
                    start: i + 1,
                    end: close,
                    style: style.union(.italic),
                    linkURL: linkURL,
                    sortedMentions: sortedMentions,
                    into: &output
                )
                i = close + 1
                continue
            }

            // 11. Bare HTTP/HTTPS URL
            if ch == "h", linkURL == nil,
               let urlMatch = matchBareURL(in: chars, from: i, end: end) {
                flushPlain()
                appendSpan(urlMatch.text, style: style, linkURL: urlMatch.url, into: &output)
                i = urlMatch.nextIndex
                continue
            }

            // 12. @Mention
            if ch == "@", isMentionBoundaryBefore(chars, at: i, sliceStart: start),
               let mentionMatch = matchMention(
                   in: chars,
                   from: i,
                   end: end,
                   sortedMentions: sortedMentions
               ) {
                flushPlain()
                appendSpan(
                    mentionMatch.text,
                    style: style.union(.mention),
                    linkURL: linkURL,
                    into: &output
                )
                i = mentionMatch.nextIndex
                continue
            }

            plainBuffer.append(ch)
            i += 1
        }

        flushPlain()
    }

    // MARK: - Inline Matchers

    private nonisolated static func matchesPrefix(
        _ chars: [Character],
        at index: Int,
        end: Int,
        token: String
    ) -> Bool {
        let tokenChars = Array(token)
        guard index + tokenChars.count <= end else { return false }
        for offset in 0..<tokenChars.count {
            if chars[index + offset] != tokenChars[offset] {
                return false
            }
        }
        return true
    }

    private nonisolated static func findClosingBacktick(
        in chars: [Character],
        from start: Int,
        end: Int
    ) -> Int? {
        guard start < end else { return nil }
        var i = start
        while i < end {
            if chars[i] == "`" && i > start {
                return i
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func findClosingDelimiter(
        in chars: [Character],
        from start: Int,
        end: Int,
        token: String
    ) -> Int? {
        let tokenLength = token.count
        guard start < end else { return nil }
        var i = start
        while i + tokenLength <= end {
            let ch = chars[i]
            if ch == "\\", i + 1 < end {
                i += 2
                continue
            }
            if ch == "`", let closeTick = findClosingBacktick(in: chars, from: i + 1, end: end) {
                i = closeTick + 1
                continue
            }
            if i > start && matchesPrefix(chars, at: i, end: end, token: token) {
                return i
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func findClosingBold(
        in chars: [Character],
        from start: Int,
        end: Int
    ) -> Int? {
        guard start < end else { return nil }
        var i = start
        var singleAsteriskOpen = false
        while i + 2 <= end {
            let ch = chars[i]
            if ch == "\\", i + 1 < end {
                i += 2
                continue
            }
            if ch == "`", let closeTick = findClosingBacktick(in: chars, from: i + 1, end: end) {
                i = closeTick + 1
                continue
            }
            if i > start && chars[i] == "*" && chars[i + 1] == "*" {
                if singleAsteriskOpen && i + 2 < end && chars[i + 2] == "*" {
                    return i + 1
                }
                return i
            }
            if ch == "*" {
                singleAsteriskOpen.toggle()
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func findClosingSingleAsterisk(
        in chars: [Character],
        from start: Int,
        end: Int
    ) -> Int? {
        guard start < end, !chars[start].isWhitespace else { return nil }
        var i = start
        while i < end {
            let ch = chars[i]
            if ch == "\\", i + 1 < end {
                i += 2
                continue
            }
            if ch == "`", let closeTick = findClosingBacktick(in: chars, from: i + 1, end: end) {
                i = closeTick + 1
                continue
            }
            if ch == "*" {
                if i + 1 < end && chars[i + 1] == "*" {
                    i += 2
                    continue
                }
                if i > start && !chars[i - 1].isWhitespace {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func findClosingWordBoundaryUnderscore(
        in chars: [Character],
        from start: Int,
        end: Int
    ) -> Int? {
        guard start < end, !chars[start].isWhitespace else { return nil }
        var i = start
        while i < end {
            let ch = chars[i]
            if ch == "\\", i + 1 < end {
                i += 2
                continue
            }
            if ch == "`", let closeTick = findClosingBacktick(in: chars, from: i + 1, end: end) {
                i = closeTick + 1
                continue
            }
            if ch == "_" {
                if i + 1 < end && chars[i + 1] == "_" {
                    i += 2
                    continue
                }
                if i > start && !chars[i - 1].isWhitespace && isWordBoundaryAfter(chars, at: i, sliceEnd: end) {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func isWordBoundaryBefore(
        _ chars: [Character],
        at index: Int,
        sliceStart: Int
    ) -> Bool {
        if index <= sliceStart { return true }
        let prev = chars[index - 1]
        return !prev.isLetter && !prev.isNumber && prev != "_"
    }

    private nonisolated static func isWordBoundaryAfter(
        _ chars: [Character],
        at index: Int,
        sliceEnd: Int
    ) -> Bool {
        if index + 1 >= sliceEnd { return true }
        let next = chars[index + 1]
        return !next.isLetter && !next.isNumber && next != "_"
    }

    private nonisolated static func isMentionBoundaryBefore(
        _ chars: [Character],
        at index: Int,
        sliceStart: Int
    ) -> Bool {
        if index <= sliceStart { return true }
        let prev = chars[index - 1]
        return !prev.isLetter && !prev.isNumber && prev != "@"
    }

    private nonisolated static func matchCustomEmoji(
        in chars: [Character],
        from start: Int,
        end: Int
    ) -> (name: String, nextIndex: Int)? {
        // Format: <:name:123456> or <a:name:123456>
        var i = start + 1
        guard i < end else { return nil }
        if chars[i] == "a" {
            i += 1
        }
        guard i < end, chars[i] == ":" else { return nil }
        i += 1

        let nameStart = i
        while i < end && chars[i] != ":" {
            let ch = chars[i]
            guard ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "~") else {
                return nil
            }
            i += 1
        }
        guard i > nameStart, i < end, chars[i] == ":" else { return nil }
        let name = String(chars[nameStart..<i])
        i += 1

        let idStart = i
        while i < end && chars[i] != ">" {
            guard chars[i].isASCII && chars[i].isNumber else { return nil }
            i += 1
        }
        guard i > idStart, i < end, chars[i] == ">" else { return nil }
        return (name: name, nextIndex: i + 1)
    }

    private nonisolated static func matchMarkdownLink(
        in chars: [Character],
        from start: Int,
        end: Int
    ) -> (labelStart: Int, labelEnd: Int, url: URL, nextIndex: Int)? {
        guard start < end, chars[start] == "[" else { return nil }

        // Balanced [...] scan for label (respects backslash escapes and inline code spans)
        var depth = 0
        var i = start
        var closeBracketIndex: Int? = nil
        while i < end {
            let ch = chars[i]
            if ch == "\\", i + 1 < end {
                i += 2
                continue
            }
            if ch == "`", let closeTick = findClosingBacktick(in: chars, from: i + 1, end: end) {
                i = closeTick + 1
                continue
            }
            if ch == "[" {
                depth += 1
            } else if ch == "]" {
                depth -= 1
                if depth == 0 {
                    closeBracketIndex = i
                    break
                }
            }
            i += 1
        }

        guard let labelEnd = closeBracketIndex,
              labelEnd > start + 1,
              labelEnd + 1 < end,
              chars[labelEnd + 1] == "(" else {
            return nil
        }

        // Balanced (...) scan for URL
        let urlStart = labelEnd + 2
        var parenDepth = 1
        var j = urlStart
        while j < end {
            let ch = chars[j]
            if ch == "\n" {
                return nil
            }
            if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                parenDepth -= 1
                if parenDepth == 0 {
                    let rawURL = String(chars[urlStart..<j]).trimmingCharacters(in: .whitespaces)
                    let unwrapped: String
                    if rawURL.hasPrefix("<") && rawURL.hasSuffix(">") && rawURL.count >= 2 {
                        unwrapped = String(rawURL.dropFirst().dropLast())
                    } else {
                        unwrapped = rawURL
                    }
                    guard let url = validHTTPURL(from: unwrapped) else {
                        return nil
                    }
                    return (
                        labelStart: start + 1,
                        labelEnd: labelEnd,
                        url: url,
                        nextIndex: j + 1
                    )
                }
            }
            j += 1
        }
        return nil
    }

    private nonisolated static func matchBareURL(
        in chars: [Character],
        from start: Int,
        end: Int
    ) -> (text: String, url: URL, nextIndex: Int)? {
        guard matchesPrefix(chars, at: start, end: end, token: "https://")
                || matchesPrefix(chars, at: start, end: end, token: "http://") else {
            return nil
        }

        var i = start
        while i < end {
            let ch = chars[i]
            if ch.isWhitespace || ch == "<" || ch == ">" {
                break
            }
            i += 1
        }

        var urlEnd = i
        while urlEnd > start {
            let last = chars[urlEnd - 1]
            if trailingTrimPunctuation.contains(last) {
                urlEnd -= 1
                continue
            }
            if last == ")" {
                let slice = chars[start..<urlEnd]
                let opens = slice.filter { $0 == "(" }.count
                let closes = slice.filter { $0 == ")" }.count
                if closes > opens {
                    urlEnd -= 1
                    continue
                }
            }
            if last == "]" {
                let slice = chars[start..<urlEnd]
                let opens = slice.filter { $0 == "[" }.count
                let closes = slice.filter { $0 == "]" }.count
                if closes > opens {
                    urlEnd -= 1
                    continue
                }
            }
            break
        }

        let candidate = String(chars[start..<urlEnd])
        guard let url = validHTTPURL(from: candidate) else {
            return nil
        }
        return (text: candidate, url: url, nextIndex: urlEnd)
    }

    private nonisolated static func matchMention(
        in chars: [Character],
        from start: Int,
        end: Int,
        sortedMentions: [String]
    ) -> (text: String, nextIndex: Int)? {
        let afterAt = start + 1
        guard afterAt < end else { return nil }

        // Special mentions @everyone / @here
        for special in ["everyone", "here"] {
            let specialChars = Array(special)
            if matchesPrefix(chars, at: afterAt, end: end, token: special) {
                let endIdx = afterAt + specialChars.count
                if endIdx >= end || !isMentionWordChar(chars[endIdx]) {
                    return (text: "@\(special)", nextIndex: endIdx)
                }
            }
        }

        // Longest-first exact matches from mentionNames
        for name in sortedMentions {
            let nameChars = Array(name)
            guard afterAt + nameChars.count <= end else { continue }
            var matched = true
            for offset in 0..<nameChars.count {
                if chars[afterAt + offset] != nameChars[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                let endIdx = afterAt + nameChars.count
                if endIdx >= end || !isMentionWordChar(chars[endIdx]) {
                    return (text: "@\(name)", nextIndex: endIdx)
                }
            }
        }

        // Fallback @username ([A-Za-z0-9_.-]+), stripping trailing '.'
        var i = afterAt
        while i < end {
            let ch = chars[i]
            guard ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "-") else {
                break
            }
            i += 1
        }
        while i > afterAt && chars[i - 1] == "." {
            i -= 1
        }
        guard i > afterAt else { return nil }
        return (text: String(chars[start..<i]), nextIndex: i)
    }

    private nonisolated static func isMentionWordChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private nonisolated static func validHTTPURL(from raw: String) -> URL? {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return components.url
    }
}

// MARK: - macOS 12.0+ SwiftUI Renderer

public struct DiscordMarkdownView: View {
    private static let linkBlue = Color(hex: "#3EA6FF")
    private static let mentionText = Color(hex: "#C9CDFB")
    private static let mentionBackground = Color(hex: "#5865F2").opacity(0.28)
    private static let codeBackground = Color.white.opacity(0.11)
    private static let codeText = Color.white.opacity(0.92)
    private static let hairSpace = "\u{200A}"

    public let text: String
    public let mentionNames: [String]
    public let baseFontSize: CGFloat
    public let baseTextColor: Color
    public let onOpenURL: ((URL) -> Void)?

    public init(
        text: String,
        mentionNames: [String] = [],
        baseFontSize: CGFloat = 11,
        baseTextColor: Color = Color.white.opacity(0.88),
        onOpenURL: ((URL) -> Void)? = nil
    ) {
        self.text = text
        self.mentionNames = mentionNames
        self.baseFontSize = baseFontSize
        self.baseTextColor = baseTextColor
        self.onOpenURL = onOpenURL
    }

    public var body: some View {
        let blocks = DiscordMarkdownParser.parseBlocks(text, mentionNames: mentionNames)
        Group {
            if let onOpenURL = onOpenURL {
                blocksStack(blocks)
                    .accentColor(Self.linkBlue)
                    .environment(\.openURL, OpenURLAction { url in
                        onOpenURL(url)
                        return .handled
                    })
            } else {
                blocksStack(blocks)
                    .accentColor(Self.linkBlue)
            }
        }
    }

    private func blocksStack(_ blocks: [DiscordMarkdownBlock]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block, isFirst: index == 0)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: DiscordMarkdownBlock, isFirst: Bool) -> some View {
        switch block {
        case .subtext(let spans):
            richTextView(
                spans: spans,
                fontSize: max(9.5, baseFontSize - 1.5),
                defaultColor: NotchTheme.secondaryText,
                defaultWeight: .regular,
                lineSpacing: 0
            )

        case .heading(let level, let spans):
            let size: CGFloat = level == 1 ? 13 : (level == 2 ? 12.5 : 11.5)
            let weight: Font.Weight = level <= 2 ? .bold : .semibold
            richTextView(
                spans: spans,
                fontSize: size,
                defaultColor: NotchTheme.primaryText,
                defaultWeight: weight,
                lineSpacing: 0
            )
            .padding(.top, isFirst ? 0 : 2)

        case .quote(let spans):
            HStack(alignment: .top, spacing: 6) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 2)
                richTextView(
                    spans: spans,
                    fontSize: baseFontSize,
                    defaultColor: baseTextColor,
                    defaultWeight: .regular,
                    lineSpacing: 2
                )
            }
            .fixedSize(horizontal: false, vertical: true)

        case .codeBlock(_, let code):
            Text(code)
                .font(.system(size: 10, weight: .regular, design: .monospaced))
                .foregroundColor(Self.codeText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
                )

        case .paragraph(let spans):
            richTextView(
                spans: spans,
                fontSize: baseFontSize,
                defaultColor: baseTextColor,
                defaultWeight: .regular,
                lineSpacing: 2
            )
        }
    }

    @ViewBuilder
    private func richTextView(
        spans: [DiscordMarkdownSpan],
        fontSize: CGFloat,
        defaultColor: Color,
        defaultWeight: Font.Weight,
        lineSpacing: CGFloat
    ) -> some View {
        if DiscordMarkdownParser.containsLink(in: spans) {
            let lines = DiscordMarkdownParser.splitSpansByNewline(spans)
            if lines.count <= 1 {
                singleLineRichTextView(
                    spans: spans,
                    fontSize: fontSize,
                    defaultColor: defaultColor,
                    defaultWeight: defaultWeight,
                    lineSpacing: lineSpacing
                )
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, lineSpans in
                        if lineSpans.isEmpty {
                            Text(" ")
                                .font(.system(size: fontSize, weight: defaultWeight))
                        } else {
                            singleLineRichTextView(
                                spans: lineSpans,
                                fontSize: fontSize,
                                defaultColor: defaultColor,
                                defaultWeight: defaultWeight,
                                lineSpacing: lineSpacing
                            )
                        }
                    }
                }
            }
        } else {
            Text(
                buildAttributedString(
                    from: spans,
                    fontSize: fontSize,
                    defaultColor: defaultColor,
                    defaultWeight: defaultWeight
                )
            )
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func singleLineRichTextView(
        spans: [DiscordMarkdownSpan],
        fontSize: CGFloat,
        defaultColor: Color,
        defaultWeight: Font.Weight,
        lineSpacing: CGFloat
    ) -> some View {
        let attributed = buildAttributedString(
            from: spans,
            fontSize: fontSize,
            defaultColor: defaultColor,
            defaultWeight: defaultWeight
        )
        if let singleURL = DiscordMarkdownParser.singleLinkURL(in: spans) {
            HoverableLinkTextView(
                url: singleURL,
                attributedString: attributed,
                lineSpacing: lineSpacing,
                onOpenURL: onOpenURL
            )
        } else if DiscordMarkdownParser.containsLink(in: spans) {
            Text(attributed)
                .lineSpacing(lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .pointingHandCursor(true)
        } else {
            Text(attributed)
                .lineSpacing(lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func buildAttributedString(
        from spans: [DiscordMarkdownSpan],
        fontSize: CGFloat,
        defaultColor: Color,
        defaultWeight: Font.Weight
    ) -> AttributedString {
        var combined = AttributedString()

        for span in spans {
            let isCode = span.style.contains(.code)
            let isMention = span.style.contains(.mention)
            let isBold = span.style.contains(.bold)
            let isItalic = span.style.contains(.italic)
            let isUnderline = span.style.contains(.underline)
            let isStrikethrough = span.style.contains(.strikethrough)

            let displayText: String
            if isCode || isMention {
                displayText = "\(Self.hairSpace)\(span.text)\(Self.hairSpace)"
            } else {
                displayText = span.text
            }

            var attr = AttributedString(displayText)

            let weight: Font.Weight
            if isBold {
                weight = .bold
            } else if isMention && defaultWeight == .regular {
                weight = .medium
            } else {
                weight = defaultWeight
            }

            var font: Font
            if isCode {
                font = .system(size: max(9.5, fontSize - 0.5), weight: weight, design: .monospaced)
            } else {
                font = .system(size: fontSize, weight: weight)
            }
            if isItalic {
                font = font.italic()
            }
            attr.font = font

            if let url = span.linkURL {
                attr.link = url
                attr.foregroundColor = Self.linkBlue
                if isCode {
                    attr.backgroundColor = Self.codeBackground
                }
            } else if isCode {
                attr.foregroundColor = Self.codeText
                attr.backgroundColor = Self.codeBackground
            } else if isMention {
                attr.foregroundColor = Self.mentionText
                attr.backgroundColor = Self.mentionBackground
            } else {
                attr.foregroundColor = defaultColor
            }

            if isUnderline {
                attr.underlineStyle = .single
            }
            if isStrikethrough {
                attr.strikethroughStyle = .single
            }

            combined.append(attr)
        }

        return combined
    }
}

private struct HoverableLinkTextView: View {
    let url: URL
    let attributedString: AttributedString
    let lineSpacing: CGFloat
    let onOpenURL: ((URL) -> Void)?

    @State private var isHovering = false

    private var renderedText: AttributedString {
        guard isHovering else { return attributedString }
        var copy = attributedString
        copy.underlineStyle = .single
        return copy
    }

    var body: some View {
        Button {
            if let onOpenURL = onOpenURL {
                onOpenURL(url)
            } else {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Text(renderedText)
                .lineSpacing(lineSpacing)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .pointingHandCursor(true)
        .help(url.absoluteString)
    }
}
