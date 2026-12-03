/// The system's audio interruptions: a call, an alarm or Siri takes the sound away while the video
/// plays on, and the system says when it may come back (#4216). The video keeps its picture and
/// loses its sound, which reads as a broken video rather than a mute the system asked for.
public struct PlaybackInterruption: Sendable {
    private var resumes = false

    /// The system took the sound away.
    public mutating func began(playing: Bool) {
        resumes = playing
    }

    /// The viewer paused the video while the system was interrupting it: it stays paused.
    public mutating func viewerPaused() {
        resumes = false
    }

    /// The interruption ended: the video goes on with its sound when the system says it may.
    public mutating func ended(shouldResume: Bool) -> Bool {
        defer { resumes = false }
        return resumes && shouldResume
    }
}
