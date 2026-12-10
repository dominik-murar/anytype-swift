import Foundation
import BlockSync
import Lexical
import Services

/// What the toolbar and taps do to the page. Each is one editor update, so it undoes and syncs as one step.
enum BlockCommands {

    /// Moves the selected blocks, and the blocks nested under them, one level in or out.
    /// A block can only go in under a text block directly above it, so the tree stays valid.
    static func indent(_ delta: Int, in editor: Editor) {
        try? editor.update {
            let selected = Set(selectedBlocks().map(\.key))
            let all = (getRoot()?.getChildren() ?? []).compactMap { $0 as? BlockNode }
            var moved: Set<NodeKey> = []
            for (index, block) in all.enumerated() where selected.contains(block.key) && !moved.contains(block.key) {
                guard canShift(block, by: delta, above: index > 0 ? all[index - 1] : nil) else { continue }
                let depth = block.getIndent()
                let nested = all[(index + 1)...].prefix { $0.getIndent() > depth }
                for node in [block] + nested {
                    _ = try node.setIndent(node.getIndent() + delta)
                    // The hidden blocks move in or out with their owner.
                    if !node.folded.isEmpty {
                        try node.setFolded(node.folded.map { var hidden = $0; hidden.depth += delta; return hidden })
                    }
                    moved.insert(node.key)
                }
            }
        }
    }

    /// Moves the blocks the selection touches, with the blocks nested under them, past their neighbour at the
    /// same level. At the first or last child of a parent they stay put.
    static func move(_ direction: Int, in editor: Editor) {
        try? editor.update {
            let touched = selectedBlocks()
            let all = (getRoot()?.getChildren() ?? []).compactMap { $0 as? BlockNode }
            guard let index = all.firstIndex(where: { $0.key == touched.first?.key }),
                  let lastIndex = all.firstIndex(where: { $0.key == touched.last?.key }) else { return }
            let unit = all[index..<(lastIndex + nestedRun(all, at: lastIndex).count)]
            let depth = unit.map { $0.getIndent() }.min() ?? 0
            let caret = LexicalPageMapper.caret()
            // Moving keeps the text nodes, so a highlighted range can be put back as it was.
            let range = (try getSelection() as? RangeSelection).flatMap { $0.isCollapsed() ? nil : $0.clone() as? RangeSelection }
            if direction < 0 {
                guard let previous = all[..<index].last(where: { $0.getIndent() <= depth }), previous.getIndent() == depth else { return }
                for node in unit { _ = try previous.insertBefore(nodeToInsert: node) }
            } else {
                let next = index + unit.count
                guard next < all.count, all[next].getIndent() == depth, var anchor = nestedRun(all, at: next).last else { return }
                for node in unit {
                    _ = try anchor.insertAfter(nodeToInsert: node)
                    anchor = node
                }
            }
            if let range {
                range.dirty = true
                getActiveEditorState()?.selection = range
            } else if let caret {
                try LexicalPageMapper.restore(caret)
            }
        }
    }

    /// Moves the text in `range` to `location` (both in the rendered `text`), marks and whole blocks included.
    /// Whichever end lies later is edited first, so the other stays where it was.
    static func moveText(_ range: NSRange, to location: Int, in text: String, editor: Editor) {
        let spacing = SmartSpacing(moving: range, to: location, in: text as NSString)
        try? editor.update {
            guard let state = getActiveEditorState(), let current = try getSelection() as? RangeSelection,
                  let source = current.clone() as? RangeSelection, let target = current.clone() as? RangeSelection else { return }
            try source.applySelectionRange(range, affinity: .forward)
            let data = try JSONEncoder().encode(generateArrayFromSelectedNodes(editor: editor, selection: source).nodes)
            let nodes = try JSONDecoder().decode(SerializedNodeArray.self, from: data).nodeArray
            try source.applySelectionRange(spacing.removed, affinity: .forward)
            try target.applySelectionRange(NSRange(location: location, length: 0), affinity: .backward)
            let point = target.anchor
            var landed: Node?
            let remove = { state.selection = source; try source.insertText("") }
            // Text from inside one block comes as bare pieces; Lexical's paste would wrap them in a stock paragraph.
            let isInline = nodes.allSatisfy { $0 is TextNode || $0 is LineBreakNode || ($0 as? ElementNode)?.isInline() == true }
            let insert = {
                if isInline {
                    let pieces = [spacing.before, spacing.after].map { $0.isEmpty ? nil : TextNode(text: $0) }
                    landed = try insertInline([pieces[0]].compactMap { $0 } + nodes + [pieces[1]].compactMap { $0 }, at: point)
                } else {
                    state.selection = target
                    try insertGeneratedNodes(editor: editor, nodes: nodes, selection: target)
                }
            }
            if location > NSMaxRange(range) {
                try insert()
                try remove()
            } else {
                try remove()
                try insert()
            }
            if let landed = landed as? TextNode {
                _ = try landed.select(anchorOffset: landed.getTextPartSize(), focusOffset: landed.getTextPartSize())
            } else {
                target.dirty = true
                state.selection = target
            }
        }
    }

