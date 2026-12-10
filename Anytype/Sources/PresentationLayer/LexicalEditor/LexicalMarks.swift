import BlockSync
@preconcurrency import Lexical
import Services
import UIKit

/// The marks Lexical has no format for: colours, links and mentions. A text node keeps them in its style string,
/// and this draws them and changes them.
enum LexicalMarks {
    // Middleware mark types (Anytype_Model_Block.Content.Text.Mark.TypeEnum).
    static let link = 5, textColor = 6, backgroundColor = 7, mention = 8, object = 10
    static let links: Set<Int> = [link, mention, object]
    /// Where a tap on the text should go, as the mark's key.
    static let targetKey = NSAttributedString.Key("anytypeMarkTarget")

    static func register() {
        TextNode.styleAttributes = { attributes(style: $0) }
        TextNode.isStyleSealed = { style in MarkKey.decode(style).contains { links.contains($0.type) } }
    }

    private static func attributes(style: String) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [:]
        for key in MarkKey.decode(style).sorted() {
            switch key.type {
            case textColor:
                if let color = MiddlewareColor(rawValue: key.param) { attributes[.foregroundColor] = UIColor.Dark.uiColor(from: color) }
            case backgroundColor:
                if let color = MiddlewareColor(rawValue: key.param) { attributes[.backgroundColor] = UIColor.Light.uiColor(from: color) }
            case link, mention, object:
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if key.type != mention { attributes[.foregroundColor] = UIColor.Control.accent100 }
                attributes[targetKey] = MarkKey.encode([key])
            default:
                break
            }
        }
        return attributes
    }

    /// Applies `key` over the selection, replacing any mark of `types`; a nil key just removes them. With only a
    /// caret, it applies to what's typed next. Must run inside `editor.update`.
    static func set(_ key: MarkKey?, replacing types: Set<Int>) throws {
        guard let selection = try getSelection() as? RangeSelection else { return }
        guard !selection.isCollapsed() else {
            var keys = MarkKey.decode(selection.style).filter { !types.contains($0.type) }
            if let key { keys.insert(key) }
            selection.style = MarkKey.encode(keys)
            return
        }
        try forEachSelectedSpan { block, range, content in
            let marks = Runs.setting(key, replacing: types, in: range, of: content.marks, text: content.text)
            try LexicalPageMapper.setContent(of: block, text: content.text, marks: marks)
        }
    }

    /// Bold and the like over a ranged selection, across blocks: on everywhere unless every selected character
    /// has it already. Must run inside `editor.update`.
    static func toggle(_ type: Int) throws {
        try set(isEverywhere(type) ? nil : MarkKey(type: type), replacing: [type])
    }

    /// Whether every character of a ranged selection has a mark of `type`.
    static func isEverywhere(_ type: Int) throws -> Bool {
        var spans = 0, covered = 0
        try forEachSelectedSpan(reselect: false) { _, range, content in
            spans += 1
            if isCovered(range, by: type, in: content) { covered += 1 }
        }
        return spans > 0 && covered == spans
    }

    /// Runs `apply` on each text block the selection touches, with the selected part of its text, then selects
    /// the same text again, as `apply` may replace the blocks' text nodes.
    private static func forEachSelectedSpan(
        reselect: Bool = true,
        _ apply: (BlockNode, Range<Int>, (text: String, marks: [Mark])) throws -> Void
    ) throws {
        guard let selection = try getSelection() as? RangeSelection else { return }
        let backward = try selection.isBackward()
        let start = backward ? selection.focus : selection.anchor
        let end = backward ? selection.anchor : selection.focus
        guard let first = try start.getNode().getTopLevelElement() as? BlockNode,
              let last = try end.getNode().getTopLevelElement() as? BlockNode else { return }
        let from = try LexicalPageMapper.offset(of: start, in: first)
        let to = try LexicalPageMapper.offset(of: end, in: last)
        var block: BlockNode? = first
        while let current = block {
            if !current.kind.isOpaque {
                let content = LexicalPageMapper.content(of: current)
                let range = (current.key == first.key ? from : 0)..<(current.key == last.key ? to : content.text.utf16.count)
                if !range.isEmpty { try apply(current, range, content) }
            }
            block = current.key == last.key ? nil : current.getNextSibling() as? BlockNode
        }
        if reselect { try LexicalPageMapper.select(first, from, last, to) }
    }

    private static func isCovered(_ range: Range<Int>, by type: Int, in content: (text: String, marks: [Mark])) -> Bool {
        var offset = 0
        return Runs.make(text: content.text, marks: content.marks).allSatisfy { run in
            let span = offset..<offset + run.text.utf16.count
            offset = span.upperBound
            return !span.overlaps(range) || run.text == "\n" || run.marks.contains { $0.type == type }
        }
    }

    /// Replaces the selection with `text` carrying `key`, leaving the caret after it. Must run inside `editor.update`.
    static func insert(_ text: String, mark key: MarkKey, followedBy suffix: String = "") throws {
        guard let selection = try getSelection() as? RangeSelection else { return }
        selection.style = ""
        try selection.insertText(text + suffix)
        guard let block = try selection.anchor.getNode().getTopLevelElement() as? BlockNode else { return }
        let end = try LexicalPageMapper.offset(of: selection.anchor, in: block)
        let content = LexicalPageMapper.content(of: block)
        let start = end - suffix.utf16.count - text.utf16.count
        guard start >= 0 else { return }
        let marks = Runs.setting(key, replacing: links, in: start..<(end - suffix.utf16.count), of: content.marks, text: content.text)
        try LexicalPageMapper.setContent(of: block, text: content.text, marks: marks)
        try LexicalPageMapper.select(block, end, block, end)
    }
}
