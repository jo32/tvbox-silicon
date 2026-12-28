#if !os(tvOS)
import SwiftUI
import TVCore

/// The usual speeds with the one in use ticked, then the fine steps' panel, as the video player's speed menu has (#4864).
struct MusicSpeedChoices: View {
    let music: MusicPlaybackSession
    let openFine: () -> Void
    var body: some View {
        Picker(L10n.text("Playback Speed"), selection: Binding(get: { music.audiobookSpeed }, set: { music.setAudiobookSpeed($0) })) {
            ForEach(MusicListeningSpeed.presets, id: \.self) { Text(MusicListeningSpeed.label($0)).tag($0) }
            // A fine speed in use is listed too, so the menu always shows a tick.
            if !MusicListeningSpeed.presets.contains(music.audiobookSpeed) {
                Text(MusicListeningSpeed.label(music.audiobookSpeed)).tag(music.audiobookSpeed)
            }
        }
        .pickerStyle(.inline)
        Button(action: openFine) { Label(L10n.text("Fine Playback Speed…"), menuIcon: "slider.vertical.3") }
            .accessibilityIdentifier("music.fineSpeed")
    }
}

/// The speed in 0.05× steps, with the usual ones a tap away: in a sheet on iPhone and iPad, a popover on the Mac.
struct MusicListeningSpeedControls: View {
    let music: MusicPlaybackSession
    #if os(macOS)
    private let height: CGFloat = 30, minimum: CGFloat = 60
    #else
    private let height: CGFloat = 44, minimum: CGFloat = 76
    #endif

    private var speed: Binding<Double> {
        Binding(get: { music.audiobookSpeed }, set: { music.setAudiobookSpeed($0) })
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(MusicListeningSpeed.label(music.audiobookSpeed))
                .font(.largeTitle.weight(.semibold)).monospacedDigit()
                .accessibilityHidden(true)
            HStack {
                Slider(value: speed, in: MusicListeningSpeed.range) { Text(L10n.text("Playback Speed")) }
                    .labelsHidden()
                    .accessibilityValue(MusicListeningSpeed.label(music.audiobookSpeed))
                    .accessibilityIdentifier("music.speedSlider")
                Stepper(L10n.text("Playback Speed"), value: speed, in: MusicListeningSpeed.range, step: MusicListeningSpeed.step)
                    .labelsHidden().fixedSize()
                    .accessibilityValue(MusicListeningSpeed.label(music.audiobookSpeed))
                    .accessibilityIdentifier("music.speedStepper")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum))]) {
                ForEach(MusicListeningSpeed.presets, id: \.self) { preset in
                    let selected = music.audiobookSpeed == preset
                    Button { music.setAudiobookSpeed(preset) } label: {
                        Text(MusicListeningSpeed.label(preset))
                            .font(.body.monospacedDigit().weight(selected ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: height)
                            .background(.primary.opacity(selected ? 0.14 : 0.05), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding()
        .disabled(!music.offersSpeed)
    }
}

#if os(iOS)
/// Both Now Playing's speed badge and its menu reach the same control, with the old presets kept for quick changes.
struct MusicListeningSpeedSheet: View {
    let music: MusicPlaybackSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView { MusicListeningSpeedControls(music: music) }
                .navigationTitle(L10n.text("Playback Speed"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Done")) { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
#endif
#endif
