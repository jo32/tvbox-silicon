import AVFoundation
import Foundation
import Testing
@testable import TVCore
import TVMedia

/// Runs audio through the sound processor offline, block by block as the tap does, non-interleaved.
private struct Rig {
    let processor: MusicSoundProcessor
    let rate: Double
    let channels: Int

    init(_ settings: MusicSoundSettings, rate: Double = 48_000, channels: Int = 2, level: Double = 0, neutral: Bool = false) {
        processor = MusicSoundProcessor(settings: settings, level: level, startsNeutral: neutral)!
        self.rate = rate
        self.channels = channels
        processor.prepare(rate: rate, channels: channels)
    }

    /// Processes `input` (per channel) in blocks of `block` frames from item time `start`; `between` runs before each block.
    func run(_ input: [[Float]], block: Int = 512, start: Double = 0, between: ((Int) -> Void)? = nil) -> [[Float]] {
        let frames = input[0].count
        var output = input
        let list = AudioBufferList.allocate(maximumBuffers: channels)
        defer { free(list.unsafeMutablePointer) }
        let buffers = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
        defer { buffers.forEach { $0.deallocate() } }
        var offset = 0
        while offset < frames {
            let n = min(block, frames - offset)
            between?(offset)
            for c in 0..<channels {
                for i in 0..<n { buffers[c][i] = input[c][offset + i] }
                list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: buffers[c])
            }
            processor.process(list.unsafeMutablePointer, frames: n, start: start + Double(offset) / rate)
            for c in 0..<channels { for i in 0..<n { output[c][offset + i] = buffers[c][i] } }
            offset += n
        }
        return output
    }
}

private func sine(_ frequency: Double, amplitude: Double, seconds: Double, rate: Double, phase: Double = 0) -> [Float] {
    (0..<Int(seconds * rate)).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate + phase)) }
}

/// The amplitude of `frequency` in `signal[from...]`, by least squares on a sine and a cosine.
private func amplitude(of frequency: Double, in signal: [Float], from: Int, rate: Double) -> Double {
    var ss = 0.0, cc = 0.0, sc = 0.0, ys = 0.0, yc = 0.0
    for n in from..<signal.count {
        let w = 2 * .pi * frequency * Double(n) / rate
        let s = sin(w), c = cos(w), y = Double(signal[n])
        ss += s * s; cc += c * c; sc += s * c; ys += y * s; yc += y * c
    }
    let det = ss * cc - sc * sc
    let a = (ys * cc - yc * sc) / det, b = (yc * ss - ys * sc) / det
    return (a * a + b * b).squareRoot()
}

