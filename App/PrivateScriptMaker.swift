#if !os(tvOS)
import SwiftUI
import TVCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Encrypt a Script (#6264): a Python or JavaScript spider picked from Files becomes a private script (`.yxpy`,
/// `.yxjs`; Docs/PRIVATE_SCRIPTS.md) that only Yingxia opens, to share or save. It is sealed here, on the device, to
/// the key releases open, as `yingxia encrypt` does, so authors need no computer. Reached from Add a Source; it adds
/// nothing to the library. Apple TV has no files to pick, so it has no such page.
struct PrivateScriptMakerView: View {
    /// A sealed script, written to a temporary folder for the share sheet and the save picker.
    struct Made: Equatable {
        let file: URL
        let language: PrivateScript.Language
        let size: Int
    }

    #if DEBUG
    @Environment(Store.self) private var store
    #endif
    @State private var choosing = false
    /// The page this is to `ImportConflictDialog`: a question about a picked file's name shows here only (#1682).
    @State private var conflictPresenter = UUID()
    @State private var made: Made?
    @State private var failure: String?
    @State private var saved: String?
    #if os(iOS)
    @State private var exporting = false
    #endif

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "lock.doc").font(.system(size: 44)).foregroundStyle(.secondary).padding(.top, 8)
                    .accessibilityHidden(true)
                Text(L10n.text("Turn a Python (.py) or JavaScript (.js) spider into a private script that only Yingxia opens. Share the new file, or upload it and point the source's api at it."))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button { choosing = true } label: {
                    Label(L10n.text(made == nil ? "Choose a Script…" : "Choose Another Script…"), systemImage: "doc.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("privateScript.choose")
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let made { result(made) }
                Text(L10n.text("Only the script file itself is encrypted: modules it imports load as plain files. CatPaw bundles, JAR spiders and plugins made of several files can't be private scripts."))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
            .animation(.smooth(duration: 0.25), value: made)
        }
        .navigationTitle(L10n.text("Encrypt a Script"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // `.data` too: a script whose type the picker doesn't know (sent from a chat app, say) isn't greyed out; the
        // name and content are checked when it's sealed.
        .copyingFileImporter(isPresented: $choosing, allowedContentTypes: [.pythonScript, .javaScript, .sourceCode, .plainText, .data]) { result in
            switch result {
            case .success(let files) where !files.isEmpty: seal(files[0])
            case .success: failure = L10n.text("Import failed: %@", L10n.text("No file was handed over."))
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): failure = L10n.text("Import failed: %@", error.localizedDescription)
            }
        }
        #if os(iOS)
        .sheet(isPresented: $exporting) {
            if let made {
                ExportingDocumentPicker(file: made.file, isPresented: $exporting) { saved = L10n.text("Saved.") }.ignoresSafeArea()
            }
        }
        #endif
        // Adding the made script can land on a file of the same name (#1682).
        .importConflictDialog(presenter: conflictPresenter)
        .onDisappear { discard() }
        #if DEBUG
        // `-qaSealScript <path>` seals that file as if it were picked; `-qaSealScriptAdd 1` then adds the result as Add
        // from File does, to check that what this page makes opens.
        .task {
            guard made == nil, let path = UserDefaults.standard.string(forKey: "qaSealScript") else { return }
            seal(URL(fileURLWithPath: path))
            if let made, UserDefaults.standard.bool(forKey: "qaSealScriptAdd") {
                await store.importSubscriptionFiles([made.file], presenter: conflictPresenter)
                saved = store.importError ?? store.notice
            }
        }
        #endif
    }

    private func result(_ made: Made) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "lock.doc.fill").font(.title2).foregroundStyle(.tint).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(made.file.lastPathComponent).font(.headline).lineLimit(2)
                    Text(verbatim: "\(made.language == .python ? "Python" : "JavaScript") · \(ByteCountFormatter.string(fromByteCount: Int64(made.size), countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            // Side by side when both titles fit, else one above the other (a narrow phone, a long translation).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions(made) }
                VStack(spacing: 10) { actions(made) }
            }
            .buttonStyle(.bordered)
            .lineLimit(1)
            if let saved { Text(saved).font(.footnote.weight(.semibold)) }
            Text(L10n.text("Keep the original file: a private script can't be turned back into it."))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
        .transition(.opacity)
    }

    @ViewBuilder private func actions(_ made: Made) -> some View {
        ShareLink(item: made.file) {
            Label(L10n.text("Share…"), systemImage: "square.and.arrow.up").fixedSize().frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("privateScript.share")
        Button(action: save) {
            #if os(iOS)
            Label(L10n.text("Save to Files…"), systemImage: "folder").fixedSize().frame(maxWidth: .infinity)
            #else
            Label(L10n.text("Save…"), systemImage: "square.and.arrow.down").fixedSize().frame(maxWidth: .infinity)
            #endif
        }
        .accessibilityIdentifier("privateScript.save")
    }

    /// Seals the picked file into a temporary folder under its new name; the original is only read.
    private func seal(_ file: URL) {
        failure = nil; saved = nil
        discard()
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            let data = try ImportedFiles.read(file)
            let sealed = try PrivateScript.seal(file: data, named: file.lastPathComponent)
            let folder = URL.temporaryDirectory.appending(path: "PrivateScripts/" + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: sealed.name)
            let bytes = Data(sealed.text.utf8)
            try bytes.write(to: target, options: .atomic)
            made = Made(file: target, language: sealed.language, size: bytes.count)
        } catch {
            Diagnostics.shared.failure("private-script", "seal ext=\(file.pathExtension)", error)
            failure = error.localizedDescription
        }
    }

    /// Removes the temporary copy; what was shared or saved is a copy of its own.
    private func discard() {
        if let made { try? FileManager.default.removeItem(at: made.file.deletingLastPathComponent()) }
        made = nil
    }

    private func save() {
        guard let made else { return }
        saved = nil
        #if os(iOS)
        exporting = true
        #else
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = made.file.lastPathComponent
        if let type = UTType(filenameExtension: made.file.pathExtension) { panel.allowedContentTypes = [type] }
        panel.begin { response in
            guard response == .OK, let target = panel.url else { return }
            do {
                // The panel already asked before replacing a file of that name.
                if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                try FileManager.default.copyItem(at: made.file, to: target)
                saved = L10n.text("Saved.")
            } catch {
                failure = L10n.text("Couldn't export: %@", error.localizedDescription)
            }
        }
        #endif
    }
}

#if os(iOS)
/// The system picker that saves a copy of a file where the viewer chooses (Save to Files).
private struct ExportingDocumentPicker: UIViewControllerRepresentable {
    let file: URL
    let isPresented: Binding<Bool>
    let exported: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: ExportingDocumentPicker
        init(_ parent: ExportingDocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.isPresented.wrappedValue = false
            parent.exported()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.isPresented.wrappedValue = false }
    }
}
#endif
#endif
