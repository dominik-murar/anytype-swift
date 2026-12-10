import Observation
import Services

/// Inline formats from Notes' Format panel.
enum InlineFormat: CaseIterable {
    case bold, italic, underline, strikethrough, code
}

enum EditorCommand {
    case undo, redo, endEditing, newPage
    case showFormatPanel(Bool)
    case setStyle(BlockText.Style)
    case indent(Int)
    case move(Int)
    case toggle(InlineFormat)
    case attach(AttachmentPicker.Source)
    /// Types a slash at the caret, or at the end of the page when nothing is being edited, which opens the slash card.
    case startSlash
    case closeSlash
    case slash(SlashCommand)
    /// The same for "@", which opens the mention card.
    case startMention
    case closeMention
    case mention(ObjectDetails)
    /// Creates an object named as typed after the "@", and mentions it.
    case createMention
    /// A colour for the selected text or what's typed next; nil takes it off.
    case setColor(MiddlewareColor?, background: Bool)
    /// Opens Anytype's "Link to" picker for the selection.
    case editLink
    case showFind(Bool)
    /// The find query changed.
    case find
    case stepFind(Int)
    case replace
    case replaceAll
    case showSyncStatus
    /// Opens Anytype's search across all objects.
    case searchEverywhere
    /// What the bar does to the highlighted blocks.
    case showBlockStyles(Bool)
    case copyBlocks
    case duplicateBlocks
    case moveBlocksToPage
    case deleteBlocks
    /// The font of this note alone.
    case setNoteFont(NoteFont)
    /// Makes this note's font its type's.
    case useNoteFontForType
}

/// What the Notes-style bars show. The controller keeps it current; the bars send commands back through `run`.
@MainActor @Observable
final class LexicalEditorChrome {
    var isEditing = false
    /// The caret is in the title, which the ribbon and undo don't act on.
    var isEditingTitle = false
    var canUndo = false
    var canRedo = false
    var isFormatPanelShown = false
    var style: BlockText.Style?
    var formats: Set<InlineFormat> = []
    /// What's typed after the slash; nil while the slash card is closed.
    var slashQuery: String?
    /// What's typed after the "@"; nil while the mention card is closed.
    var mentionQuery: String?
    var mentionResults: [ObjectDetails] = []
    var textColor: MiddlewareColor?
    var backgroundColor: MiddlewareColor?
    var syncStatus: SyncStatusData?
    /// Why the page can't be edited; nil while it can.
    var readonlyReason: BlocksReadonlyReason?
    /// How many blocks are highlighted; zero unless whole blocks are being selected.
    var selectedBlockCount = 0
    /// The "Turn into" list for the highlighted blocks is open.
    var isPickingBlockStyle = false
    var find = FindState()
    var noteFont = NoteFontState()
    /// Quick capture's row of types above the ribbon.
    var typeSuggestions: HorizonalTypeListViewModel?
    /// The user changed the page, which quick capture keeps track of.
    @ObservationIgnored var didEdit: () -> Void = {}
    @ObservationIgnored var run: (EditorCommand) -> Void = { _ in }
}

struct NoteFontState: Equatable {
    var font = NoteFont.standard
    var typeName = ""
    /// Whether this note is written in something other than its type's font.
    var differsFromType = false
}

/// Notes' find bar: one query, the match being shown, and an optional replace row.
struct FindState {
    var isShown = false
    var isReplacing = false
    var query = ""
    var replacement = ""
    var matchCount = 0
    /// Index of the highlighted match, or nil when there's none.
    var current: Int?
}