    /// Puts `nodes` at `point`, splitting the text there, and returns the last of them.
    private static func insertInline(_ nodes: [Node], at point: Point) throws -> Node? {
        guard let first = nodes.first else { return nil }
        let node = try point.getNode()
        if let text = node as? TextNode {
            if point.offset == 0 {
                _ = try text.insertBefore(nodeToInsert: first)
            } else {
                let left = point.offset < text.getTextPartSize() ? try text.splitText(splitOffsets: [point.offset])[0] : text
                _ = try left.insertAfter(nodeToInsert: first)
            }
        } else if let element = node as? ElementNode {
            if let next = element.getChildAtIndex(index: point.offset) {
                _ = try next.insertBefore(nodeToInsert: first)
            } else {
                try element.append([first])
            }
        } else {
            return nil
        }
        var last = first
        for next in nodes.dropFirst() {
            _ = try last.insertAfter(nodeToInsert: next)
            last = next
        }
        return last
    }

    static func setStyle(_ style: BlockText.Style, in editor: Editor) {
        try? editor.update {
            for block in selectedBlocks() where !block.kind.isOpaque {
                try block.setKind(.text(style: style.raw))
            }
        }
    }

    /// Deletes the caret's block; the caret goes to the end of the block above, or the title for the first one.
    /// Blocks nested under it move up a level, as when it's backspaced away.
    static func deleteBlock(in editor: Editor) {
        try? editor.update {
            guard let block = selectedBlocks().first else { return }
            try BlockFolding.unfold(block)
            let previous = block.getPreviousSibling() as? ElementNode
            try block.remove()
            _ = try previous?.selectEnd()
        }
    }

    /// The title has no formatting, so it's left alone.
    static func toggleFormat(_ format: TextFormatType, in editor: Editor) {
        try? editor.update {
            guard let selection = try getSelection() as? RangeSelection,
                  try selection.anchor.getNode().getTopLevelElement() is BlockNode else { return }
            // Lexical's own toggle follows the first selected run and slips across blocks.
            if !selection.isCollapsed(), let type = MarkFormat.type(of: format) {
                try LexicalMarks.toggle(type)
            } else {
                editor.dispatchCommand(type: .formatText, payload: format)
            }
        }
    }

    static func toggleChecked(blockId: String, in editor: Editor) {
        try? editor.update {
            guard let block = getRoot()?.getChildren().first(where: { ($0 as? BlockNode)?.blockId == blockId }) as? BlockNode else { return }
            try block.setChecked(!block.checked)
        }
    }

    /// Puts a non-text block at the caret: in place of an empty block, otherwise below it. The caret goes to the
    /// text block under it, adding one if needed. Must run inside `editor.update`.
    static func insertCard(_ content: BlockContent) throws {
        guard let selection = try getSelection() as? RangeSelection,
              let current = try selection.anchor.getNode().getTopLevelElement() else { return }
        let tag = content.lexicalTag
        let card = BlockNode(blockId: BlockIdGenerator.mint(), kind: .opaque(tag: tag))
        try card.append([BlockCardNode(blockId: card.blockId, tag: tag)])
        _ = try current.insertAfter(nodeToInsert: card)
        _ = try card.setIndent(current.getIndent())
        if let block = current as? BlockNode, !block.kind.isOpaque, block.isEmpty(), block.folded.isEmpty {
            try block.remove()
        }
        if let next = card.getNextSibling() as? BlockNode, !next.kind.isOpaque, next.isEmpty() {
            _ = try next.selectStart()
            return
        }
        let next = BlockNode(blockId: BlockIdGenerator.mint(), kind: BlockNode.textKind)
        _ = try card.insertAfter(nodeToInsert: next)
        _ = try next.setIndent(card.getIndent())
        _ = try next.selectStart()
    }