/// Pink noise (Paul Kellett's filter), peak-normalised to `peak`.
private func pinkNoise(seconds: Double, rate: Double, peak: Double, seed: UInt64) -> [Float] {
    var generator = SeededGenerator(seed: seed)
    var b = [Double](repeating: 0, count: 7)
    var out = [Double]()
    for _ in 0..<Int(seconds * rate) {
        let white = Double.random(in: -1...1, using: &generator)
        b[0] = 0.99886 * b[0] + white * 0.0555179; b[1] = 0.99332 * b[1] + white * 0.0750759
        b[2] = 0.96900 * b[2] + white * 0.1538520; b[3] = 0.86650 * b[3] + white * 0.3104856
        b[4] = 0.55000 * b[4] + white * 0.5329522; b[5] = -0.7616 * b[5] - white * 0.0168980
        out.append(b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + white * 0.5362)
        b[6] = white * 0.115926
    }
    let top = out.map(abs).max() ?? 1
    return out.map { Float($0 / top * peak) }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private func settings(_ bands: [Double], preamp: Double = 0) -> MusicSoundSettings {
    var settings = MusicSoundSettings()
    settings.equalizer = true
    settings.curve = MusicEqualizerCurve(bands: bands, preamp: preamp)
    settings.preset = nil
    return settings
}

@Suite("Music sound processing")
struct MusicSoundTests {
    @Test("Off, the processor leaves every sample as it was, with no delay")
    func offIsUntouched() {
        let input = [pinkNoise(seconds: 0.5, rate: 48_000, peak: 1.2, seed: 1), pinkNoise(seconds: 0.5, rate: 48_000, peak: 0.9, seed: 2)]
        let output = Rig(MusicSoundSettings()).run(input)
        #expect(output == input)
    }

    @Test("A flat equalizer with neutral effects is bit-identical, only delayed by the limiter's look-ahead")
    func flatIsBitIdentical() {
        for rate in [44_100.0, 48_000, 96_000] {
            // Overs above full scale stay as they were too: nothing is limited when nothing is boosted.
            let input = [pinkNoise(seconds: 0.5, rate: rate, peak: 1.3, seed: 3), pinkNoise(seconds: 0.5, rate: rate, peak: 0.7, seed: 4)]
            var flat = settings(Array(repeating: 0, count: 10))
            flat.width = 1; flat.bass = 0
            let rig = Rig(flat, rate: rate)
            let latency = rig.processor.latency
            #expect(latency > 0 && Double(latency) / rate < 0.002)
            let output = rig.run(input, block: 333)
            for c in 0..<2 {
                let shifted = Array(input[c][0..<(input[c].count - latency)])
                #expect(Array(output[c][latency...]) == shifted, "rate \(rate) channel \(c)")
            }
        }
    }

    @Test("The designed filters put every band centre on its slider")
    func designHitsTheSliders() {
        var generator = SeededGenerator(seed: 7)
        let cases = MusicSoundPreset.presets.map(\.curve.bands) + (0..<20).map { _ in (0..<10).map { _ in Double.random(in: -12...12, using: &generator) } }
            + [Array(repeating: 12, count: 10), Array(repeating: -12, count: 10), [12, -12, 12, -12, 12, -12, 12, -12, 12, -12]]
        for rate in [44_100.0, 48_000, 96_000] {
            for sliders in cases {
                let gains = MusicEqualizerDesign.filterGains(for: sliders, rate: rate)
                for band in 0..<10 {
                    let response = (0..<10).reduce(0.0) {
                        $0 + yx_sound_band_response_db(Int32($1), gains[$1], MusicEqualizerDesign.q, rate, MusicEqualizerDesign.frequencies[band])
                    }
                    #expect(abs(response - sliders[band]) < 0.05, "rate \(rate) band \(band): \(response) for \(sliders[band])")
                }
            }
        }
    }

    @Test("Sines at the band centres come out at their sliders within 0.5 dB", arguments: [44_100.0, 48_000, 96_000])
    func measuredBandGains(rate: Double) {
        var generator = SeededGenerator(seed: UInt64(rate))
        let curves = MusicSoundPreset.presets.map(\.curve.bands) + (0..<3).map { _ in (0..<10).map { _ in Double.random(in: -12...12, using: &generator) } }
            + [[12, 0, 0, 0, 0, 0, 0, 0, 0, -12]]
        for bands in curves {
            let sound = settings(bands)
            let shift = MusicEqualizerDesign.parameters(sound, rate: rate).gain_db
            for band in 0..<10 {
                let frequency = MusicEqualizerDesign.frequencies[band]
                let input = sine(frequency, amplitude: 0.05, seconds: 0.45, rate: rate)
                let output = Rig(sound, rate: rate, channels: 1).run([input])[0]
                let settle = Int(0.25 * rate)
                let gain = 20 * log10(amplitude(of: frequency, in: output, from: settle, rate: rate) / amplitude(of: frequency, in: input, from: settle, rate: rate))
                #expect(abs(gain - (bands[band] + shift)) <= 0.5, "\(rate) Hz, band \(band): \(gain) dB, wanted \(bands[band] + shift)")
            }
        }
    }

    @Test("Nothing comes out above the ceiling, every preset at its most and every effect up")
    func noOvers() {
        let rate = 48_000.0
        let noise = [pinkNoise(seconds: 1, rate: rate, peak: 1, seed: 11), pinkNoise(seconds: 1, rate: rate, peak: 1, seed: 12)]
        var curves = MusicSoundPreset.presets.map { preset in preset.curve.bands.map { $0 * 2 } }
        curves.append(Array(repeating: 12, count: 10))
        for bands in curves {
            var sound = settings(bands, preamp: 12)
            sound.bass = 1; sound.vocal = 1; sound.width = 2; sound.crossfeed = 0; sound.levelling = true
            let output = Rig(sound, rate: rate, level: 6).run(noise)
            let peak = output.flatMap { $0 }.map { abs(Double($0)) }.max() ?? 0
            #expect(peak <= MusicEqualizerDesign.ceiling + 1e-6, "peak \(peak) for \(bands)")
            #expect(peak > 0.5)
        }
        // A full-scale low sine into +12 dB of bass.
        var bass = settings([12, 12, 12, 0, 0, 0, 0, 0, 0, 0], preamp: 12)
        bass.bass = 1
        let low = sine(50, amplitude: 1, seconds: 0.5, rate: rate)
        let out = Rig(bass, rate: rate).run([low, low])
        #expect((out.flatMap { $0 }.map { abs(Double($0)) }.max() ?? 0) <= MusicEqualizerDesign.ceiling + 1e-6)
    }

    /// The largest second difference of `signal` in `range`: a click or a step shows as a spike in it.
    private func roughness(_ signal: [Float], _ range: Range<Int>) -> Double {
        range.dropFirst(2).map { abs(Double(signal[$0]) - 2 * Double(signal[$0 - 1]) + Double(signal[$0 - 2])) }.max() ?? 0
    }

    @Test("Moving sliders and switching presets glide: no step, no click")
    func smoothChanges() {
        let rate = 48_000.0
        let input = sine(1000, amplitude: 0.2, seconds: 1.2, rate: rate)
        let rig = Rig(settings(Array(repeating: 0, count: 10)), rate: rate, channels: 1)
        // At block starts, where the tap hands over buffers.
        let at = { (seconds: Double) in Int(seconds * rate) / 256 * 256 }
        let changes: [Int: MusicSoundSettings] = [
            at(0.2): settings([0, 0, 0, 0, 0, -12, 0, 0, 0, 0]),
            at(0.45): MusicSoundPreset.presets.first { $0.id == "rock" }.map { settings($0.curve.bands) }!,
            at(0.7): settings([0, 0, 0, 0, 0, 12, 0, 0, 0, 0]),
            at(0.95): settings(Array(repeating: 0, count: 10)),
        ]
        let output = rig.run([input], block: 256) { offset in
            if let change = changes[offset] { rig.processor.update(change) }
        }[0]
        // A sine's second difference is (2π f / rate)² times its amplitude. With the automatic headroom no setting
        // raises 1 kHz above the input, so a spike over that would be a step or a click.
        let unit = pow(2 * .pi * 1000 / rate, 2)
        #expect(roughness(output, 100..<output.count) <= 0.2 * unit * 1.25)
        // Each change took effect: 1 kHz 12 dB down after the first.
        let cut = amplitude(of: 1000, in: Array(output[0..<Int(0.44 * rate)]), from: Int(0.35 * rate), rate: rate)
        #expect(abs(20 * log10(cut / 0.2) + 12) < 0.5)
    }

    @Test("Switching the processor on mid-song crossfades from the untouched sound; switched off, it stays neutral")
    func switchingIsSmooth() {
        let rate = 48_000.0
        let input = sine(440, amplitude: 0.5, seconds: 1.6, rate: rate)
        let on = settings([0, 0, 0, 0, -3, 0, 0, 0, 0, 0])
        let rig = Rig(MusicSoundSettings(), rate: rate, channels: 1)
        let output = rig.run([input], block: 128) { offset in
            if offset == 128 * 100 { rig.processor.update(on) }
            if offset == 128 * 250 { rig.processor.update(MusicSoundSettings()) }
        }[0]
        let unit = pow(2 * .pi * 440 / rate, 2)
        #expect(roughness(output, 2..<output.count) <= 0.5 * unit * 1.25)
        // Untouched before; after, a neutral copy (the look-ahead's delay stays until the song ends, so nothing jumps).
        let latency = rig.processor.latency
        #expect(Array(output[0..<(128 * 100)]) == Array(input[0..<(128 * 100)]))
        // Once the glide back to neutral (30 ms time constant) has settled exactly, some 15 time constants on.
        let tail = Int(1.3 * rate)
        #expect(Array(output[tail...]) == Array(input[(tail - latency)..<(input.count - latency)]))
    }

    @Test("A song put under the processor mid-song glides in from neutral")
    func neutralStart() {
        let rate = 48_000.0
        let input = sine(1000, amplitude: 0.2, seconds: 0.3, rate: rate)
        let output = Rig(settings([0, 0, 0, 0, 0, 12, 0, 0, 0, 0]), rate: rate, channels: 1, neutral: true).run([input])[0]
        let unit = pow(2 * .pi * 1000 / rate, 2)
        #expect(roughness(output, 2..<output.count) <= 0.2 * 4 * unit * 1.1)
        #expect(abs(Double(output[1]) - Double(input[1])) < 1e-3)
    }

    @Test("Mono content passes crossfeed and width untouched")
    func monoCompatible() {
        let rate = 48_000.0
        let mono = pinkNoise(seconds: 0.3, rate: rate, peak: 0.5, seed: 21)
        var sound = MusicSoundSettings()
        sound.crossfeed = 1; sound.width = 2
        let rig = Rig(sound, rate: rate)
        let output = rig.run([mono, mono])
        let latency = rig.processor.latency
        // Widening keeps headroom for hard-panned sounds, which it raises; centred ones only get that headroom.
        let scale = Float(pow(10, MusicEqualizerDesign.parameters(sound, rate: rate).gain_db / 20))
        for c in 0..<2 {
            for n in stride(from: latency + 2000, to: mono.count, by: 7) {
                #expect(abs(output[c][n] - mono[n - latency] * scale) < 1e-5)
            }
        }
    }

    @Test("Width 0 folds to mono; crossfeed sends lows to the other ear")
    func stereoEffects() {
        let rate = 48_000.0
        let left = sine(200, amplitude: 0.3, seconds: 0.4, rate: rate), silent = [Float](repeating: 0, count: left.count)
        var narrow = MusicSoundSettings(); narrow.width = 0
        let folded = Rig(narrow, rate: rate).run([left, silent])
        #expect(abs(amplitude(of: 200, in: folded[0], from: 9000, rate: rate) - amplitude(of: 200, in: folded[1], from: 9000, rate: rate)) < 1e-4)
        var cross = MusicSoundSettings(); cross.crossfeed = 1
        let fed = Rig(cross, rate: rate).run([left, silent])
        let crossed = 20 * log10(amplitude(of: 200, in: fed[1], from: 9000, rate: rate) / amplitude(of: 200, in: fed[0], from: 9000, rate: rate))
        #expect(crossed > -6 && crossed < -3.5)
    }

    @Test("Fades follow equal-power curves on the song's own clock")
    func fades() {
        let rate = 48_000.0
        let input = sine(1000, amplitude: 0.5, seconds: 2, rate: rate)
        var sound = MusicSoundSettings(); sound.crossfade = true
        let rig = Rig(sound, rate: rate, channels: 1)
        rig.processor.fadeOut(from: 10.5, over: 1)
        let output = rig.run([input], start: 10)[0]
        let latency = rig.processor.latency
        func level(at time: Double) -> Double {
            let index = Int((time - 10) * rate) + latency
            return amplitude(of: 1000, in: Array(output[(index - 240)..<(index + 240)]), from: 0, rate: rate) / 0.5
        }
        #expect(abs(level(at: 10.3) - 1) < 0.01)
        #expect(abs(level(at: 11.0) - cos(.pi / 4)) < 0.02)
        #expect(level(at: 11.7) < 0.001)
        let (out, inGain) = MusicCrossfade.gains(0.37)
        #expect(abs(out * out + inGain * inGain - 1) < 1e-12)
    }

    @Test("The fade-in starts at the first sound, after a silent lead-in")
    func fadeInFromFirstSound() {
        let rate = 48_000.0
        let input = [Float](repeating: 0, count: Int(0.5 * rate)) + sine(1000, amplitude: 0.5, seconds: 1.5, rate: rate)
        var sound = MusicSoundSettings(); sound.crossfade = true
        let rig = Rig(sound, rate: rate, channels: 1)
        rig.processor.fadeIn(over: 1)
        let output = rig.run([input])[0]
        #expect(abs((rig.processor.firstSound ?? 0) - 0.5) < 0.001)
        let latency = rig.processor.latency
        let middle = Int(1.0 * rate) + latency
        let level = amplitude(of: 1000, in: Array(output[(middle - 240)..<(middle + 240)]), from: 0, rate: rate) / 0.5
        #expect(abs(level - sin(.pi / 4)) < 0.02)
    }

    @Test("The processor reports where the input went quiet")
    func quietTracking() {
        let rate = 48_000.0
        let input = sine(500, amplitude: 0.3, seconds: 1, rate: rate) + [Float](repeating: 0.0001, count: Int(rate))
        let rig = Rig(MusicSoundSettings(), rate: rate, channels: 1)
        _ = rig.run([input], start: 100)
        #expect(abs((rig.processor.quietSince ?? 0) - 101) < 0.002)
        #expect(abs((rig.processor.processedTime ?? 0) - 102) < 0.001)
    }
}

@Suite("Music loudness")
struct MusicLoudnessTests {
    private func measure(_ channels: [[Float]], rate: Double) -> MusicLoudnessMeasure? {
        let meter = MusicLoudnessMeter()!
        meter.prepare(rate: rate, channels: channels.count)
        let list = AudioBufferList.allocate(maximumBuffers: channels.count)
        defer { free(list.unsafeMutablePointer) }
        let block = 1000
        let buffers = channels.map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
        defer { buffers.forEach { $0.deallocate() } }
        var offset = 0
        while offset < channels[0].count {
            let n = min(block, channels[0].count - offset)
            for c in channels.indices {
                for i in 0..<n { buffers[c][i] = channels[c][offset + i] }
                list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: buffers[c])
            }
            meter.add(list.unsafeMutablePointer, frames: n)
            offset += n
        }
        return meter.measure
    }

    @Test("EBU Tech 3341 reference: a stereo 1 kHz sine at -23 dBFS measures -23 LUFS", arguments: [44_100.0, 48_000, 96_000])
    func reference(rate: Double) throws {
        for level in [-23.0, -33.0] {
            let tone = sine(1000, amplitude: pow(10, level / 20), seconds: 20, rate: rate)
            let measured = try #require(measure([tone, tone], rate: rate))
            #expect(abs(measured.lufs - level) < 0.1, "\(rate) Hz: \(measured.lufs)")
        }
    }

    @Test("Silence and very quiet stretches are gated out")
    func gating() throws {
        let rate = 48_000.0
        let tone = sine(1000, amplitude: pow(10, -23.0 / 20), seconds: 10, rate: rate)
        let quiet = sine(1000, amplitude: pow(10, -60.0 / 20), seconds: 10, rate: rate)
        let measured = try #require(measure([tone + quiet, tone + quiet], rate: rate))
        #expect(abs(measured.lufs + 23) < 0.15)
        #expect(abs(measured.seconds - 20) < 0.01)
    }

    @Test("Levelling gains stay in range and under the peak")
    func levellingGain() {
        #expect(MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: -8, peak: 1, seconds: 200)) == -6)
        #expect(MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: -40, peak: 0.1, seconds: 200)) == 6)
        // A quiet song with a loud peak: raised only as far as the peak allows.
        let raised = MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: -20, peak: 0.8, seconds: 200))
        #expect(raised > 0 && 0.8 * pow(10, raised / 20) <= MusicEqualizerDesign.ceiling + 1e-9)
        #expect(MusicLevelling.decibels("-6.54 dB") == -6.54)
        #expect(MusicLevelling.decibels("+2.1dB") == 2.1)
        let tags = MusicLevelling.replayGain(in: [("REPLAYGAIN_TRACK_GAIN", "-7.00 dB"), ("replaygain_track_peak", "0.98")])
        #expect(tags?.gain == -7 && tags?.peak == 0.98)
        #expect(MusicLevelling.gain(replayGain: -7, peak: 0.98) == -3)
    }

    @Test("Measures are kept by song and give a typical gain")
    func store() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "loudness-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MusicLoudnessStore(database: LookupDatabase.open(url: url))
        #expect(store.measure(for: "qq:1") == nil)
        for (index, lufs) in [-8.0, -10, -12, -9].enumerated() {
            store.save(MusicLoudnessMeasure(lufs: lufs, peak: 1, seconds: 180), for: "qq:\(index)")
        }
        store.flush()
        #expect(store.measure(for: "qq:1")?.lufs == -10)
        // Gains -6, -5, -4 and -2 dB (to -14 LUFS): the median is between the middle two.
        #expect(store.typicalGain() == -4.5)
    }

    @Test("A downloaded file is measured offline")
    func measureFile() async throws {
        let rate = 44_100.0
        let url = FileManager.default.temporaryDirectory.appending(path: "tone-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeWAV(url, [sine(1000, amplitude: pow(10, -20.0 / 20), seconds: 6, rate: rate)], rate: rate)
        let measured = try #require(await MusicLevelling.measure(file: url))
        // Mono counts as one channel: 3 dB under the same tone in stereo.
        #expect(abs(measured.lufs - (-23)) < 0.15)
        #expect(abs(measured.peak - pow(10, -20.0 / 20)) < 0.001)
    }
}

