import Services
import SwiftUI

/// A menu row of "Aa", one for each font.
struct NoteFontPicker: View {
    @Binding var selection: NoteFont

    var body: some View {
        Picker(Loc.NoteFont.title, selection: $selection) {
            ForEach(NoteFont.allCases, id: \.self) { font in
                Label { Text(font.title) } icon: { Image(uiImage: font.sample) }
                    .tag(font)
            }
        }
        .pickerStyle(.palette)
    }
}

/// The font new and unchanged objects of a type are written in, for the type's own screen.
struct TypeNoteFontButton: View {
    let typeId: String
    @Injected(\.userDefaultsStorage)
    private var userDefaults: any UserDefaultsStorageProtocol
    @State private var font = NoteFont.standard

    var body: some View {
        Menu {
            NoteFontPicker(selection: Binding(get: { font }, set: select))
        } label: {
            StandardButton(.textWithBadge(text: Loc.NoteFont.title, badge: font.title), style: .secondarySmall) {}
                .allowsHitTesting(false)
        }
        .onAppear { font = userDefaults.typeNoteFonts[typeId] ?? .standard }
    }

    private func select(_ selected: NoteFont) {
        userDefaults.typeNoteFonts[typeId] = selected
        font = selected
    }
}
