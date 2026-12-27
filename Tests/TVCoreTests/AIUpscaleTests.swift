import CoreGraphics
import Foundation
import Metal
import Testing
@testable import TVCore

/// The Metal Anime4K passes against a plain CPU run of the same model file, and the model file checks.
@Suite struct AIUpscaleTests {
    private func model() throws -> Data {
        try Data(contentsOf: #require(Bundle.module.url(forResource: "anime4k-upscale-S", withExtension: "a4k", subdirectory: "Fixtures")))
    }

    @Test func readsModelFile() throws {
        let description = try Anime4KNetwork.Description(data: model())
        #expect(description.scale == 2)
        #expect(description.maps.first == "MAIN")
        #expect(description.passes.map(\.terms) == [9, 18, 18, 18])
        #expect(description.final.kind == "depthToSpace")
    }

    @Test func modelFileNamesStayInside() {
        #expect(AIUpscaleModels.isInside("upscale-denoise-L.a4k"))
        #expect(AIUpscaleModels.isInside("Data/com.apple.CoreML/model.mlmodel"))
        #expect(!AIUpscaleModels.isInside(""))
        #expect(!AIUpscaleModels.isInside("/etc/passwd"))
        #expect(!AIUpscaleModels.isInside("../escape.a4k"))
        #expect(!AIUpscaleModels.isInside("Data/../../escape"))
        #expect(!AIUpscaleModels.isInside("Data//model"))
        #expect(!AIUpscaleModels.isInside("./model"))
        #expect(!AIUpscaleModels.isInside("Data\\model"))
    }

    @Test func refusesDamagedModels() throws {
        let good = try model()
        #expect(throws: (any Error).self) { try Anime4KNetwork.Description(data: Data("A4K2".utf8) + good.dropFirst(4)) }
        #expect(throws: (any Error).self) { try Anime4KNetwork.Description(data: good.prefix(good.count / 2)) }
        // A term reading a map no pass has made yet.
        var bad = good
        let length = Int(good.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        bad.replaceSubrange((8 + length)..<(12 + length), with: withUnsafeBytes(of: Float(3)) { Data($0) })
        #expect(throws: (any Error).self) { try Anime4KNetwork.Description(data: bad) }
    }

    @Test func metalMatchesReference() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let data = try model()
        let url = FileManager.default.temporaryDirectory.appending(path: "upscale-S-\(UUID().uuidString).a4k")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let (width, height) = (23, 17)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let at = (y * width + x) * 4
                pixels[at] = UInt8((x * 255) / (width - 1))
                pixels[at + 1] = UInt8((y * 255) / (height - 1))
                pixels[at + 2] = (x / 4 + y / 4) % 2 == 0 ? 30 : 220   // edges for the network to work on
            }
        }
        let image = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let result = try AIUpscaleEngine().upscale(image, models: [url])
        #expect(result.width == width * 2 && result.height == height * 2)
        let got = try #require(Self.rgba(result))
        let expected = try Self.reference(Anime4KNetwork.Description(data: data), pixels: pixels, width: width, height: height)
        var worst = 0.0
        // Away from the border, where bilinear sampling and the CPU's edge handling agree exactly.
        for y in 2..<(height * 2 - 2) {
            for x in 2..<(width * 2 - 2) {
                for c in 0..<3 { worst = max(worst, abs(Double(got[(y * width * 2 + x) * 4 + c]) - expected[(y * width * 2 + x) * 3 + c])) }
            }
        }
        #expect(worst <= 3, "largest difference \(worst) levels")
    }

    private static func rgba(_ image: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }

    /// The network on the CPU, as the shader reads: mat4 columns, clamped neighbours, CReLU, then depth to space
    /// added to the picture enlarged bilinearly. 0–255 RGB out.
    private static func reference(_ model: Anime4KNetwork.Description, pixels: [UInt8], width: Int, height: Int) -> [Double] {
        let w = model.weights.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }.map { Double($0) }
        var maps = [[Double]](repeating: [], count: model.maps.count)
        maps[0] = (0..<(width * height * 4)).map { $0 % 4 == 3 ? 1 : Double(pixels[$0]) / 255 }
        for pass in model.passes {
            var out = [Double](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    var sum = [0.0, 0, 0, 0]
                    var at = pass.offset
                    for _ in 0..<pass.terms {
                        let map = Int(w[at]), sign = w[at + 1]
                        let sx = min(max(x + Int(w[at + 2]), 0), width - 1), sy = min(max(y + Int(w[at + 3]), 0), height - 1)
                        for j in 0..<4 {
                            var v = maps[map][(sy * width + sx) * 4 + j]
                            v = sign > 0.5 ? max(v, 0) : sign < -0.5 ? max(-v, 0) : v
                            for i in 0..<4 { sum[i] += w[at + 4 + j * 4 + i] * v }
                        }
                        at += 20
                    }
                    for i in 0..<4 { out[(y * width + x) * 4 + i] = Double(Float16(sum[i] + w[at + i])) }
                }
            }
            maps[pass.out] = out
        }
        let last = model.final.maps.map { maps[$0] }
        var result = [Double](repeating: 0, count: width * height * 4 * 3)
        for y in 0..<(height * 2) {
            for x in 0..<(width * 2) {
                // Bilinear at the output pixel's centre, as the GPU's sampler does.
                let fx = (Double(x) + 0.5) / 2 - 0.5, fy = (Double(y) + 0.5) / 2 - 0.5
                let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down)), tx = fx - Double(x0), ty = fy - Double(y0)
                func at(_ px: Int, _ py: Int, _ c: Int) -> Double {
                    maps[0][(min(max(py, 0), height - 1) * width + min(max(px, 0), width - 1)) * 4 + c]
                }
                let i = (y % 2) * 2 + x % 2, source = ((y / 2) * width + x / 2) * 4 + i
                for c in 0..<3 {
                    let base = (at(x0, y0, c) * (1 - tx) + at(x0 + 1, y0, c) * tx) * (1 - ty) + (at(x0, y0 + 1, c) * (1 - tx) + at(x0 + 1, y0 + 1, c) * tx) * ty
                    let detail = last[last.count > c ? c : 0][source]
                    result[(y * width * 2 + x) * 3 + c] = min(max(base + detail, 0), 1) * 255
                }
            }
        }
        return result
    }
}

/// Settings › AI Models deletes a feature's files and no other's: Anime4K is many small ones, a comic reader's model comes
/// with two files beside it, and Waifu2x is a folder.
@Test func aModelFamilyIsItsOwnFilesOnly() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "models-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder.appending(path: "waifu2x-art-noise1.mlmodelc"), withIntermediateDirectories: true)
    for name in ["anime4k-upscale-S.a4k", "anime4k-restore-M.a4k", "manga-text-ppocr.onnx", MangaTextModel.finderName, MangaTextModel.charactersName, "manga-colorizer-int8.onnx"] {
        try Data("x".utf8).write(to: folder.appending(path: name))
    }
    func names(_ family: String) -> Set<String> { Set(AIUpscaleModels.files(family: family, in: folder).map(\.lastPathComponent)) }
    #expect(names("anime4k-") == ["anime4k-upscale-S.a4k", "anime4k-restore-M.a4k"])
    #expect(names(MangaTextModel.modelID) == ["manga-text-ppocr.onnx", MangaTextModel.finderName, MangaTextModel.charactersName])
    #expect(names(MangaColorModel.modelID) == ["manga-colorizer-int8.onnx"])
    #expect(names("waifu2x-") == ["waifu2x-art-noise1.mlmodelc"])
    #expect(names("").isEmpty)
}
