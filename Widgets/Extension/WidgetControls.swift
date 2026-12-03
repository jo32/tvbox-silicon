import AppIntents
import SwiftUI
import WidgetData
import WidgetKit

// Control Center, Lock Screen and Action button controls (iOS 18, macOS 26).

@available(iOS 18, macOS 26, *)
struct SearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        let strings = WidgetEntries.strings
        return StaticControlConfiguration(kind: "YingxiaSearch") {
            ControlWidgetButton(action: WidgetOpenIntent(WidgetLink.section(.search).url)) {
                Label(strings.text("Search Yingxia"), systemImage: "magnifyingglass")
            }
        }
        .displayName(LocalizedStringResource("Search Yingxia", table: "Widgets"))
        .description(LocalizedStringResource("Opens Search in Yingxia.", table: "Widgets"))
    }
}

/// Opens the title watched last, or Watch Now.
@available(iOS 18, macOS 26, *)
struct ContinueWatchingControl: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: String { WidgetLink.section(.home).url.absoluteString }
        func currentValue() async throws -> String {
            let library = WidgetLibrary.load(WidgetEntries.storage)
            return library.items(.watching).first?.link ?? WidgetLink.section(.home).url.absoluteString
        }
    }

    var body: some ControlWidgetConfiguration {
        let strings = WidgetEntries.strings
        return StaticControlConfiguration(kind: "YingxiaContinueWatching", provider: Provider()) { link in
            ControlWidgetButton(action: WidgetOpenIntent(URL(string: link) ?? WidgetLink.section(.home).url)) {
                Label(strings.text("Continue Watching"), systemImage: "play.circle")
            }
        }
        .displayName(LocalizedStringResource("Continue Watching", table: "Widgets"))
        .description(LocalizedStringResource("Resumes what you watched last.", table: "Widgets"))
    }
}

/// Plays or pauses Yingxia's music.
@available(iOS 18, macOS 26, *)
struct MusicPlayPauseControl: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }
        func currentValue() async throws -> Bool { WidgetEntries.storage?.readNowPlaying()?.isPlaying ?? false }
    }

    var body: some ControlWidgetConfiguration {
        let strings = WidgetEntries.strings
        return StaticControlConfiguration(kind: "YingxiaPlayPause", provider: Provider()) { playing in
            ControlWidgetToggle(isOn: playing, action: WidgetSetPlayingIntent()) {
                Label(strings.text("Yingxia Music"), systemImage: "music.note")
            } valueLabel: { isOn in
                Label(isOn ? strings.text("Playing") : strings.text("Paused"), systemImage: isOn ? "pause.fill" : "play.fill")
            }
        }
        .displayName(LocalizedStringResource("Play or Pause Music", table: "Widgets"))
        .description(LocalizedStringResource("Plays or pauses the music in Yingxia.", table: "Widgets"))
    }
}