func writeWAV(_ url: URL, _ channels: [[Float]], rate: Double) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels.count))!
    let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                                           AVNumberOfChannelsKey: channels.count, AVLinearPCMBitDepthKey: 32,
                                                           AVLinearPCMIsFloatKey: true],
                               commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(channels[0].count))!
    buffer.frameLength = AVAudioFrameCount(channels[0].count)
    for c in channels.indices { for i in channels[c].indices { buffer.floatChannelData![c][i] = channels[c][i] } }
    try file.write(from: buffer)
}

@Suite("Music crossfade")
struct MusicCrossfadeTests {
    private func track(_ id: String, album: String?, artist: String = "A") -> TVCore.MusicTrack {
        TVCore.MusicTrack(platform: .qq, songID: id, title: id, artists: [artist], album: album, duration: 200)
    }

    @Test("Never inside an album played in order; between other songs")
    func albumContinuity() {
        let a = track("1", album: "Live"), b = track("2", album: "Live"), c = track("3", album: "Other")
        let queue = MusicQueue(tracks: [a, b, c])
        #expect(MusicCrossfade.continuesAlbum(a, b, queue: queue, shuffled: false))
        #expect(!MusicCrossfade.continuesAlbum(a, b, queue: queue, shuffled: true))
        #expect(!MusicCrossfade.continuesAlbum(b, c, queue: queue, shuffled: false))
        // Same album title, other artist: a different album.
        #expect(!MusicCrossfade.continuesAlbum(a, track("4", album: "Live", artist: "B"), queue: queue, shuffled: false))
        #expect(!MusicCrossfade.applies(current: a, next: b, queue: queue, shuffled: false, repeatOne: false, duration: 200, seconds: 6))
        #expect(MusicCrossfade.applies(current: b, next: c, queue: queue, shuffled: false, repeatOne: false, duration: 200, seconds: 6))
        #expect(!MusicCrossfade.applies(current: b, next: c, queue: queue, shuffled: false, repeatOne: true, duration: 200, seconds: 6))
        // Too short for the fade.
        #expect(!MusicCrossfade.applies(current: b, next: c, queue: queue, shuffled: false, repeatOne: false, duration: 20, seconds: 6))
    }

