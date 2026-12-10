import BlockSync
@preconcurrency import Lexical
import Services

/// The block-editor rules on top of Lexical: every top-level node is a block with an id, non-text blocks stay
/// locked, and Enter and backspace behave the way block editors do.
enum EditingRules {
    /// The rules live as long as the editor, so their removal handlers aren't kept.
    /// `toTitle` moves the caret up into the page title, which lives outside Lexical.
    static func register(on editor: Editor, toTitle: @escaping () -> Void) {
        _ = editor.addNodeTransform(nodeType: .paragraph, transform: adoptParagraph)
        _ = editor.addNodeTransform(nodeType: BlockNode.nodeType, transform: checkBlock)
        for command: CommandType in [.insertText, .insertParagraph, .paste, .cut, .deleteCharacter, .deleteWord, .deleteLine] {
            _ = editor.registerCommand(type: command, listener: { _ in (try? BlockFolding.reveal()) ?? false }, priority: .Critical)
        }
        for command: CommandType in [.insertText, .insertParagraph, .paste] {
            _ = editor.registerCommand(type: command, listener: { _ in
                try? startFirstBlock()
                return false
            }, priority: .Critical)
        }
        _ = editor.registerCommand(type: .insertText, listener: { handleEnter($0) }, priority: .High)
        _ = editor.registerCommand(type: .insertParagraph, listener: { _ in handleEnter("\n") }, priority: .High)
        _ = editor.registerCommand(type: .deleteCharacter, listener: { _ in handleBackspace(toTitle: toTitle) }, priority: .High)
    }

    /// Typed into a page with no blocks, Lexical wraps the first character in a paragraph and leaves the caret before it.
    /// So the block is made first, and the command goes on to fill it.
    private static func startFirstBlock() throws {
        guard let root = getRoot(), root.getChildrenSize() == 0 else { return }
        let block = BlockNode(blockId: BlockIdGenerator.mint(), kind: BlockNode.textKind)
        try root.append([block])
        _ = try block.selectStart()
    }

    // MARK: Transforms

    /// Lexical makes plain paragraphs when pasting several lines. Each becomes a text block with a new id.
    private static func adoptParagraph(_ node: Node) throws {
        guard let paragraph = node as? ParagraphNode, paragraph.isAttached(), isRootNode(node: paragraph.getParent()) else { return }
        let indent = paragraph.getIndent()
        let block = BlockNode(blockId: BlockIdGenerator.mint(), kind: BlockNode.textKind)
        _ = try paragraph.replace(replaceWith: block, includeChildren: true)
        _ = try block.setIndent(indent)
    }

    private static func checkBlock(_ node: Node) throws {
        guard let block = node as? BlockNode, block.isAttached() else { return }
        if block.blockId.isEmpty {
            // A copy from Lexical's own copy and paste gets new ids. A non-text block that can't be recreated is dropped.
            guard canRecreate(block.kind) else {
                try block.remove()
                return
            }
            try adoptCopy(block)
        }
        if block.kind.isOpaque {
            try lockOpaque(block)
        }
        if block.isAttached() {
            try BlockFolding.unfoldIfOutgrown(around: block)
        }
    }

    private static func adoptCopy(_ block: BlockNode) throws {
        try block.setBlockId(BlockIdGenerator.mint())
        for case let card as BlockCardNode in block.getChildren() {
            try card.setBlockId(block.blockId)
        }
        let folded = block.folded.filter { canRecreate($0.kind) }.map {
            FlatBlock(
                id: BlockIdGenerator.mint(), depth: $0.depth, kind: $0.kind, text: $0.text, marks: $0.marks,
                checked: $0.checked, color: $0.color, background: $0.background
            )
        }
        try block.setFolded(folded)
    }

    private static func canRecreate(_ kind: FlatBlock.Kind) -> Bool {
        guard case let .opaque(tag) = kind else { return true }
        return BlockContent(lexicalTag: tag) != nil
    }

