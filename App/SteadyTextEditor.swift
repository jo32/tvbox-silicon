#if !os(tvOS)
import SwiftUI
import TVCore
#if os(iOS)
import UIKit

extension UITextView {
    /// iOS 18's text views stop the app while being typed in ("textViewportElementsInRect: cannot be called during layout",
    /// #10989). The fault is in TextKit 2, so there a text view uses the layout before it.
    static var avoidsTextKit2: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "qaOldTextLayout") { return true }
        #endif
        if #available(iOS 26, *) { return false }
        if #available(iOS 18, *) { return true }
        return false
    }
    static func steady() -> UITextView { UITextView(usingTextLayoutManager: !avoidsTextKit2) }
    /// Asking a text view for its `layoutManager` moves it to the older layout, for good.
    func useOlderLayout() {
        guard textLayoutManager != nil else { return }
        _ = layoutManager
        Diagnostics.shared.record(.info, "app", "text editor on the older layout=\(textLayoutManager == nil)")
    }
}

/// Behind a `TextEditor`: finds its text view, the nearest one over this view, and moves it to the older layout.
private struct OlderTextLayout: UIViewRepresentable {
    func makeUIView(context: Context) -> Finder { Finder() }
    func updateUIView(_ view: Finder, context: Context) {}
    final class Finder: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            find(tries: 5)
        }
        private func find(tries: Int) {
            guard let window, tries > 0 else { return }
            let here = convert(bounds, to: window)
            var up = superview
            while let view = up {
                let found = Self.editors(in: view).filter { $0.convert($0.bounds, to: window).intersects(here) }
                if !found.isEmpty { return found.forEach { $0.useOlderLayout() } }
                up = view.superview
            }
            Task { @MainActor [weak self] in self?.find(tries: tries - 1) }
        }
        private static func editors(in view: UIView) -> [UITextView] {
            if let editor = view as? UITextView { return [editor] }
            return view.subviews.flatMap(editors)
        }
    }
}
#endif

extension TextEditor {
    /// Keeps iOS 18 from stopping the app while this is typed in (`UITextView.avoidsTextKit2`).
    @ViewBuilder func steady() -> some View {
        #if os(iOS)
        if UITextView.avoidsTextKit2 { background { OlderTextLayout() } } else { self }
        #else
        self
        #endif
    }
}
#endif
