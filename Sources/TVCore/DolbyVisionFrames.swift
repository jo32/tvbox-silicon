import CoreImage
import CoreVideo
import Foundation
import TVMedia

/// Dolby Vision 5 frames taken from AVPlayer, in their real colours. An `AVPlayerItemVideoOutput` hands them out as they
/// are coded, in Dolby\x27s own IPT, whatever colours it is asked for: read as HDR10 a face is purple and a coat green
/// (#10853). Each frame has its metadata attached (the RPU), which says how it becomes BT.2020 PQ. That is done here as a
/// colour cube in Core Image, which also works while the app is in the background, where Metal is refused.
/// For one thread at a time.
public final class DolbyVisionFrames {
    private let dimension: Int
    private var metadata: Data?
    private var mapping = TVMReshaping()
    private var cube: Data?

    /// `dimension`: the cube\x27s size along each side. A still picture deserves a finer one than a small moving one.
    public init(dimension: Int = 33) { self.dimension = dimension }

    /// `buffer`\x27s picture; nil when it isn\x27t Dolby Vision 5, and any reader has its colours right.
    public func image(_ buffer: CVPixelBuffer) -> CIImage? {
        guard let found = CVBufferCopyAttachment(buffer, "DolbyVisionRPUData" as CFString, nil) as? Data else { return nil }
        if found != metadata {
            metadata = found
            read(found)
        }
        guard let cube, let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ) else { return nil }
        // Core Image makes RGB of the samples by this matrix, and the first filter takes that back.
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        let (r, g, b) = (0.2627, 0.6780, 0.0593), unit = 1023.0 / 1024
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r * unit, y: g * unit, z: b * unit, w: 0),
                "inputGVector": CIVector(x: -r / 1.8814 * unit, y: -g / 1.8814 * unit, z: (1 - b) / 1.8814 * unit, w: 0),
                "inputBVector": CIVector(x: (1 - r) / 1.4746 * unit, y: -g / 1.4746 * unit, z: -b / 1.4746 * unit, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0.5, z: 0.5, w: 0),
            ])
            .applyingFilter("CIColorCube", parameters: ["inputCubeDimension": dimension, "inputCubeData": cube])
            .matchedToWorkingSpace(from: pq)
    }

    private func read(_ metadata: Data) {
        var new = TVMReshaping()
        let result = metadata.withUnsafeBytes { tvm_dovi_reshaping($0.bindMemory(to: UInt8.self).baseAddress, metadata.count, &new) }
        // 2: the frame before says it. One that can\x27t be read is taken as that one too.
        if result == 0 { cube = nil }
        guard result == 1 else { return }
        // The same through a scene, and mostly through a film.
        if cube != nil, withUnsafeBytes(of: &new, { new in withUnsafeBytes(of: &mapping) { $0.elementsEqual(new) } }) { return }
        mapping = new
        let count = dimension, last = Float(dimension - 1)
        var values = [Float](repeating: 1, count: count * count * count * 4)
        values.withUnsafeMutableBufferPointer { values in
            nonisolated(unsafe) let values = values, new = new
            DispatchQueue.concurrentPerform(iterations: count) { z in
                var mapping = new, rgb: [Float] = [0, 0, 0]
                for y in 0..<count {
                    for x in 0..<count {
                        let sample = [Float(x) / last, Float(y) / last, Float(z) / last]
                        tvm_dovi_pixel(&mapping, sample, &rgb)
                        let at = (x + (y + z * count) * count) * 4
                        for c in 0..<3 { values[at + c] = min(max(rgb[c], 0), 1) }
                    }
                }
            }
        }
        cube = values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
