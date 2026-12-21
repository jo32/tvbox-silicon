import SwiftUI
import TVCore

/// Asks what to do when a picked file has the name of one already in the app (#1682). Replace writes the new file over
/// the earlier copy (the old, silent behaviour); Keep Both stores the new copy under a free name ("tvbox 2.json");
/// Cancel adds nothing and leaves the earlier copy as it was.
struct ImportConflictDialog: ViewModifier {
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        let conflict = store.importConflict
        content.alert(conflict.map { title($0) } ?? "",
                      isPresented: Binding(get: { store.importConflict != nil }, set: { if !$0 { store.answerImportConflict(.cancel) } }),
                      presenting: conflict) { _ in
            Button(L10n.text("Replace")) { store.answerImportConflict(.replace) }
            Button(L10n.text("Keep Both")) { store.answerImportConflict(.keepBoth) }
            Button(L10n.text("Cancel"), role: .cancel) { store.answerImportConflict(.cancel) }
        } message: { conflict in
            Text(message(conflict))
        }
    }

    private func title(_ conflict: ImportConflict) -> String {
        conflict.names.count == 1
            ? L10n.text("“%@” Is Already Added", conflict.names[0])
            : L10n.text("%lld Files Are Already Added", conflict.names.count)
    }

    private func message(_ conflict: ImportConflict) -> String {
        let names = conflict.names.joined(separator: ", ")
        let kept = conflict.keptNames.joined(separator: ", ")
        if conflict.names.count == 1, let existing = conflict.existingTitle {
            return L10n.text("“%@” is already used by the subscription “%@”. Replace it with the new file, or keep both? Keeping both adds the new file as “%@”.",
                             conflict.names[0], existing, kept)
        }
        if conflict.names.count == 1 {
            return L10n.text("A file named “%@” is already added. Replace it with the new file, or keep both? Keeping both adds the new file as “%@”.",
                             conflict.names[0], kept)
        }
        return L10n.text("These files are already added: %@. Replace them with the new files, or keep both? Keeping both adds the new files as %@.",
                         names, kept)
    }
}

extension View {
    /// Asks before a picked file replaces another with the same name (#1682).
    func importConflictDialog() -> some View { modifier(ImportConflictDialog()) }
}
