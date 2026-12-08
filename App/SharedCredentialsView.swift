import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// Sources › Accounts › Shared Credentials. One place to keep the drive cookies and tokens that a
/// subscription's sources carry in `ext`, so signing in once reaches every subscription that uses them.
struct SharedCredentialsView: View {
    @Environment(Store.self) private var store
    @State private var library = SharedCredentials.load()
    @State private var editing: SharedCredential?
    @State private var notice: String?
    @State private var error: String?

    var body: some View {
        SettingsPage(title: L10n.text("Shared Credentials"), symbol: "key.horizontal.fill") {
            SettingsGroup(footer: L10n.text("Pick a service to fill in its value. Credentials are kept in this device's Keychain and are only written to subscription sources that already have that field.")) {
                #if os(tvOS)
                TVSettingsToggle(title: L10n.text("Automatically Share Credentials"),
                                 detail: L10n.text("When a subscription updates a credential, replace the old value in the other subscriptions."),
                                 isOn: Binding(get: { library.autoShare }, set: { library.autoShare = $0; persist() }))
                #else
                Toggle(isOn: Binding(get: { library.autoShare }, set: { library.autoShare = $0; persist() })) {
                    FormLabel(symbol: "arrow.triangle.2.circlepath", tint: .green,
                              title: L10n.text("Automatically Share Credentials"))
                }
                .settingsSwitch()
                #endif
            }
            SettingsGroup(title: L10n.text("Find Credentials")) {
                SettingsActionRow(symbol: "doc.text.magnifyingglass", tint: .blue, title: L10n.text("Scan Subscriptions")) { scan() }
                SettingsActionRow(symbol: "plus", tint: .purple, title: L10n.text("Add Credential")) {
                    editing = SharedCredential(kind: .quarkCookie, value: "")
                }
            }
            SettingsGroup(title: L10n.text("Saved Credentials"),
                          footer: L10n.text("Syncing replaces the value in every subscription that already uses it.")) {
                if library.items.isEmpty {
                    Text(L10n.text("No credentials yet. Scan your subscriptions or add one manually."))
                        .foregroundStyle(.secondary)
                }
                ForEach(library.items) { item in
                    SettingsRow(symbol: item.kind.isToken ? "key.fill" : "lock.fill",
                                tint: item.kind.isToken ? .purple : .green,
                                title: item.kind.title,
                                subtitle: "\(item.summary) · \(item.source) · \(item.timeLabel)") {
                        HStack(spacing: 12) {
                            Button { copy(item.value) } label: {
                                Image(systemName: "doc.on.doc").accessibilityLabel(L10n.text("Copy"))
                            }
                            Button { editing = item } label: {
                                Image(systemName: "pencil").accessibilityLabel(L10n.text("Edit"))
                            }
                            Button(role: .destructive) { remove(item) } label: {
                                Image(systemName: "trash").accessibilityLabel(L10n.text("Delete"))
                            }
                        }
                    }
                    SettingsActionRow(symbol: "arrow.triangle.2.circlepath", tint: .blue,
                                      title: L10n.text("Sync to All Subscriptions")) { sync(item) }
                }
            }
            if let notice {
                Label(notice, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.rose)
            }
        }
        .sheet(item: $editing) { item in
            CredentialEditor(item: item) { commit($0) }
        }
    }

    private func persist() {
        notice = nil
        error = nil
        do {
            try library.save()
            store.syncSharedCredentials()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func scan() {
        notice = nil
        error = nil
        store.syncSharedCredentials(scan: true)
        library = SharedCredentials.load()
        notice = L10n.text("Scanned your subscriptions.")
    }

    private func sync(_ item: SharedCredential) {
        notice = nil
        error = nil
        store.syncSharedCredentials(only: item.kind)
        notice = L10n.text("Synced %@ to your subscriptions.", item.kind.title)
    }

    private func remove(_ item: SharedCredential) {
        library.remove(item.kind)
        persist()
    }

    private func commit(_ item: SharedCredential) {
        library.set(item)
        persist()
        editing = nil
        notice = L10n.text("Credential saved.")
    }

    private func copy(_ value: String) {
        #if os(iOS)
        UIPasteboard.general.string = value
        notice = L10n.text("Copied.")
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        notice = L10n.text("Copied.")
        #endif
    }
}

/// The add/edit sheet. Its value is never shown in plain text outside the app's own secure field.
private struct CredentialEditor: View {
    @State private var item: SharedCredential
    let done: (SharedCredential) -> Void
    @Environment(\.dismiss) private var dismiss

    init(item: SharedCredential, done: @escaping (SharedCredential) -> Void) {
        _item = State(initialValue: item)
        self.done = done
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker(L10n.text("Service"), selection: $item.kind) {
                    ForEach(SharedCredential.Kind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                SecureField(text: $item.value) { Text(item.kind.title) }
                TextField(L10n.text("Source"), text: $item.source)
                Text(L10n.text("The value stays in this device's Keychain."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle(item.value.isEmpty ? L10n.text("Add Credential") : L10n.text("Edit Credential"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Save")) {
                        guard !item.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        if item.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            item.source = L10n.text("Manual")
                        }
                        item.updatedAt = Date()
                        done(item)
                        dismiss()
                    }
                }
            }
        }
    }
}
