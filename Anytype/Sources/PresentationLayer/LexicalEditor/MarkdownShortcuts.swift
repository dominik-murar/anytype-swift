import BlockSync
@preconcurrency import Lexical
import Services

/// Markdown typed as you go. At a block's start, `## ` makes a heading, `- ` a bullet, `1. ` a numbered item,
/// `[] ` a checkbox and so on (the old editor's set). Inside the text, closing `**bold**`, `*italic*`,
/// `__underline__`, `~~strike~~` or `` `code` `` turns it into that format.
enum MarkdownShortcuts {
    static func register(on editor: Editor) {
        _ = editor.registerCommand(type: .insertText, listener: { [weak editor] payload in
            // Mid-composition the typed text replaces marked text, which this doesn't see.
            guard let typed = payload as? String, typed.count == 1, editor?.isComposing() == false else { return false }
            return (try? apply(typed)) ?? false
        }, priority: .High)
    }

    private static func apply(_ typed: String) throws -> Bool {
        guard let selection = try getSelection() as? RangeSelection, selection.isCollapsed(),
              let block = try selection.anchor.getNode().getTopLevelElement() as? BlockNode,
              let style = block.textStyle, style != .code else { return false }
        let caret = try LexicalPageMapper.offset(of: selection.anchor, in: block)
        let content = LexicalPageMapper.content(of: block)
        let before = String(decoding: Array(content.text.utf16)[..<caret], as: UTF16.self)
        if typed == " " {
            return try applyBlockShortcut(before, in: block, content: content)
        }
        return try applyInlineShortcut(before + typed, caret: caret, in: block, content: content)
    }

    // MARK: Block

    private enum BlockShortcut {
        case style(BlockText.Style, checked: Bool = false)
        case divider
    }

    // Typographic variants are what the keyboard's smart punctuation makes of quotes and dashes.
    private static let blockShortcuts: [String: BlockShortcut] = {
        var shortcuts: [String: BlockShortcut] = [
            "#": .style(.header), "##": .style(.header2), "###": .style(.header3),
            "#>": .style(.toggleHeader), "##>": .style(.toggleHeader2), "###>": .style(.toggleHeader3),
            "[]": .style(.checkbox), "[ ]": .style(.checkbox), "[x]": .style(.checkbox, checked: true), "[X]": .style(.checkbox, checked: true),
            ">": .style(.toggle),
            "---": .divider, "—-": .divider,
        ]
        for prefix in ["-", "*", "+", "•"] { shortcuts[prefix] = .style(.bulleted) }
        for prefix in ["\"", "'", "“", "‘", "«"] { shortcuts[prefix] = .style(.quote) }
        for prefix in ["```", "\"\"\"", "'''"] { shortcuts[prefix] = .style(.code) }
        return shortcuts
    }()

    private static func blockShortcut(for prefix: String) -> BlockShortcut? {
        if let shortcut = blockShortcuts[prefix] { return shortcut }
        // Any number starts a numbered list; the list counts from one anyway.
        guard let last = prefix.last, last == "." || last == ")", !prefix.dropLast().isEmpty,
              prefix.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return .style(.numbered)
    }

    /// The space after a shortcut is swallowed and the shortcut removed; the rest of the block's text stays.
    private static func applyBlockShortcut(_ prefix: String, in block: BlockNode, content: (text: String, marks: [Mark])) throws -> Bool {
        guard let shortcut = blockShortcut(for: prefix) else { return false }
        let removed = 0..<prefix.utf16.count
        try LexicalPageMapper.setContent(of: block, text: deleting(removed, from: content.text), marks: deleting(removed, from: content.marks))
        switch shortcut {
        case let .style(style, checked):
            try block.setKind(.text(style: style.raw))
            try block.setChecked(checked)
            try LexicalPageMapper.select(block, 0, block, 0)
        case .divider:
            try insertDivider(above: block)
        }
        return true
    }

