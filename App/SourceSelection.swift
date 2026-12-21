import SwiftUI
import TVCore
#if canImport(UIKit)
import UIKit
#endif

#if !os(tvOS)
/// The round tick a card shows while its page is selecting (#6827, #7048), where its chevron or switch was.
struct SelectionMark: View {
    let selected: Bool
    var size: CGFloat = 24
    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: size))
            .foregroundStyle(selected ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.tertiary),
                             selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.clear))
            .accessibilityHidden(true)
    }
}

/// What a selecting page does to what is selected, floating over the page's bottom edge like History's (#6827, #7048):
/// one glass button per action, text only, so the bar reads the same in every language.
struct SelectionActionBar: View {
    struct Action: Identifiable {
        let title: String
        var prominent = false
        var destructive = false
        let identifier: String
        let perform: () -> Void
        var id: String { identifier }
    }
    let actions: [Action]
    var disabled: Bool

    var body: some View {
        GlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(actions) { action in
                    Button(role: action.destructive ? .destructive : nil, action: action.perform) {
                        Text(action.title).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(action.destructive ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.primary))
                    }
                    .controlButton(prominent: action.prominent)
                    .disabled(disabled)
                    .accessibilityIdentifier(action.identifier)
                }
            }
        }
        .appControlSize(.large)
        .padding(.horizontal, Layout.gutter).padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
#endif

#if os(iOS)
/// A card that turns something on or off with a swipe to the left (#4549), as Mail's rows act on a swipe. A UIKit pan
/// on the page's scroll view, as the Sources page's group swipe is (#1052): a SwiftUI drag on cards stops a page
/// scrolling on iOS 18 and later. One pan serves every card on the page; each card only marks where it is, so a page of
/// a thousand subscriptions adds one recognizer, not a thousand. It begins only for a clearly leftward swipe that starts
/// on a card, so scrolling, Back and the card's own tap and menu stay as they were.
struct SwipeToToggle: UIViewRepresentable {
    var action: () -> Void

    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ marker: Marker, context: Context) { marker.action = action }

    final class Marker: UIView {
        var action: () -> Void = {}
        /// The cards on screen, for the pan to find the one under the finger.
        @MainActor static let all = NSHashTable<Marker>.weakObjects()

        /// Only marks out the card; touches go to it.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { Self.all.remove(self); return }
            Self.all.add(self)
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            guard let scroll = view, !(scroll.gestureRecognizers ?? []).contains(where: { $0 is Pan }) else { return }
            scroll.addGestureRecognizer(Pan.make())
        }
    }

    final class Pan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
        private weak var marker: Marker?
        private let feedback = UIImpactFeedbackGenerator(style: .medium)

        static func make() -> Pan {
            let pan = Pan(target: nil, action: nil)
            pan.addTarget(pan, action: #selector(swiped))
            pan.delegate = pan
            return pan
        }

        /// The card under `point` on this pan's page.
        private func card(at point: CGPoint) -> Marker? {
            guard let page = view else { return nil }
            return Marker.all.allObjects.first { marker in
                marker.window != nil && marker.isDescendant(of: page) && marker.bounds.contains(marker.convert(point, from: page))
            }
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let page = view, let window = page.window else { return false }
            let velocity = velocity(in: window)
            // Leftward and clearly sideways, away from the left edge (Back).
            guard velocity.x < 0, abs(velocity.x) > 2 * abs(velocity.y), location(in: window).x > 32 else { return false }
            marker = card(at: location(in: page))
            if marker != nil { feedback.prepare() }
            return marker != nil
        }

        /// Not from a row that scrolls sideways, which keeps its own swipe.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view, current !== recognizer.view {
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                view = current.superview
            }
            return true
        }

        @objc private func swiped() {
            guard state == .ended, let window = view?.window, let marker else { return }
            let moved = translation(in: window), speed = velocity(in: window).x
            self.marker = nil
            guard moved.x < 0, abs(moved.x) > 2 * abs(moved.y), -moved.x > 70 || (-moved.x > 40 && speed < -500) else { return }
            feedback.impactOccurred()
            marker.action()
        }
    }
}
#endif

