import Foundation
import TVMedia

/// The equalizer's ten sliders and its preamp, dB: what the listener sets, not the filters' own gains
/// (`MusicEqualizerDesign` turns one into the other). See Docs/music-audio-effects.md.
public struct MusicEqualizerCurve: Codable, Hashable, Sendable {
    public var bands: [Double]
    public var preamp: Double

    public init(bands: [Double], preamp: Double = 0) {
        self.bands = (0..<MusicEqualizerDesign.bandCount).map { bands.indices.contains($0) ? MusicEqualizerDesign.clamp(bands[$0]) : 0 }
        self.preamp = MusicEqualizerDesign.clamp(preamp)
    }

    public static let flat = MusicEqualizerCurve(bands: Array(repeating: 0, count: MusicEqualizerDesign.bandCount))
    public var isFlat: Bool { preamp == 0 && bands.allSatisfy { $0 == 0 } }
}

/// A named equalizer setting: one of the app's, or one the listener saved.
public struct MusicSoundPreset: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// The listener's name for a preset they saved; nil for the app's own, which are named by `id`.
    public var name: String?
    public var curve: MusicEqualizerCurve

    public init(id: String, name: String? = nil, curve: MusicEqualizerCurve) {
        self.id = id; self.name = name; self.curve = curve
    }

    public var isCustom: Bool { name != nil }

    /// The app's presets, octave bands 31 Hz to 16 kHz.
    public static let presets: [MusicSoundPreset] = [
        preset("flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        preset("bassBoost", [6, 5.5, 4.5, 2.5, 1, 0, 0, 0, 0, 0]),
        preset("bassReducer", [-6, -5.5, -4.5, -2.5, -1, 0, 0, 0, 0, 0]),
        preset("trebleBoost", [0, 0, 0, 0, 0, 1, 2.5, 4, 5, 6]),
        preset("vocal", [-2, -3, -2.5, 1, 3.5, 3.5, 3, 1.5, 0, -1]),
        preset("rock", [5, 4, 3, 1.5, -0.5, -1, 0.5, 2.5, 3.5, 4.5]),
        preset("pop", [-1.5, -1, 0, 2, 4, 4, 2, 0, -1, -1.5]),
        preset("classical", [4.5, 3.5, 3, 2.5, -1.5, -1.5, 0, 2, 3, 3.5]),
        preset("jazz", [4, 3, 1.5, 2, -1.5, -1.5, 0, 1.5, 3, 3.5]),
        preset("electronic", [4.5, 4, 1, 0, -2, 2, 1, 1, 4, 5]),
        preset("acoustic", [4.5, 4.5, 3.5, 1, 2, 1.5, 3, 3.5, 3, 2]),
        // Equal-loudness compensation for listening quietly: the ear loses the lowest and highest notes first.
        preset("loudness", [6, 4.5, 2.5, 1, 0, 0, 0, 1, 2.5, 3.5]),
        // Small speakers can't move air below about 100 Hz: boost where they can still play, spare the rest.
        preset("smallSpeakers", [-3, 2, 4.5, 3, 1, 0, -0.5, -1, 0, 0]),
        // Less bass to carry through walls, voices a little forward.
        preset("lateNight", [-4, -3, -1.5, 0, 1, 2, 2.5, 1.5, 0, -1]),
    ]

    private static func preset(_ id: String, _ bands: [Double]) -> MusicSoundPreset {
        MusicSoundPreset(id: id, curve: MusicEqualizerCurve(bands: bands))
    }

    /// At most this many of the listener's own presets are kept.
    public static let customLimit = 30
}

/// How music should sound: the equalizer, effects, volume levelling and crossfade. Everything is off by default; off,
/// the player puts no tap on any song.
public struct MusicSoundSettings: Codable, Equatable, Sendable {
    public var equalizer = false
    public var curve = MusicEqualizerCurve.flat
    /// The preset the curve is, until a slider moves; nil once edited.
    public var preset: String? = "flat"
    /// 0...1 each.
    public var bass = 0.0
    public var vocal = 0.0
    public var crossfeed = 0.0
    /// 0...2, 1 as recorded.
    public var width = 1.0
    public var levelling = false
    public var crossfade = false
    /// Music plays alongside other apps instead of interrupting them (and being interrupted) (#8266).
    /// Not a sound process: it changes the audio session, not the song, so `processes` leaves it out.
    public var mixWithOthers = false
    public var crossfadeSeconds = 6.0

