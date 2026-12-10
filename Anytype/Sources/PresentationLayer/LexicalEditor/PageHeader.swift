import Loc
import UIKit

/// The top of the page, above the body's text: the cover and icon, the title as its own field and the pinned
/// properties under it, as the old editor has them. It sits inside the body's text view and scrolls with it; the body's text starts below it.
@MainActor
final class PageHeader: UIView, UITextViewDelegate {
    var onTitleChange: () -> Void = {}
    /// The todo checkbox before the title was tapped.
    var onCheck: () -> Void = {}
    /// Return in the title: the caret goes on into the body.
    var onReturn: () -> Void = {}
    var onEditingChange: () -> Void = {}
    /// The header's height changed, so the body has to move.
    var onResize: () -> Void = {}

    /// Room above the title for the status bar and the floating top bar.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { setNeedsLayout() } }
    }

    /// Pages laid out as notes have no title.
    var hasTitle = true {
        didSet {
            titleField.isHidden = !hasTitle
            if !hasTitle { titleField.resignFirstResponder() }
            placeholder.isHidden = !hasTitle || !titleField.text.isEmpty
            setNeedsLayout()
        }
    }

    /// The title is written in the note's font, as the body is.
    var noteFont = NoteFont.standard {
        didSet {
            guard noteFont != oldValue else { return }
            applyNoteFont()
            setNeedsLayout()
        }
    }

    /// The type's alignment for the title.
    var alignment: NSTextAlignment = .natural {
        didSet {
            titleField.textAlignment = alignment
            placeholder.textAlignment = alignment
        }
    }

    /// Todo pages have a checkbox before the title.
    var isTodo = false {
        didSet {
            checkbox.isHidden = !isTodo
            setNeedsLayout()
        }
    }

    var isChecked = false {
        didSet { updateCheckbox() }
    }

    /// The old editor's cover and icon, at the very top. It brings its own room for the bars above it.
    var objectHeader: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let objectHeader { insertSubview(objectHeader, at: 0) }
            setNeedsLayout()
        }
    }

    /// The cover and icon's height at a width; zero when the page has neither.
    var objectHeaderHeight: (CGFloat) -> CGFloat = { _ in 0 }

    /// The pinned properties row: under the title, or at the top on notes. Sized by `propertiesHeight`.
    var properties: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let properties { addSubview(properties) }
            setNeedsLayout()
        }
    }

    /// The properties row's height at a width; zero when there are none to show.
    var propertiesHeight: (CGFloat) -> CGFloat = { _ in 0 }

    var title: String {
        get { titleField.text }
        set {
            // Setting the same text would still move the caret to the end.
            guard newValue != titleField.text else { return }
            titleField.text = newValue
            titleChanged()
        }
    }

    var isEditable: Bool {
        get { titleField.isEditable }
        set {
            titleField.isEditable = newValue
            checkbox.isEnabled = newValue
        }
    }

    var isEditingTitle: Bool { titleField.isFirstResponder }

    /// Half-typed input (a dead key, a kana composition) isn't text yet.
    var isComposing: Bool { titleField.markedTextRange != nil }

    private let titleField = UITextView()
    private let placeholder = UILabel()
    private let checkbox = UIButton(type: .system)
    private static let checkboxSize: CGFloat = 26
    private static let checkboxGap: CGFloat = 10
    private static let margin: CGFloat = 20
    /// Between the title, the properties and the body's first line.
    private static let gap: CGFloat = 8

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUpTitle()
        setUpCheckbox()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focusTitleEnd() {
        titleField.becomeFirstResponder()
        titleField.selectedRange = NSRange(location: (titleField.text as NSString).length, length: 0)
    }

    func endEditing() {
        titleField.resignFirstResponder()
    }

    /// The height the header needs at this width.
    func height(for width: CGFloat) -> CGFloat {
        let properties = propertiesHeight(width - 2 * (Self.margin + titleField.textContainer.lineFragmentPadding))
        return propertiesTop(for: width) + (properties > 0 ? properties + Self.gap : 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        objectHeader?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: objectHeaderHeight(bounds.width))
        let top = titleTop(for: bounds.width)
        let leading = Self.margin + checkboxWidth
        titleField.frame = CGRect(x: leading, y: top, width: bounds.width - leading - Self.margin, height: titleHeight(for: bounds.width))
        // Centred on the title's first line.
        let firstLine = titleField.font?.lineHeight ?? Self.checkboxSize
        checkbox.frame = CGRect(
            x: Self.margin, y: top + (firstLine - Self.checkboxSize) / 2,
            width: Self.checkboxSize, height: Self.checkboxSize
        )
        // Lined up with the text, which starts after the text views' line padding.
        let padding = titleField.textContainer.lineFragmentPadding
        let propertiesWidth = bounds.width - 2 * (Self.margin + padding)
        properties?.frame = CGRect(
            x: Self.margin + padding, y: propertiesTop(for: bounds.width),
            width: propertiesWidth, height: propertiesHeight(propertiesWidth)
        )
        // The field's text starts after its line padding, as the body's does.
        placeholder.frame = titleField.frame.insetBy(dx: titleField.textContainer.lineFragmentPadding, dy: 0)
    }

    // MARK: Title

    private func setUpTitle() {
        titleField.textColor = BlockAppearance.ink
        titleField.backgroundColor = .clear
        titleField.isScrollEnabled = false
        titleField.isEditable = false
        titleField.textContainerInset = .zero
        titleField.returnKeyType = .next
        titleField.delegate = self
        addSubview(titleField)
        placeholder.text = Loc.untitled
        placeholder.textColor = .placeholderText
        placeholder.numberOfLines = 1
        placeholder.isUserInteractionEnabled = false
        addSubview(placeholder)
        applyNoteFont()
    }

    private func applyNoteFont() {
        let font = BlockAppearance.titleAttributes(noteFont: noteFont)[.font] as? UIFont
        titleField.font = font
        placeholder.font = font
    }

    private func titleHeight(for width: CGFloat) -> CGFloat {
        let fitting = titleField.sizeThatFits(CGSize(width: width - 2 * Self.margin - checkboxWidth, height: .greatestFiniteMagnitude))
        return ceil(fitting.height)
    }

    /// Below the cover and icon when there are any, otherwise below the bars.
    private func titleTop(for width: CGFloat) -> CGFloat {
        max(topInset, objectHeaderHeight(width))
    }

    private func propertiesTop(for width: CGFloat) -> CGFloat {
        let top = titleTop(for: width)
        return hasTitle ? top + titleHeight(for: width) + Self.gap / 2 : top
    }

    private var checkboxWidth: CGFloat { isTodo ? Self.checkboxSize + Self.checkboxGap : 0 }

    // MARK: Checkbox

    private func setUpCheckbox() {
        checkbox.isHidden = true
        checkbox.isEnabled = false
        checkbox.accessibilityLabel = "Done"
        checkbox.addAction(UIAction { [weak self] _ in self?.onCheck() }, for: .touchUpInside)
        addSubview(checkbox)
        updateCheckbox()
    }

    private func updateCheckbox() {
        let symbol = isChecked ? "checkmark.circle.fill" : "circle"
        let configuration = UIImage.SymbolConfiguration(pointSize: Self.checkboxSize, weight: .regular)
        checkbox.setImage(UIImage(systemName: symbol, withConfiguration: configuration), for: .normal)
        checkbox.tintColor = isChecked ? .Control.accent100 : .tertiaryLabel
        checkbox.accessibilityValue = isChecked ? "checked" : "unchecked"
    }

    private func titleChanged() {
        placeholder.isHidden = !hasTitle || !titleField.text.isEmpty
        let before = titleField.frame.height
        setNeedsLayout()
        layoutIfNeeded()
        if titleField.frame.height != before { onResize() }
    }

    // MARK: UITextViewDelegate

    /// A title is one line of plain text: Return moves on, and pasted lines are joined.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if text == "\n" {
            onReturn()
            return false
        }
        guard text.contains(where: \.isNewline) else { return true }
        let joined = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        textView.replace(range, withText: joined)
        textViewDidChange(textView)
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        titleChanged()
        onTitleChange()
    }

    func textViewDidBeginEditing(_ textView: UITextView) { onEditingChange() }
    func textViewDidEndEditing(_ textView: UITextView) { onEditingChange() }
}

private extension UITextView {
    func replace(_ range: NSRange, withText text: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return }
        replace(textRange, withText: text)
    }
}