    // MARK: Selected blocks

    /// Moves the blocks, each with the blocks nested under it, to just above `target`, or to the end of the page.
    /// They land at the target's depth, keeping their own nesting.
    static func moveBlocks(_ ids: Set<String>, before targetId: String?, in editor: Editor) {
        try? editor.update {
            let all = topLevelBlocks()
            let moving = units(of: ids, in: all)
            let movingKeys = Set(moving.joined().map(\.key))
            let target = targetId.flatMap { id in all.first { $0.blockId == id } }
            guard !moving.isEmpty, !(target.map { movingKeys.contains($0.key) } ?? false) else { return }
            let depth = target?.getIndent() ?? 0
            for unit in moving {
                let shift = depth - (unit.first?.getIndent() ?? depth)
                for node in unit {
                    try shiftDepth(of: node, by: shift)
                    if let target {
                        _ = try target.insertBefore(nodeToInsert: node)
                    } else {
                        try getRoot()?.append([node])
                    }
                }
            }
        }
    }

    /// Deletes the blocks and everything nested or folded under them.
    static func deleteBlocks(_ ids: Set<String>, in editor: Editor) {
        try? editor.update {
            for node in units(of: ids, in: topLevelBlocks()).joined() {
                try node.remove()
            }
        }
    }

    /// Puts a copy of the blocks, with what's nested and folded under them, below the last of them. The copies are
    /// decoded like a paste, so the editing rules give them new ids.
    static func duplicateBlocks(_ ids: Set<String>, in editor: Editor) {
        try? editor.update {
            let nodes = Array(units(of: ids, in: topLevelBlocks()).joined())
            guard var anchor = nodes.last as Node? else { return }
            let data = try JSONEncoder().encode(nodes as [Node])
            for copy in try JSONDecoder().decode(SerializedNodeArray.self, from: data).nodeArray {
                _ = try anchor.insertAfter(nodeToInsert: copy)
                anchor = copy
            }
        }
    }

    /// The blocks as Lexical's own copy writes them, so pasting them here works like any copy and paste.
    static func encodeBlocks(_ ids: Set<String>, in editor: Editor) -> (nodes: Data, text: String)? {
        try? editor.getEditorState().read {
            let nodes = Array(units(of: ids, in: topLevelBlocks()).joined())
            guard !nodes.isEmpty else { return nil }
            return (try JSONEncoder().encode(nodes as [Node]), nodes.map { $0.getTextContent() }.joined(separator: "\n"))
        }
    }

    /// What the middleware needs to move the blocks elsewhere. Nested blocks are its children, so they go with
    /// them; a heading's folded section is its siblings, so those are named too.
    static func movableIds(_ ids: Set<String>, in editor: Editor) -> [String] {
        (try? editor.getEditorState().read {
            units(of: ids, in: topLevelBlocks()).compactMap(\.first).flatMap { head in
                [head.blockId] + head.folded.filter { $0.depth == head.getIndent() }.map(\.id)
            }
        }) ?? []
    }

    /// The blocks a move of `ids` carries: each one and the blocks nested under it.
    static func carriedIds(_ ids: Set<String>, in editor: Editor) -> Set<String> {
        Set((try? editor.getEditorState().read {
            units(of: ids, in: topLevelBlocks()).joined().map(\.blockId)
        }) ?? [])
    }

    static func setStyle(_ style: BlockText.Style, of ids: Set<String>, in editor: Editor) {
        try? editor.update {
            for block in topLevelBlocks() where ids.contains(block.blockId) && !block.kind.isOpaque {
                try block.setKind(.text(style: style.raw))
            }
        }
    }

    /// Bold and the like on the blocks' whole text: on for all of them unless every one has it already.
    static func toggleFormat(_ type: TextFormatType, of ids: Set<String>, in editor: Editor) {
        try? editor.update {
            let texts = topLevelBlocks()
                .filter { ids.contains($0.blockId) && !$0.kind.isOpaque }
                .flatMap { $0.getChildren().compactMap { $0 as? TextNode } }
            let on = !texts.allSatisfy { $0.getFormat().isTypeSet(type: type) }
            for text in texts where text.getFormat().isTypeSet(type: type) != on {
                _ = try text.setFormat(format: toggleTextFormatType(format: text.getFormat(), type: type, alignWithFormat: nil))
            }
        }
    }