    @Test("The fade starts on time, or early once the song has gone quiet")
    func start() {
        #expect(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: nil, now: 190) == nil)
        #expect(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: nil, now: 194.1) == 194.1)
        #expect(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: 185, now: 186) == nil)
        #expect(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: 185, now: 186.6) == 186.6)
        // Quiet long before the end is a quiet passage, not the end.
        #expect(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: 100, now: 150) == nil)
    }
}

@Suite("Music sound settings")
struct MusicSoundSettingsTests {
    @Test("Off by default, and saved settings come back clamped")
    func defaultsAndPersistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "sound-\(UUID().uuidString)"))
        let loaded = MusicSoundSettings.load(defaults)
        #expect(!loaded.processes && !loaded.equalizer && !loaded.levelling && !loaded.crossfade && !loaded.mixWithOthers)
        var changed = loaded
        changed.equalizer = true
        changed.curve = MusicEqualizerCurve(bands: [20, -20, 1], preamp: 3)
        changed.crossfadeSeconds = 30
        changed.mixWithOthers = true
        changed.save(defaults)
        let again = MusicSoundSettings.load(defaults)
        #expect(again.curve.bands == [12, -12, 1, 0, 0, 0, 0, 0, 0, 0])
        #expect(again.crossfadeSeconds == 12)
        // An old or partial entry keeps the defaults for what it lacks.
        defaults.set(Data(#"{"levelling":true}"#.utf8), forKey: MusicSoundSettings.key)
        let partial = MusicSoundSettings.load(defaults)
        #expect(partial.levelling && partial.width == 1 && !partial.equalizer && !partial.mixWithOthers)
        // Playing alongside other apps is kept, and is not a sound process on its own (#8266).
        #expect(again.mixWithOthers)
        var onlyMix = MusicSoundSettings(); onlyMix.mixWithOthers = true
        #expect(!onlyMix.processes)
    }

    @Test("The listener's presets are kept, at most 30")
    func customPresets() throws {
        let defaults = try #require(UserDefaults(suiteName: "presets-\(UUID().uuidString)"))
        let many = (0..<40).map { MusicSoundPreset(id: "custom.\($0)", name: "Mine \($0)", curve: .flat) }
        MusicSoundSettings.savePresets(many, defaults)
        #expect(MusicSoundSettings.loadPresets(defaults).count == 30)
        #expect(MusicSoundPreset.presets.count == 14)
    }

    @Test("Automatic headroom takes the highest boost off the input")
    func headroom() {
        var sound = settings([6, 5.5, 4.5, 2.5, 1, 0, 0, 0, 0, 0])
        let params = MusicEqualizerDesign.parameters(sound, rate: 48_000)
        #expect(params.gain_db < -5.9 && params.gain_db > -7)
        #expect(params.limit == 1 && params.active == 1)
        sound.equalizer = false
        let off = MusicEqualizerDesign.parameters(sound, rate: 48_000)
        #expect(off.gain_db == 0 && off.limit == 0 && off.active == 0)
    }
}
