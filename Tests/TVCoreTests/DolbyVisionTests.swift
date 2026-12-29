import CoreImage
import CoreVideo
import Foundation
import Testing
import TVMedia
@testable import TVCore

/// Dolby Vision 5 reshaped into BT.2020 PQ: `tvm_dovi_pixel` on the CPU, `tvm_compose` on the GPU.
struct DolbyVisionTests {
    /// A mapping that keeps its reshaped samples as they are: no offset, LMS and RGB unchanged.
    private func passThrough() -> TVMReshaping {
        var mapping = TVMReshaping()
        for i in [0, 4, 8] { mapping.set(\.toLMS, i, Float(1)); mapping.set(\.toRGB, i, Float(1)) }
        return mapping
    }

    private func pixel(_ mapping: TVMReshaping, _ y: Float, _ cb: Float, _ cr: Float) -> [Float] {
        var mapping = mapping
        let ycc = [y, cb, cr]
        var rgb = [Float](repeating: 0, count: 3)
        tvm_dovi_pixel(&mapping, ycc, &rgb)
        return rgb
    }

    @Test func samplesAreReshapedPieceByPiece() {
        var mapping = passThrough()
        // Y: x below 0.5, 0.1 + 0.5x + 0.4x² from there to 0.9.
        mapping.set(\.pieces, 0, Int32(2))
        for (i, pivot) in [Float(0), 0.5, 0.9].enumerated() { mapping.set(\.pivots, i, pivot) }
        mapping.set(\.poly, 1, Float(1))
        for (k, value) in [Float(0.1), 0.5, 0.4].enumerated() { mapping.set(\.poly, 3 + k, value) }
        // Cb: a regression on all three, of order 2: 0.2 + 0.1y + 0.2cb + 0.3cr + 0.5y².
        mapping.set(\.pieces, 1, Int32(1))
        mapping.set(\.pivots, 9 + 1, Float(1))
        mapping.set(\.method, 8, Int32(1))
        mapping.set(\.order, 8, Int32(2))
        mapping.set(\.mmrConstant, 8, Float(0.2))
        for (k, value) in [Float(0.1), 0.2, 0.3].enumerated() { mapping.set(\.mmr, 8 * 3 * 7 + k, value) }
        mapping.set(\.mmr, 8 * 3 * 7 + 7, Float(0.5))
        // Cr: 0.3 whatever it was.
        mapping.set(\.pieces, 2, Int32(1))
        mapping.set(\.pivots, 18 + 1, Float(1))
        mapping.set(\.poly, 16 * 3, Float(0.3))
        func close(_ a: [Float], _ b: [Float]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) < 0.001 } }
        #expect(close(pixel(mapping, 0.25, 0.5, 0.25), [0.25, 0.43125, 0.3]))
        // Y is held at its last pivot, also where Cb's regression reads it.
        #expect(close(pixel(mapping, 0.95, 0.5, 0.25), [0.874, 0.87, 0.3]))
        #expect(close(pixel(mapping, 0.75, 0.5, 0.25), [0.7, 0.73125, 0.3]))
    }

    @Test func theGPUMapsAsTheCPUDoes() throws {
        let file = try #require(Bundle.module.url(forResource: "remux-dv5-reshape", withExtension: "mkv", subdirectory: "Fixtures"))
        var error = [CChar](repeating: 0, count: 256)
        let input = try #require(tvm_open_file(file.path, &error, Int32(error.count)))
        defer { tvm_close(input) }
        var mapping = TVMReshaping()
        #expect(tvm_dovi_first(input, 0, &mapping) == 0)
        #expect(mapping.pieces.0 > 0 && mapping.pieces.1 > 0 && mapping.pieces.2 > 0 && mapping.offset.1 > 0.4)
        let composer = try #require(tvm_composer_create())
        defer { tvm_composer_free(composer) }
        let (width, height) = (64, 32)
        // A ramp of Y in each picture, its chroma the same throughout (so sampling it can't differ).
        for (cb, cr) in [(512, 512), (400, 600), (620, 450), (300, 300)] {
            let source = try buffer(width, height), target = try buffer(width, height)
            fill(source) { plane, x, y in plane == 0 ? 64 + (x + y * width) * 876 / (width * height - 1) : x % 2 == 0 ? cb : cr }
            #expect(tvm_compose(composer, &mapping, Unmanaged.passUnretained(source).toOpaque(), Unmanaged.passUnretained(target).toOpaque()) == 0)
            var worst = 0
            read(target) { luma, chroma in
                for y in 0..<height {
                    for x in 0..<width {
                        let rgb = pixel(mapping, Float(64 + (x + y * width) * 876 / (width * height - 1)) / 1024, Float(cb) / 1024, Float(cr) / 1024)
                        let expected = 0.2627 * rgb[0] + 0.678 * rgb[1] + 0.0593 * rgb[2]
                        worst = max(worst, abs(luma(x, y) - Int((64 + 876 * expected).rounded())))
                        if x % 2 == 0, y % 2 == 0 {
                            // Its chroma is the 2×2 block's average; a flat Cb and Cr give the same at each pixel only
                            // where Y is flat too, so the block's own four are averaged.
                            var sums: (Float, Float) = (0, 0)
                            for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                                let value = Float(64 + (x + dx + (y + dy) * width) * 876 / (width * height - 1)) / 1024
                                let c = pixel(mapping, value, Float(cb) / 1024, Float(cr) / 1024)
                                let luma = 0.2627 * c[0] + 0.678 * c[1] + 0.0593 * c[2]
                                sums.0 += (c[2] - luma) / 1.8814 / 4; sums.1 += (c[0] - luma) / 1.4746 / 4
                            }
                            worst = max(worst, abs(chroma(x / 2, y / 2, 0) - Int((512 + 896 * sums.0).rounded())))
                            worst = max(worst, abs(chroma(x / 2, y / 2, 1) - Int((512 + 896 * sums.1).rounded())))
                        }
                    }
                }
            }
            // Within a few 10-bit codes: the GPU's arithmetic is its own.
            #expect(worst <= 3, "cb=\(cb) cr=\(cr) worst=\(worst)")
        }
    }

    /// What AVFoundation attaches to a frame says the same as FFmpeg reads from the file, and gives a frame its colours
    /// back (#10853).
    @Test func framesFromThePlayerGetTheirColors() throws {
        let file = try #require(Bundle.module.url(forResource: "remux-dv5-reshape", withExtension: "mkv", subdirectory: "Fixtures"))
        var error = [CChar](repeating: 0, count: 256)
        let input = try #require(tvm_open_file(file.path, &error, Int32(error.count)))
        defer { tvm_close(input) }
        var expected = TVMReshaping()
        #expect(tvm_dovi_first(input, 0, &expected) == 0)
        // The first RPU in the file: a NAL unit of type 62 after its four-byte length.
        let bytes = try Data(contentsOf: file), start = try #require(bytes.range(of: Data([0x7C, 0x01, 0x19]))).lowerBound
        let size = bytes[(start - 4)..<start].reduce(0) { $0 << 8 | Int($1) }
        let rpu = Data(bytes[(start + 2)..<(start + size)])
        var read = TVMReshaping()
        #expect(rpu.withUnsafeBytes { tvm_dovi_reshaping($0.bindMemory(to: UInt8.self).baseAddress, rpu.count, &read) } == 1)
        let (one, other) = (withUnsafeBytes(of: &read) { Array($0.bindMemory(to: Float.self)) }, withUnsafeBytes(of: &expected) { Array($0.bindMemory(to: Float.self)) })
        #expect(zip(one, other).allSatisfy { abs($0 - $1) < 0.0001 })
        var broken = rpu
        broken[20] ^= 1
        #expect(broken.withUnsafeBytes { tvm_dovi_reshaping($0.bindMemory(to: UInt8.self).baseAddress, broken.count, &read) } == -1)

        let frames = DolbyVisionFrames(), context = CIContext(options: [.workingFormat: CIFormat.RGBAf])
        let space = try #require(CGColorSpace(name: CGColorSpace.itur_2100_PQ))
        for (y, cb, cr) in [(200, 512, 512), (400, 480, 560), (600, 540, 500), (700, 450, 600)] {
            let picture = try buffer(16, 16)
            // As AVFoundation gives them out: limited range, though they are coded in full range.
            fill(picture) { plane, x, _ in plane == 0 ? 64 + y * 876 / 1023 : 512 + ((x % 2 == 0 ? cb : cr) - 512) * 896 / 1023 }
            #expect(frames.image(picture) == nil)
            CVBufferSetAttachment(picture, "DolbyVisionRPUData" as CFString, rpu as CFData, .shouldPropagate)
            let image = try #require(frames.image(picture))
            var shown = [Float](repeating: 0, count: 4)
            context.render(image, toBitmap: &shown, rowBytes: 16, bounds: CGRect(x: 8, y: 8, width: 1, height: 1), format: .RGBAf, colorSpace: space)
            let right = pixel(expected, Float(y) / 1024, Float(cb) / 1024, Float(cr) / 1024)
            #expect(zip(shown, right).allSatisfy { abs($0 - $1) < 0.02 }, "\(shown) \(right)")
        }
    }

    /// A 10-bit 4:2:0 picture in limited range (`x420`) the GPU can use.
    private func buffer(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, attributes as CFDictionary, &buffer)
        return try #require(buffer)
    }

    /// Sets each 10-bit code: `value(plane, x, y)`, x counting Cb and Cr apart in the chroma plane.
    private func fill(_ buffer: CVPixelBuffer, _ value: (Int, Int, Int) -> Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!, stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let columns = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane == 0 ? 1 : 2)
            for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let row = (base + y * stride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<columns { row[x] = UInt16(value(plane, x, y) << 6) }
            }
        }
    }

    /// An RPU NAL unit (its header, then the payload) from Fixtures/dovi-rpu.
    private func rpu(_ name: String) throws -> [UInt8] {
        let file = try #require(Bundle.module.url(forResource: name, withExtension: "bin", subdirectory: "Fixtures/dovi-rpu"))
        return [0x7c, 0x01] + [UInt8](try Data(contentsOf: file)).dropFirst(4)
    }

    private func profile81(_ unit: [UInt8], lengthSize: Int32) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: unit.count + 1024)
        let size = tvm_dovi_unit_p81(unit, unit.count, lengthSize, &out, out.count)
        return size < 0 ? nil : Array(out.prefix(size))
    }

    /// Dolby Vision 7 as 8.1: the enhancement layer's units go, each RPU becomes what dovi_tool's mode 2 makes of it
    /// (a minimal layer's mapping kept, a full one's made an identity), and every other unit stays as it is.
    @Test func profile7UnitsBecome81AsDoviToolMakesThem() throws {
        let slice: [UInt8] = [0x02, 0x01, 0xd0, 0x2a, 0x80], layer: [UInt8] = [0x7e, 0x01, 0x40, 0x01, 0x0c, 0x01, 0xff, 0xff]
        func lengths(_ units: [[UInt8]]) -> [UInt8] { units.flatMap { [0, 0, UInt8($0.count >> 8), UInt8($0.count & 0xff)] + $0 } }
        func starts(_ units: [[UInt8]]) -> [UInt8] { units.flatMap { [0, 0, 0, 1] + $0 } }
        for name in ["mel", "fel"] {
            let p7 = try rpu("\(name)-p7"), p81 = try rpu("\(name)-p81")
            #expect(profile81(lengths([slice, layer, p7]), lengthSize: 4) == lengths([slice, p81]), "\(name)")
            #expect(profile81(Array(starts([slice, layer, p7]).dropFirst()), lengthSize: 0) == starts([slice, p81]), "\(name) Annex B")
            // Already 8.1: left as it is.
            #expect(profile81(lengths([slice, p81]), lengthSize: 4) == lengths([slice, p81]), "\(name) 8.1")
            // An RPU that doesn't add up (its checksum) is left out, rather than described as 8.1.
            var broken = p7
            broken[20] ^= 0x10
            #expect(profile81(lengths([slice, broken]), lengthSize: 4) == lengths([slice]), "\(name) broken")
        }
        #expect(profile81(Array(lengths([slice]).dropLast()), lengthSize: 4) == nil)
    }

    /// Dolby Vision 7 whole: a full enhancement layer's RPU says how its residual is added to the base layer, and the
    /// layer's NAL units come out of the access unit unwrapped. A minimal layer and profile 8.1 have nothing to add.
    @Test func aFullEnhancementLayerIsReadAndAdded() throws {
        var mapping = TVMEnhancement()
        let fel = try rpu("fel-p7")
        #expect(tvm_dovi_enhancement(fel, fel.count, &mapping) == 1)
        #expect(mapping.blDepth == 10 && mapping.elDepth == 10 && mapping.vdrDepth == 12 && mapping.pivots.0 >= 2)
        var other = TVMEnhancement()
        for name in ["mel-p7", "mel-p81", "fel-p81"] {
            let unit = try rpu(name)
            #expect(tvm_dovi_enhancement(unit, unit.count, &other) == 0, "\(name)")
        }
        var broken = fel
        broken[20] ^= 0x10
        #expect(tvm_dovi_enhancement(broken, broken.count, &other) == -1)
        // The layer's code for zero adds nothing; codes either side of it add the same, with opposite signs, and never
        // more than the RPU's maximum (in 16 bits here).
        let zero = mapping.offset.0, limit = Int32(mapping.maximum.0 >> Int64(mapping.denom - 16)) + 1
        #expect(tvm_enhancement_residual(&mapping, 0, zero) == 0)
        for step in [Int32(1), 7, 100, 511] {
            let above = tvm_enhancement_residual(&mapping, 0, zero + step), below = tvm_enhancement_residual(&mapping, 0, zero - step)
            #expect(above > 0 && abs(above + below) <= 1 && above <= limit, "step \(step): \(above), \(below)")
        }
        for code in [Int32(64), 300, 512, 940] {
            let predicted = tvm_enhancement_predict(&mapping, 0, code, code, 512, 512)
            #expect(tvm_enhancement_sample(&mapping, 0, code, zero, code, 512, 512) == min((predicted + 8) >> 4, 4095), "code \(code)")
        }
        // The access unit's layer, unwrapped (the two bytes that made it type 63 gone), and where its RPU is.
        let slice: [UInt8] = [0x02, 0x01, 0xd0, 0x2a, 0x80], layer: [UInt8] = [0x7e, 0x01, 0x40, 0x01, 0x0c, 0x01, 0xff, 0xff]
        let unit: [UInt8] = [slice, layer, fel].flatMap { [0, 0, UInt8($0.count >> 8), UInt8($0.count & 0xff)] + $0 }
        var out = [UInt8](repeating: 0, count: 64), found: UnsafePointer<UInt8>?, size = 0
        let written = unit.withUnsafeBufferPointer { tvm_dovi_layers($0.baseAddress, unit.count, 4, &out, out.count, &found, &size) }
        #expect(written == 10 && Array(out.prefix(max(written, 0))) == [0, 0, 0, 6] + layer.dropFirst(2) && size == fel.count, "\(written), \(size)")
    }

    /// Hands `body` the 10-bit codes of Y at (x, y) and of chroma `component` (0 Cb, 1 Cr) at its own (x, y).
    private func read(_ buffer: CVPixelBuffer, _ body: ((Int, Int) -> Int, (Int, Int, Int) -> Int) -> Void) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!, chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        body({ x, y in Int((luma + y * lumaStride).assumingMemoryBound(to: UInt16.self)[x] >> 6) },
             { x, y, component in Int((chroma + y * chromaStride).assumingMemoryBound(to: UInt16.self)[x * 2 + component] >> 6) })
    }
}

private extension TVMReshaping {
    /// Sets the `index`th value of the (C array) field at `key`, counted as if it were flat.
    mutating func set<Field, Value>(_ key: WritableKeyPath<TVMReshaping, Field>, _ index: Int, _ value: Value) {
        let offset = MemoryLayout<TVMReshaping>.offset(of: key)! + index * MemoryLayout<Value>.stride
        withUnsafeMutableBytes(of: &self) { $0.storeBytes(of: value, toByteOffset: offset, as: Value.self) }
    }
}