    /// A non-text block holds only its card. Text that lands in it moves to a new text block below it,
    /// and if the card was deleted, so is the block.
    private static func lockOpaque(_ block: BlockNode) throws {
        let children = block.getChildren()
        let strays = children.filter { !($0 is BlockCardNode) }
        if !strays.isEmpty {
            let next = BlockNode(blockId: BlockIdGenerator.mint(), kind: BlockNode.textKind)
            _ = try block.insertAfter(nodeToInsert: next)
            _ = try next.setIndent(block.getIndent())
            try next.append(strays)
        }
        if !children.contains(where: { $0 is BlockCardNode }) {
            try block.remove()
        }
    }

    // MARK: Enter

    private static func handleEnter(_ payload: Any?) -> Bool {
        guard let text = payload as? String, text == "\n" || text == "\u{2029}",
              let selection = try? getSelection() as? RangeSelection else { return false }
        do {
            // Enter over a selection replaces it, then acts as Enter at that point.
            if !selection.isCollapsed() {
                try selection.insertText("")
            }
            guard let element = try selection.anchor.getNode().getTopLevelElement() else { return false }
            if let block = element as? BlockNode, block.isEmpty(), block.textStyle?.continuesOnEnter == true {
                try endList(block)
                return true
            }
        } catch {
            return false
        }
        return false
    }

    /// Return in the title goes to the first body block, adding an empty one unless it's already there.
    /// Must run inside `editor.update`.
    static func enterBodyFromTitle() throws {
        guard let root = getRoot() else { return }
        if let first = root.getFirstChild() as? BlockNode, first.isEmpty(), !first.kind.isOpaque {
            _ = try first.selectStart()
            return
        }
        let block = BlockNode(blockId: BlockIdGenerator.mint(), kind: BlockNode.textKind)
        if let first = root.getFirstChild() {
            _ = try first.insertBefore(nodeToInsert: block)
        } else {
            try root.append([block])
        }
        _ = try block.selectStart()
    }

    /// Enter on an empty list item ends the list: it outdents first, then becomes plain text.
    private static func endList(_ block: BlockNode) throws {
        if block.getIndent() > 0 {
            _ = try block.setIndent(block.getIndent() - 1)
        } else {
            try block.setKind(BlockNode.textKind)
        }
    }

    // MARK: Backspace

    private static func handleBackspace(toTitle: () -> Void) -> Bool {
        guard let selection = try? getSelection() as? RangeSelection, selection.isCollapsed(),
              let block = blockAtStart(selection) else { return false }
        return (try? backspaceAtStart(of: block, toTitle: toTitle)) ?? false
    }

    /// Backspace at the start of a block, checked in order: a styled block turns into text, an indented one
    /// outdents, the first block hands the caret to the title, and nothing merges into a non-text block. Otherwise
    /// Lexical merges the block into the one above, which keeps the upper block's id.
    private static func backspaceAtStart(of block: BlockNode, toTitle: () -> Void) throws -> Bool {
        let previous = block.getPreviousSibling() as? ElementNode
        if block.kind.isOpaque {
            _ = try previous?.selectEnd()
            return true
        }
        if let style = block.textStyle, style != .text {
            try block.setKind(BlockNode.textKind)
            return true
        }
        if block.getIndent() > 0 {
            _ = try block.setIndent(block.getIndent() - 1)
            return true
        }
        guard let previous else {
            // The title is a separate field, so nothing merges into it: an empty first block goes away.
            if block.isEmpty(), let next = block.getNextSibling() as? ElementNode {
                try block.remove()
                _ = try next.selectStart()
            }
            toTitle()
            return true
        }
        guard (previous as? BlockNode)?.kind.isOpaque == true else { return false }
        // Onto a non-text block: an empty block goes away, otherwise the caret just moves up. The next backspace
        // then deletes the non-text block.
        if block.isEmpty() {
            try block.remove()
        }
        _ = try previous.selectEnd()
        return true
    }

    /// The block whose very start the caret is at.
    static func blockAtStart(_ selection: RangeSelection) -> BlockNode? {
        let anchor = selection.anchor
        guard anchor.offset == 0, let node = try? anchor.getNode() else { return nil }
        if let block = node as? BlockNode { return block }
        guard node.getPreviousSibling() == nil else { return nil }
        return node.getParent() as? BlockNode
    }
}
