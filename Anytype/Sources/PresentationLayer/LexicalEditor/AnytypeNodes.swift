import BlockSync
@preconcurrency import Lexical
import Services
import UIKit

/// One Anytype body block as a top-level Lexical element. Its indent is the block's depth.
final class BlockNode: ElementNode {
    static let nodeType = NodeType(rawValue: "anytypeBlock")
    static let textKind = FlatBlock.Kind.text(style: BlockText.Style.text.raw)

    // A copy made by Lexical's own copy and paste is decoded without its id, so it can't duplicate the original.
    private(set) var blockId: String
    private(set) var kind: FlatBlock.Kind
    private(set) var checked: Bool
    /// The whole block's text and background colours, as middleware colour names.
    private(set) var color: String?
    private(set) var background: String?
    /// The blocks folded away under this one. They are part of the page, just not of the editor's text.
    private(set) var folded: [FlatBlock] = []

    init(
        blockId: String, kind: FlatBlock.Kind, checked: Bool = false, color: String? = nil, background: String? = nil,
        key: NodeKey? = nil
    ) {
        self.blockId = blockId
        self.kind = kind
        self.checked = checked
        self.color = color
        self.background = background
        super.init(key)
    }

    required init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let style = try container.decodeIfPresent(Int.self, forKey: .style)
        let tag = try container.decodeIfPresent(String.self, forKey: .tag) ?? "block"
        blockId = ""
        kind = style.map { .text(style: $0) } ?? .opaque(tag: tag)
        checked = try container.decodeIfPresent(Bool.self, forKey: .checked) ?? false
        color = try container.decodeIfPresent(String.self, forKey: .color)
        background = try container.decodeIfPresent(String.self, forKey: .background)
        folded = try container.decodeIfPresent([FlatBlock].self, forKey: .folded) ?? []
        try super.init(from: decoder)
    }

    override func encode(to encoder: any Encoder) throws {
        try super.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch kind {
        case let .text(style): try container.encode(style, forKey: .style)
        case let .opaque(tag): try container.encode(tag, forKey: .tag)
        }
        try container.encode(checked, forKey: .checked)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encodeIfPresent(background, forKey: .background)
        if !folded.isEmpty {
            try container.encode(folded, forKey: .folded)
        }
    }

    override class func getType() -> NodeType { nodeType }

    override func clone() -> Self {
        let copy = Self(blockId: blockId, kind: kind, checked: checked, color: color, background: background, key: key)
        copy.folded = folded
        return copy
    }

    var textStyle: BlockText.Style? {
        guard case let .text(raw) = getLatest().kind else { return nil }
        return BlockText.Style(raw: raw)
    }

    func setBlockId(_ id: String) throws { try getWritable().blockId = id }
    func setKind(_ kind: FlatBlock.Kind) throws { try getWritable().kind = kind }
    func setChecked(_ checked: Bool) throws { try getWritable().checked = checked }
    func setFolded(_ folded: [FlatBlock]) throws { try getWritable().folded = folded }
    func setColor(_ color: String?) throws { try getWritable().color = color }
    func setBackground(_ background: String?) throws { try getWritable().background = background }

    override func getAttributedStringAttributes(theme: Theme) -> [NSAttributedString.Key: Any] {
        BlockAppearance.attributes(
            kind: kind, checked: checked, color: color, background: background, blockId: blockId, noteFont: theme.writingFont
        )
    }

    /// Enter: lists continue (a new checkbox starts unticked); headings, quotes and callouts continue as text.
    override func insertNewAfter(selection: RangeSelection?) throws -> Node? {
        let next = BlockNode(blockId: BlockIdGenerator.mint(), kind: continuationKind)
        _ = try insertAfter(nodeToInsert: next)
        _ = try next.setIndent(getIndent())
        return next
    }

    // A legacy toggle looks like a bullet, so the next item is a real one.
    private var continuationKind: FlatBlock.Kind {
        guard let style = textStyle, style.continuesOnEnter else { return Self.textKind }
        return .text(style: (style == .toggle ? .bulleted : style).raw)
    }

    private enum CodingKeys: String, CodingKey {
        case style = "anytypeStyle"
        case checked = "anytypeChecked"
        case tag = "anytypeTag"
        case folded = "anytypeFolded"
        case color = "anytypeColor"
        case background = "anytypeBackground"
    }
}

/// The page title: always the first node, only ever sends its text.
final class TitleNode: ElementNode {
    static let nodeType = NodeType(rawValue: "anytypeTitle")

    private(set) var blockId: String

    init(blockId: String, key: NodeKey? = nil) {
        self.blockId = blockId
        super.init(key)
    }

    required init(from decoder: any Decoder) throws {
        blockId = ""
        try super.init(from: decoder)
    }

    override class func getType() -> NodeType { nodeType }

    override func clone() -> Self {
        Self(blockId: blockId, key: key)
    }

    override func getAttributedStringAttributes(theme: Theme) -> [NSAttributedString.Key: Any] {
        BlockAppearance.titleAttributes(noteFont: theme.writingFont)
    }
}

private extension Theme {
    var writingFont: NoteFont { (self as? NoteTheme)?.noteFont ?? .standard }
}

extension BlockText.Style {
    var continuesOnEnter: Bool {
        switch self {
        case .bulleted, .numbered, .checkbox, .toggle: true
        default: false
        }
    }
}
