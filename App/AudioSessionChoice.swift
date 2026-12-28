import Foundation
import TVCore
#if !os(macOS)
import AVFoundation

extension SilentSwitch.Session {
    /// This choice as the system names it (#7707).
    var avCategory: AVAudioSession.Category {
        switch category {
        case .playback: .playback
        case .soloAmbient: .soloAmbient
        case .ambient: .ambient
        }
    }

    var avMode: AVAudioSession.Mode { movieMode ? .moviePlayback : .default }

    var avOptions: AVAudioSession.CategoryOptions { mixesWithOthers ? [.mixWithOthers] : [] }

    /// Ask the system for this session, without activating it: each player activates as it did
    /// before, and reports a refusal its own way.
    func apply() throws {
        try AVAudioSession.sharedInstance().setCategory(avCategory, mode: avMode, options: avOptions)
    }
}
#endif
