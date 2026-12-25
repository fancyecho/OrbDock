import Foundation

/// Release notes as they are meant to be read, from the Markdown they are written in.
///
/// Only what release notes use is understood: headings, lists, quotes, code and paragraphs, with
/// SwiftUI's own inline Markdown (bold, code, links) inside them. Anything else stays plain text.
struct ReleaseNotes: Equatable {
    /// A heading and all that follows it. Notes that begin without one start with an untitled section.
    struct Section: Equatable {
        /// The emoji a heading opens with, set apart so it can be drawn as the section's icon.
        var emoji: String?
        var title: String?
        var blocks: [Block] = []
    }

    enum Block: Equatable {
        case paragraph(String)
        /// `marker` is the number of an ordered item; nil for a bullet.
        case item(String, marker: String?, level: Int)
        /// A quote: a remark on the side.
        case remark(String)
        case code(String)
    }

    private(set) var sections: [Section] = []

    init(markdown: String) {
        var code: [String]?
        for line in Self.withoutComments(markdown).components(separatedBy: .newlines) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") {
                if let lines = code {
                    append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else {
                read(text, indent: line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) })
            }
        }
        if let code, !code.isEmpty { append(.code(code.joined(separator: "\n"))) }
        sections.removeAll { $0.title == nil && $0.blocks.isEmpty }
    }

    var isEmpty: Bool { sections.isEmpty }

    // MARK: Reading

    /// Whether the last line can still be continued by the next one.
    private var isOpen = false

    private mutating func read(_ text: String, indent: Int) {
        if text.isEmpty || text.isRule {
            isOpen = false
        } else if let heading = text.wholeMatch(of: #/#{1,6}\s+(.*?)\s*#*/#) {
            let (emoji, title) = Self.splitEmoji(from: String(heading.1))
            sections.append(Section(emoji: emoji, title: title))
            isOpen = false
        } else if let item = text.wholeMatch(of: #/[-*+]\s+(?:\[[ xX]\]\s+)?(.*)/#) {
            append(.item(String(item.1), marker: nil, level: Self.level(ofIndent: indent)))
        } else if let item = text.wholeMatch(of: #/(\d{1,3})[.)]\s+(.*)/#) {
            append(.item(String(item.2), marker: String(item.1), level: Self.level(ofIndent: indent)))
        } else if let quote = text.wholeMatch(of: #/>\s?(.*)/#) {
            extend(with: String(quote.1).trimmingCharacters(in: .whitespaces), asRemark: true)
        } else {
            extend(with: text, asRemark: false)
        }
    }

    private mutating func append(_ block: Block) {
        if sections.isEmpty { sections.append(Section()) }
        sections[sections.count - 1].blocks.append(block)
        isOpen = true
    }

    /// GitHub keeps the line breaks of a release as they were typed, so these do too.
    private mutating func extend(with text: String, asRemark: Bool) {
        let text = Self.withoutImages(text)
        guard !text.isEmpty else { return }
        guard isOpen, let last = sections.last?.blocks.last else {
            append(asRemark ? .remark(text) : .paragraph(text))
            return
        }
        let joined: Block
        switch last {
        case .remark(let start) where asRemark: joined = .remark(start + "\n" + text)
        case .paragraph(let start) where !asRemark: joined = .paragraph(start + "\n" + text)
        case .item(let start, let marker, let level) where !asRemark: joined = .item(start + "\n" + text, marker: marker, level: level)
        default:
            append(asRemark ? .remark(text) : .paragraph(text))
            return
        }
        sections[sections.count - 1].blocks[sections[sections.count - 1].blocks.count - 1] = joined
    }

    private static func level(ofIndent indent: Int) -> Int { min(indent / 2, 2) }

    private static func withoutComments(_ markdown: String) -> String {
        markdown.replacing(#/<!--(?s:.*?)-->/#, with: "")
    }

    private static func withoutImages(_ text: String) -> String {
        text.replacing(#/!\[[^\]]*\]\([^)]*\)/#, with: "").trimmingCharacters(in: .whitespaces)
    }

    static func splitEmoji(from title: String) -> (emoji: String?, title: String) {
        guard let first = title.first, first.isEmoji else { return (nil, title) }
        return (String(first), title.dropFirst().trimmingCharacters(in: .whitespaces))
    }

    // MARK: Inline

    /// Bold, code and links within a line.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private extension String {
    /// A line drawn across: three or more of the same mark.
    var isRule: Bool {
        let marks = filter { $0 != " " }
        guard marks.count >= 3, let mark = marks.first, "-*_".contains(mark) else { return false }
        return marks.allSatisfy { $0 == mark }
    }
}

private extension Character {
    /// Digits and a few signs count as emoji to Unicode, but only ones past the early symbol blocks
    /// are pictures by themselves.
    var isEmoji: Bool {
        guard let scalar = unicodeScalars.first, scalar.properties.isEmoji else { return false }
        return scalar.properties.isEmojiPresentation || scalar.value > 0x238C || unicodeScalars.contains { $0.value == 0xFE0F }
    }
}
