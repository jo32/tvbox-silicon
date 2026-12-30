#if !os(tvOS)
import CoreTransferable
import SwiftUI
import TVCore
import UniformTypeIdentifiers

/// Export Conversation (#8931): copy the chat to paste it into another assistant, or share it as a Markdown file, with
/// what will be sent shown below. The conversation is taken as it was when the page opened.
struct AssistantExportView: View {
    let messages: [AgentMessage]
    private let date = Date()
    @Environment(\.dismiss) private var dismiss
    @AppStorage("assistantExportIncludesFound") private var includesFound = true
    /// The text last copied, so "Copied" goes once the switch changes it.
    @State private var copied: String?

    var body: some View {
        let turns = AgentTranscript.turns(messages, includesFound: includesFound)
        let text = AgentTranscript.markdown(turns)
        SettingsPage(title: L10n.text("Export Conversation"), glassCards: true) {
            SettingsGroup(footer: L10n.text("The conversation can show what you watch and search for. Check it before you share it.")) {
                Button { copy(text) } label: {
                    BackupActionLabel(symbol: "doc.on.doc", tint: .blue, title: L10n.text("Copy"), value: copied == text ? L10n.text("Copied") : nil)
                }
                .formRowButton().tint(.primary)
                .accessibilityIdentifier("assistant.export.copy")
                ShareLink(item: AssistantTranscriptFile(text: text, name: AgentTranscript.fileName(date)),
                          preview: SharePreview(AgentTranscript.fileName(date))) {
                    BackupActionLabel(symbol: "square.and.arrow.up", tint: .green, title: L10n.text("Share…"))
                }
                .tint(.primary)
                .accessibilityIdentifier("assistant.export.share")
                if messages.contains(where: { !($0.cards ?? []).isEmpty }) {
                    Toggle(isOn: $includesFound) { FormLabel(symbol: "film.stack", tint: .orange, title: L10n.text("Include Titles Found")) }
                        .settingsSwitch()
                        .accessibilityIdentifier("assistant.export.found")
                }
            }
            SettingsGroup(title: L10n.text("Conversation")) {
                ForEach(turns) { turn in
                    AssistantExportTurn(turn: turn)
                }
            }
        }
        .animation(ContinuousMotion.settle, value: includesFound)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
        }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        withAnimation(ContinuousMotion.settle) { copied = text }
    }
}

/// One side's words as the panel draws them, under whose they are.
private struct AssistantExportTurn: View {
    let turn: AgentTranscript.Turn
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(turn.isViewer ? "You" : "Assistant"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(turn.isViewer ? AnyShapeStyle(.secondary) : AnyShapeStyle(Brand.accent))
            if turn.isViewer { Text(turn.text).font(AssistantMetrics.body) }
            else if !turn.text.isEmpty { AssistantAnswer(text: turn.text) }
            if !turn.found.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(turn.found, id: \.self) { Text($0).lineLimit(1) }
                }
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(.quaternary).frame(width: 3) }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The conversation for the share sheet: a named Markdown file, or its text for apps that take no files.
private struct AssistantTranscriptFile: Transferable {
    let text: String
    let name: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: UTType("net.daringfireball.markdown") ?? .plainText) { file in
            let folder = FileManager.default.temporaryDirectory.appending(path: "AssistantExport", directoryHint: .isDirectory)
            // Only the newest is kept: the share sheet has its own copy of an earlier one.
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: file.name)
            try Data(file.text.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
        ProxyRepresentation(exporting: \.text)
    }
}
#endif
