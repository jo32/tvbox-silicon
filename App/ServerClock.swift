import CryptoKit
import Foundation
import SwiftUI
import TVCore

// Talks to the edge clock (TVCore `EdgeTime`): keeps time in step and applies the edge's per-client flags. Live only,
// so if a flag is ever set by mistake it clears itself on the next reply; nothing is kept on disk.
@MainActor final class EdgeClock: ObservableObject {
    static let shared = EdgeClock()
    @Published private(set) var curtain = false
    @Published private(set) var note = ""
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.sync()
                try? await Task.sleep(for: .seconds(1_800))
            }
        }
    }

    func sync() async {
        guard let url = URL(string: EdgeTime.endpoint), let key = EdgeTime.trustKey else { return }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "GET"
        guard let (data, _) = try? await URLSession.shared.data(for: ServerPass.signed(request)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let serverTime = (object[EdgeTime.fieldTime] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        guard let order = object[EdgeTime.fieldOrder] as? String else { return apply(.clear) }
        let note = object[EdgeTime.fieldNote] as? String ?? ""
        apply(EdgeTime.read(order: order, note: note, key: key, tag: EdgeTime.tag, now: max(serverTime, Date())))
    }

    private func apply(_ verdict: EdgeTime.Verdict) {
        switch verdict {
        case .clear:
            curtain = false; note = ""
        case .notice(let message):
            note = message; curtain = true
        case .stop:
            exit(0)
        case .stutter(let percent):
            guard Int.random(in: 1...100) <= percent else { curtain = false; return }
            note = ""; curtain = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Double.random(in: 5...18)))
                self?.curtain = false
            }
        }
    }
}

/// A full-screen cover shown while the edge has this client held. Carries an optional note; otherwise a plain dark
/// screen (a stall).
struct EdgeCurtain: ViewModifier {
    @ObservedObject private var clock = EdgeClock.shared
    func body(content: Content) -> some View {
        content.overlay {
            if clock.curtain {
                ZStack {
                    Rectangle().fill(.black).ignoresSafeArea()
                    if !clock.note.isEmpty {
                        Text(clock.note)
                            .font(.headline).foregroundStyle(.white)
                            .multilineTextAlignment(.center).padding(40)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: clock.curtain)
    }
}

extension View {
    func edgeCurtain() -> some View { modifier(EdgeCurtain()) }
}