    public init() {}

    public var effectsOn: Bool { bass > 0 || vocal > 0 || crossfeed > 0 || width != 1 }
    /// Whether songs go through the sound processor at all.
    public var processes: Bool { equalizer || effectsOn || levelling || crossfade }
    /// Whether what the processor does changes the sound (beyond the crossfade's fades and levelling).
    public var shapes: Bool { (equalizer && !curve.isFlat) || effectsOn }

    public static let crossfadeRange = 1.0...12.0

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let base = MusicSoundSettings()
        equalizer = try values.decodeIfPresent(Bool.self, forKey: .equalizer) ?? base.equalizer
        curve = try values.decodeIfPresent(MusicEqualizerCurve.self, forKey: .curve).map { MusicEqualizerCurve(bands: $0.bands, preamp: $0.preamp) } ?? base.curve
        preset = try values.decodeIfPresent(String.self, forKey: .preset)
        bass = min(1, max(0, try values.decodeIfPresent(Double.self, forKey: .bass) ?? 0))
        vocal = min(1, max(0, try values.decodeIfPresent(Double.self, forKey: .vocal) ?? 0))
        crossfeed = min(1, max(0, try values.decodeIfPresent(Double.self, forKey: .crossfeed) ?? 0))
        width = min(2, max(0, try values.decodeIfPresent(Double.self, forKey: .width) ?? 1))
        levelling = try values.decodeIfPresent(Bool.self, forKey: .levelling) ?? false
        crossfade = try values.decodeIfPresent(Bool.self, forKey: .crossfade) ?? false
        mixWithOthers = try values.decodeIfPresent(Bool.self, forKey: .mixWithOthers) ?? false
        crossfadeSeconds = min(Self.crossfadeRange.upperBound, max(Self.crossfadeRange.lowerBound,
                               try values.decodeIfPresent(Double.self, forKey: .crossfadeSeconds) ?? 6))
    }

    /// Kept as one small entry in user defaults (a few hundred bytes).
    public static let key = "music.sound"
    public static let presetsKey = "music.sound.presets"

    public static func load(_ defaults: UserDefaults = .standard) -> MusicSoundSettings {
        guard let data = defaults.data(forKey: key), let settings = try? JSONDecoder().decode(MusicSoundSettings.self, from: data) else {
            return MusicSoundSettings()
        }
        return settings
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    public static func loadPresets(_ defaults: UserDefaults = .standard) -> [MusicSoundPreset] {
        guard let data = defaults.data(forKey: presetsKey), let presets = try? JSONDecoder().decode([MusicSoundPreset].self, from: data) else { return [] }
        return Array(presets.filter(\.isCustom).prefix(MusicSoundPreset.customLimit))
    }

    public static func savePresets(_ presets: [MusicSoundPreset], _ defaults: UserDefaults = .standard) {
        let kept = Array(presets.filter(\.isCustom).prefix(MusicSoundPreset.customLimit))
        if kept.isEmpty { defaults.removeObject(forKey: presetsKey) }
        else if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: presetsKey) }
    }
}