#if !os(tvOS)
/// A name and a note of the viewer's own for a source (#7202), so sources of the same name from different subscriptions
/// are told apart. The name shows wherever the source is named; the subscription's own name stays here and under the
/// source's card. Refreshing the subscription keeps both.
struct SourceAliasEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let site: Site
    let origin: URL
    @State private var name: String
    @State private var note: String

    init(site: Site, origin: URL) {
        self.site = site
        self.origin = origin
        _name = State(initialValue: site.ownName == nil ? "" : site.name)
        _note = State(initialValue: site.note ?? "")
    }

    var body: some View {
        let named = site.ownName != nil || site.note != nil
        NavigationStack {
            Form {
                Section {
                    LabeledContent(L10n.text("Name in Subscription"), value: site.subscriptionName)
                }
                Section {
                    TextField(L10n.text("Name"), text: $name, prompt: Text(site.subscriptionName))
                        .accessibilityIdentifier("source.alias.name")
                } header: {
                    Text(L10n.text("Name"))
                } footer: {
                    Text(L10n.text("Shown instead of the subscription's name everywhere in the app. Leave it empty to keep the subscription's."))
                }
                Section {
                    TextField(L10n.text("Note"), text: $note, prompt: Text(L10n.text("Optional")), axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("source.alias.note")
                } header: {
                    Text(L10n.text("Note"))
                } footer: {
                    Text(L10n.text("Shown under the source's name. Finding a source searches its note too."))
                }
                if named {
                    Section {
                        Button(L10n.text("Use the Subscription's Name"), role: .destructive) {
                            store.sourceAliases.set(site, origin: origin, to: SourceAlias())
                            dismiss()
                        }
                        .accessibilityIdentifier("source.alias.reset")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.text("Name & Note"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Save")) {
                        // A name typed the same as the subscription's is no name of the viewer's own.
                        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.sourceAliases.set(site, origin: origin, to: SourceAlias(name: typed == site.subscriptionName ? "" : typed, note: note))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("source.alias.save")
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: named ? 420 : 360)
        #endif
    }
}

/// Edit ext for a source (#5071): view and change the `ext` its subscription gives it — an account, a cookie, a
/// configuration object some sources need — without editing and re-importing the subscription file. Saved in the
/// Keychain for this source only and applied at once; resetting brings back the subscription's own value.
struct SourceExtEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let site: Site
    let origin: URL
    @State private var text: String
    @State private var error: String?
    private var custom: Bool { store.sourceExtOverrides.ext(for: site, origin: origin) != nil }

    init(site: Site, origin: URL) {
        self.site = site
        self.origin = origin
        _text = State(initialValue: site.raw["ext"].map(SourceExtOverrides.formatted) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(L10n.text("Source"), value: site.name)
                }
                Section {
                    TextEditor(text: $text)
                        .font(.system(.callout, design: .monospaced))
                        .frame(minHeight: 220)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .accessibilityIdentifier("source.ext.text")
                } header: {
                    Text("ext")
                } footer: {
                    Text(L10n.text("The source's ext as JSON. It is kept only for this source in the Keychain and applied when you save; the subscription file is not changed."))
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
                if custom {
                    Section {
                        Button(L10n.text("Use the Subscription's Value"), role: .destructive) {
                            store.sourceExtOverrides.remove(for: site, origin: origin)
                            dismiss()
                        }
                        .accessibilityIdentifier("source.ext.reset")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.text("Edit ext"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Save")) { save() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("source.ext.save")
                }
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 520)
        #endif
    }

    private func save() {
        do {
            let value = try SourceExtOverrides.parse(text)
            try store.sourceExtOverrides.set(value, for: site, origin: origin)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Name & Note in a source's menu (#7202); the page that holds the menu shows the editor.
struct SourceAliasButton: View {
    let site: Site
    let edit: (Site) -> Void
    var body: some View {
        Button { edit(site) } label: { Label(L10n.text("Name & Note"), menuIcon: "pencil") }
            .accessibilityIdentifier("source.alias." + site.key)
    }
}
#endif