    /// An empty block becomes the divider; one with text keeps it and gets the divider above.
    private static func insertDivider(above block: BlockNode) throws {
        try LexicalPageMapper.select(block, 0, block, 0)
        guard !block.isEmpty() else {
            try BlockCommands.insertCard(.divider(BlockDivider(style: .line)))
            return
        }
        let tag = BlockContent.divider(BlockDivider(style: .line)).lexicalTag
        let card = BlockNode(blockId: BlockIdGenerator.mint(), kind: .opaque(tag: tag))
        try card.append([BlockCardNode(blockId: card.blockId, tag: tag)])
        _ = try block.insertBefore(nodeToInsert: card)
        _ = try card.setIndent(block.getIndent())
    }

    // MARK: Inline

    // Middleware mark types (Anytype_Model_Block.Content.Text.Mark.TypeEnum). Longer delimiters first.
    private static let inlineShortcuts: [(delimiter: String, markType: Int)] = [
        ("**", 3), ("__", 4), ("~~", 0), ("*", 2), ("_", 2), ("`", 1),
    ]

    /// `typedText` is the block's text up to the caret plus the character being typed, which closes the span.
    private static func applyInlineShortcut(_ typedText: String, caret: Int, in block: BlockNode, content: (text: String, marks: [Mark])) throws -> Bool {
        for (delimiter, markType) in inlineShortcuts where typedText.hasSuffix(delimiter) {
            let body = String(typedText.dropLast(delimiter.count))
            guard let span = span(closedBy: delimiter, in: body) else { continue }
            // The closing delimiter's last character is swallowed; the rest of it is already in the text.
            let closing = caret - (delimiter.utf16.count - 1)..<caret
            let opening = span.lowerBound - delimiter.utf16.count..<span.lowerBound
            let text = deleting(opening, from: deleting(closing, from: content.text))
            let shifted = span.lowerBound - opening.count..<span.upperBound - opening.count
            let kept = deleting(opening, from: deleting(closing, from: content.marks))
            let marks = Runs.setting(MarkKey(type: markType), replacing: [markType], in: shifted, of: kept, text: text)
            try LexicalPageMapper.setContent(of: block, text: text, marks: marks)
            try LexicalPageMapper.select(block, shifted.upperBound, block, shifted.upperBound)
            // What's typed next is plain again.
            if let selection = try getSelection() as? RangeSelection {
                selection.format = TextFormat()
                selection.style = ""
            }
            return true
        }
        return false
    }

    /// The UTF-16 range of the text between the last `delimiter` in `body` and its end. Like Markdown, the text
    /// can't start or end with a space, and the opening delimiter must start a word, so `snake_case_names` stay.
    private static func span(closedBy delimiter: String, in body: String) -> Range<Int>? {
        guard let open = body.range(of: delimiter, options: .backwards) else { return nil }
        let inner = body[open.upperBound...]
        let mark = delimiter.first!
        guard let first = inner.first, let last = inner.last,
              !first.isWhitespace, !last.isWhitespace, first != mark, last != mark, !inner.contains("\n") else { return nil }
        if open.lowerBound > body.startIndex {
            let previous = body[body.index(before: open.lowerBound)]
            guard previous != mark, !previous.isLetter, !previous.isNumber else { return nil }
        }
        let start = body.utf16.distance(from: body.startIndex, to: open.upperBound)
        return start..<body.utf16.count
    }

    // MARK: Editing text and marks

    private static func deleting(_ range: Range<Int>, from text: String) -> String {
        var units = Array(text.utf16)
        units.removeSubrange(range)
        return String(decoding: units, as: UTF16.self)
    }

    private static func deleting(_ range: Range<Int>, from marks: [Mark]) -> [Mark] {
        func shifted(_ offset: Int) -> Int {
            offset <= range.lowerBound ? offset : max(range.lowerBound, offset - range.count)
        }
        return marks.compactMap { mark in
            let moved = shifted(mark.range.lowerBound)..<shifted(mark.range.upperBound)
            return moved.isEmpty ? nil : Mark(key: mark.key, range: moved)
        }
    }
}
