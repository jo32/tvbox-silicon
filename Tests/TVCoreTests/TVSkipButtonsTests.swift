import Foundation
import Testing

/// Apple TV's AVKit transport bar has no on-screen ±N seconds shortcut (#11176); holding a side of the Siri Remote's
/// touch surface is imprecise. A focusable strip above the bar gives the remote the same buttons iPhone, iPad and Mac
/// already have, stepping by the configured Skip Interval. The tvOS view can't run in a unit test, so these read its
/// source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Suite struct TVSkipButtonsTests {
    @Test func skipButtonsFollowTheConfiguredIntervalAndCallSessionSkip() throws {
        let player = try source("App/PlayerView.swift")
        guard let start = player.range(of: "struct TVSkipButtonsView: View") else {
            Issue.record("TVSkipButtonsView is missing")
            return
        }
        let tail = player[start.upperBound...]
        guard let end = tail.range(of: "\n/// Over the transport bar while it shows") else {
            Issue.record("TVSkipButtonsView is not bounded")
            return
        }
        let body = String(tail[..<end.lowerBound])
        #expect(body.contains("@StoredSetting(SkipInterval.key)"), "the view must follow the Skip Interval setting")
        #expect(body.contains("SkipInterval.seconds(skipInterval)"), "invalid stored values must fall back")
        #expect(body.contains("SkipInterval.symbol(forward: forward, seconds: step)"), "the glyph must carry the seconds")
        #expect(body.contains("session.skip(forward ? step : -step)"), "both directions must seek the session")
        #expect(body.contains(".buttonStyle(.plain)"), "the buttons need their own focusable disc")
        #expect(body.contains("Circle().fill(.black.opacity(0.55))"))
        #expect(body.contains("L10n.text(forward ? \"Forward %@ seconds\" : \"Back %@ seconds\""))
        #expect(body.contains(".accessibilityIdentifier(forward ? \"player.skipForward\" : \"player.skipBackward\")"))
    }

    @Test func skipButtonsAppearOnlyWithTheTransportBarOnSeekableContent() throws {
        let player = try source("App/PlayerView.swift")
        guard let start = player.range(of: "private var showsTVSkipButtons: Bool") else {
            Issue.record("showsTVSkipButtons is missing")
            return
        }
        let body = String(player[start.upperBound...].prefix(400))
        #expect(body.contains("transportBar.visible"), "the buttons must leave with the transport bar")
        #expect(body.contains("session.showsPicture"), "the bare picture stays clear")
        #expect(body.contains("session.error == nil"), "no skip buttons over the failure screen")
        #expect(body.contains("session.hasTimeline && !session.isBroadcast"), "live broadcasts have no timeline")
        #expect(body.contains("session.canSeekReplay"), "live replays can still seek")
        #expect(player.contains("skipRow: showsTVSkipButtons ? AnyView(TVSkipButtonsView(session: session)) : nil"))
    }

    @Test func skipButtonsLiveInTheirOwnInteractiveStripAboveTheTransportBar() throws {
        let player = try source("App/PlayerView.swift")
        #expect(player.contains("var skipHost: UIHostingController<AnyView>?"), "the controller keeps its strip across PiP")
        #expect(player.contains("let skipHost: UIHostingController<AnyView>"))
        #expect(player.contains("skipHost.view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -360)"),
                "the strip must sit above AVKit's button row and scrubber")
        #expect(player.contains("skipHost.view.heightAnchor.constraint(equalToConstant: 120)"))
        #expect(player.contains("skipHost.view.isHidden = true"), "no invisible focusable buttons while the bar is gone")
        #expect(player.contains("skipHost.view.isUserInteractionEnabled = skipRow != nil"),
                "interaction must follow visibility")
        #expect(player.contains("coordinator.skipShown != (skipRow != nil)"),
                "the strip must not be rebuilt on every player update, which would reset focus")
        #expect(player.contains("if let skipHost = coordinator.skipHost {") && player.contains("skipHost.removeFromParent()"),
                "PiP teardown must remove the strip before parking the controller")
        #expect(player.contains("existing.view.superview !== container") && player.contains("existing.didMove(toParent: controller)"),
                "restoring a parked controller must reattach its retained strip")
    }

    @Test func skipLabelsExistInEveryLocalization() throws {
        for language in ["en", "zh-Hans", "zh-Hant", "ja", "ko"] {
            let strings = try source("Sources/TVCore/Resources/\(language).lproj/Localizable.strings")
            #expect(strings.contains("\"Back %@ seconds\" = "), "\(language) is missing the backward skip label")
            #expect(strings.contains("\"Forward %@ seconds\" = "), "\(language) is missing the forward skip label")
        }
    }
}
