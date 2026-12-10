import Services
import UIKit

/// The system typeface a note is written in, set per type and overridable per object. Stored on this device only.
enum NoteFont: String, Codable, CaseIterable, Sendable {
    case standard, serif, mono

    var title: String {
        switch self {
        case .standard: Loc.NoteFont.standard
        case .serif: Loc.NoteFont.serif
        case .mono: Loc.NoteFont.mono
        }
    }

    var design: UIFontDescriptor.SystemDesign {
        switch self {
        case .standard: .default
        case .serif: .serif
        case .mono: .monospaced
        }
    }

    func apply(to font: UIFont) -> UIFont {
        font.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: 0) } ?? font
    }

    /// "Aa" drawn in this font, for the picker: menus ignore fonts set on text.
    var sample: UIImage {
        let attributes = [NSAttributedString.Key.font: apply(to: .systemFont(ofSize: 20))]
        let text = "Aa" as NSString
        let image = UIGraphicsImageRenderer(size: text.size(withAttributes: attributes)).image { _ in
            text.draw(at: .zero, withAttributes: attributes)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

extension UserDefaultsStorageProtocol {
    func noteFont(objectId: String, typeId: String) -> NoteFont {
        objectNoteFonts[objectId] ?? typeNoteFonts[typeId] ?? .standard
    }
}

extension ObjectDetails {
    /// The type whose note font applies; a template looks like the objects it makes.
    var noteFontTypeId: String { isTemplate ? targetObjectType : type }
}