/// The equalizer's filters: one bell per octave band, their gains solved so the response at each band's centre is its
/// slider, whatever its neighbours do. Adjacent bells overlap by a few dB, so setting each filter to its slider would
/// miss by up to 3 dB on presets like Rock.
public enum MusicEqualizerDesign {
    public static let bandCount = Int(YX_SOUND_BANDS)
    /// 31.25 Hz to 16 kHz, octaves apart (ISO 266's 31.5 ... 16k).
    public static let frequencies: [Double] = (0..<bandCount).map { 1000 * pow(2, Double($0 - 5)) }
    public static let labels = ["31", "62", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    public static let q = 1.41
    public static let range = -12.0...12.0
    /// Peaks are held under -0.5 dBFS while the processor shapes the sound.
    public static let ceiling = pow(10, -0.5 / 20)

    static func clamp(_ value: Double) -> Double { value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : 0 }

    /// The filter gains that give `sliders` at the band centres at `rate`: Newton's method on the real digital
    /// response (a few iterations; the interaction is mild).
    public static func filterGains(for sliders: [Double], rate: Double = 48_000) -> [Double] {
        let n = bandCount
        let target = (0..<n).map { sliders.indices.contains($0) ? clamp(sliders[$0]) : 0 }
        guard target.contains(where: { $0 != 0 }) else { return target }
        var gains = target
        func response(_ gains: [Double], at band: Int) -> Double {
            (0..<n).reduce(0) { $0 + yx_sound_band_response_db(Int32($1), gains[$1], q, rate, frequencies[band]) }
        }
        for _ in 0..<8 {
            let error = (0..<n).map { target[$0] - response(gains, at: $0) }
            if error.allSatisfy({ abs($0) < 0.005 }) { break }
            // Jacobian: how each centre moves with each filter's gain.
            var jacobian = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
            let step = 0.01
            for j in 0..<n {
                for i in 0..<n {
                    let before = yx_sound_band_response_db(Int32(j), gains[j], q, rate, frequencies[i])
                    let after = yx_sound_band_response_db(Int32(j), gains[j] + step, q, rate, frequencies[i])
                    jacobian[i][j] = (after - before) / step
                }
            }
            guard let delta = solve(jacobian, error) else { break }
            for j in 0..<n { gains[j] = min(24, max(-24, gains[j] + delta[j])) }
        }
        return gains
    }

    /// Gaussian elimination with partial pivoting.
    static func solve(_ matrix: [[Double]], _ vector: [Double]) -> [Double]? {
        let n = vector.count
        var a = matrix, b = vector
        for column in 0..<n {
            guard let pivot = (column..<n).max(by: { abs(a[$0][column]) < abs(a[$1][column]) }), abs(a[pivot][column]) > 1e-12 else { return nil }
            a.swapAt(column, pivot); b.swapAt(column, pivot)
            for row in (column + 1)..<n {
                let factor = a[row][column] / a[column][column]
                guard factor != 0 else { continue }
                for k in column..<n { a[row][k] -= factor * a[column][k] }
                b[row] -= factor * b[column]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<n { sum -= a[row][k] * x[k] }
            x[row] = sum / a[row][row]
        }
        return x
    }

    /// The processor's parameters for `settings` at `rate`, with this song's levelling gain.
    public static func parameters(_ settings: MusicSoundSettings, rate: Double = 48_000, level: Double = 0, levelTau: Double = 0,
                                  active: Bool? = nil) -> YXSoundParams {
        var params = YXSoundParams()
        params.active = (active ?? settings.processes) ? 1 : 0
        params.band_q = q
        let gains = settings.equalizer ? filterGains(for: settings.curve.bands, rate: rate) : Array(repeating: 0, count: bandCount)
        withUnsafeMutableBytes(of: &params.band_db) { raw in
            let bands = raw.bindMemory(to: Double.self)
            for index in 0..<bandCount { bands[index] = gains[index] }
        }
        params.bass = settings.bass
        params.vocal = settings.vocal
        params.crossfeed = settings.crossfeed
        params.width = settings.width
        params.level_db = settings.levelling ? level : 0
        params.level_tau = levelTau
        // Automatic headroom: the shaping's highest boost comes off the input, so a boost never clips.
        let preamp = settings.equalizer ? settings.curve.preamp : 0
        params.gain_db = preamp - max(0, peakBoost(params, rate: rate))
        // Peaks are held under the ceiling whenever anything could raise them.
        params.limit = (settings.shapes || preamp > 0 || params.level_db > 0) ? 1 : 0
        params.ceiling = ceiling
        return params
    }

    /// The highest boost, dB, of the parameters' filters between 20 Hz and 20 kHz (1/24-octave steps), plus what a
    /// wider stereo image adds to the sides.
    public static func peakBoost(_ params: YXSoundParams, rate: Double) -> Double {
        var params = params
        var highest = -Double.infinity
        var frequency = 20.0
        while frequency <= min(20_000, rate * 0.45) {
            highest = max(highest, yx_sound_response_db(&params, rate, frequency))
            frequency *= pow(2, 1.0 / 24)
        }
        // A hard-panned sound comes out (1 + width) / 2 as loud on its side.
        if params.width > 1 { highest += 20 * log10((1 + params.width) / 2) }
        return highest.isFinite ? highest : 0
    }

    /// The equalizer's response, dB, at each of `frequencies`: the curve the editor draws (preamp included).
    public static func response(_ settings: MusicSoundSettings, at frequencies: [Double], rate: Double = 48_000) -> [Double] {
        var only = settings
        only.equalizer = true
        only.bass = 0; only.vocal = 0; only.crossfeed = 0; only.width = 1
        var params = parameters(only, rate: rate)
        return frequencies.map { yx_sound_response_db(&params, rate, $0) + only.curve.preamp }
    }
}