    /// Whole blocks' text or background colour, which Anytype keeps on the block rather than its text.
    static func setColor(_ color: MiddlewareColor?, background: Bool, of ids: Set<String>, in editor: Editor) {
        try? editor.update {
            for block in topLevelBlocks() where ids.contains(block.blockId) && !block.kind.isOpaque {
                let name = color?.flatName
                if background { try block.setBackground(name) } else { try block.setColor(name) }
            }
        }
    }

    /// The colours the blocks share; nil where they differ or have none.
    static func colors(of ids: Set<String>, in editor: Editor) -> (text: MiddlewareColor?, background: MiddlewareColor?) {
        var texts: Set<String?> = [], backgrounds: Set<String?> = []
        try? editor.read {
            for block in topLevelBlocks() where ids.contains(block.blockId) {
                texts.insert(block.color)
                backgrounds.insert(block.background)
            }
        }
        func shared(_ names: Set<String?>) -> MiddlewareColor? {
            guard names.count == 1, let name = names.first ?? nil else { return nil }
            return MiddlewareColor(rawValue: name)
        }
        return (shared(texts), shared(backgrounds))
    }

    /// Each selected block with the blocks nested under it, in page order. A block nested under another selected
    /// one is already part of that one's unit.
    private static func units(of ids: Set<String>, in all: [BlockNode]) -> [ArraySlice<BlockNode>] {
        var units: [ArraySlice<BlockNode>] = []
        var index = 0
        while index < all.count {
            guard ids.contains(all[index].blockId) else {
                index += 1
                continue
            }
            let unit = nestedRun(all, at: index)
            units.append(unit)
            index += unit.count
        }
        return units
    }

    private static func shiftDepth(of node: BlockNode, by shift: Int) throws {
        guard shift != 0 else { return }
        _ = try node.setIndent(node.getIndent() + shift)
        if !node.folded.isEmpty {
            try node.setFolded(node.folded.map { var hidden = $0; hidden.depth += shift; return hidden })
        }
    }

    private static func topLevelBlocks() -> [BlockNode] {
        (getRoot()?.getChildren() ?? []).compactMap { $0 as? BlockNode }
    }

    /// The block at `index` and the blocks nested under it.
    private static func nestedRun(_ all: [BlockNode], at index: Int) -> ArraySlice<BlockNode> {
        let depth = all[index].getIndent()
        return all[index...].prefix { $0.key == all[index].key || $0.getIndent() > depth }
    }

    private static func canShift(_ block: BlockNode, by delta: Int, above previous: BlockNode?) -> Bool {
        if delta < 0 { return block.getIndent() > 0 }
        guard let previous, !previous.kind.isOpaque else { return false }
        return block.getIndent() <= previous.getIndent()
    }

    private static func selectedBlocks() -> [BlockNode] {
        guard let selection = try? getSelection() as? RangeSelection, let nodes = try? selection.getNodes() else { return [] }
        var seen: Set<NodeKey> = []
        return nodes.compactMap { $0.getTopLevelElement() as? BlockNode }.filter { seen.insert($0.key).inserted }
    }
}

/// Words moved within a line keep single spaces around them, as text dragged elsewhere in iOS does: the space
/// they leave behind goes with them, and they land with a space on each side that needs one.
private struct SmartSpacing {
    let removed: NSRange
    let before: String
    let after: String

    init(moving range: NSRange, to location: Int, in text: NSString) {
        let moved = text.substring(with: range)
        guard !moved.contains("\n"), !moved.hasPrefix(" "), !moved.hasSuffix(" ") else {
            (removed, before, after) = (range, "", "")
            return
        }
        func character(_ index: Int) -> String? {
            index >= 0 && index < text.length ? text.substring(with: NSRange(location: index, length: 1)) : nil
        }
        let closing: [String?] = [".", ",", ";", ":", "!", "?", ")"]
        func isGap(_ index: Int) -> Bool { [nil, " ", "\n"].contains(character(index)) }
        // A word between two spaces takes one along; one before a full stop or the line's end takes the space before it.
        switch (character(range.location - 1), character(NSMaxRange(range))) {
        case (" ", " "): removed = NSRange(location: range.location, length: range.length + 1)
        case (" ", let next) where next == nil || next == "\n" || closing.contains(next): removed = NSRange(location: range.location - 1, length: range.length + 1)
        default: removed = range
        }
        before = isGap(location - 1) ? "" : " "
        after = isGap(location) || closing.contains(character(location)) ? "" : " "
    }
}
