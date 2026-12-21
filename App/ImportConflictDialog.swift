import SwiftUI
import TVCore

/// Asks what to do when a picked file has the name of one already in the app (#1682). Replace writes the new file over
/// the earlier copy (the old, silent behaviour); Keep Both stores the new copy under a free name ("tvbox 2.json");
/// Cancel adds nothing and leaves the earlier copy as it was.
///
/// Each page that picks files has its own `presenter` and passes it to the import, so the question shows on that page
/// only, even when a sheet's page and the page under it both carry this alert. Questions come one at a time
/// (`PromptQueue`). Leaving the page answers its questions Cancel, so an import never waits on a page that is gone.
struct ImportConflictDialog: ViewModifier {
    @Environment(Store.self) private var store
    let presenter: UUID

    func body(content: Content) -> some View {
        let prompt = store.importConflicts.current(for: presenter)
        content.alert(prompt.map { title($0.question) } ?? "",
                      isPresented: Binding(get: { prompt != nil },
                                           // Dismissed without a button (the alert was taken down): Cancel, for this
                                           // question only. After a button, its answer came first and this is ignored.
                                           set: { if !$0, let prompt { store.importConflicts.answer(prompt.id, with: .cancel) } }),
                      presenting: prompt) { prompt in
            Button(L10n.text("Replace")) { store.importConflicts.answer(prompt.id, with: .replace) }
            if prompt.question.canKeepBoth {
                Button(L10n.text("Keep Both")) { store.importConflicts.answer(prompt.id, with: .keepBoth) }
            }
            Button(L10n.text("Cancel"), role: .cancel) { store.importConflicts.answer(prompt.id, with: .cancel) }
        } message: { prompt in
            Text(message(prompt.question))
        }
        .onDisappear { store.importConflicts.dismiss(presenter: presenter) }
    }

    private func title(_ conflict: ImportConflict) -> String {
        conflict.names.count == 1
            ? L10n.text("“%@” Is Already Added", conflict.names[0])
            : L10n.text("%lld Files Are Already Added", conflict.names.count)
    }

    private func message(_ conflict: ImportConflict) -> String {
        // Keep Both would rename a file the subscription refers to by name: only Replace and Cancel are offered.
        guard conflict.canKeepBoth else {
            return L10n.text("Replace the earlier copies with the new files? Both can't be kept: the subscription picked with them uses %@ by name, so renamed copies would leave it on the earlier files.",
                             conflict.siblingNames.joined(separator: ", "))
        }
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
                         conflict.names.joined(separator: ", "), kept)
    }
}

extension View {
    /// Asks before a picked file replaces another with the same name (#1682). `presenter` is the id this page passes
    /// to `Store.importSubscriptionFiles`.
    func importConflictDialog(presenter: UUID) -> some View { modifier(ImportConflictDialog(presenter: presenter)) }
}
