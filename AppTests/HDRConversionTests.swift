import AVFoundation
import CoreMedia
import CoreVideo
import Metal
import XCTest
@testable import PlaybackHistoryQA

#if !targetEnvironment(simulator)
/// Runs the production Metal shader, then reads its actual 10-bit pixels back from the GPU.
@available(macOS 26, iOS 26, tvOS 26, *)
final class HDRConversionTests: XCTestCase {
    private func buffer(width: Int = 64, height: Int = 8, fullRange: Bool = false,
                        luma: (Int) -> UInt8, cb: UInt8 = 128, cr: UInt8 = 128) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let format = fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
                                         kCVPixelBufferMetalCompatibilityKey as String: true]
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes as CFDictionary, &made), kCVReturnSuccess)
        let pixels = try XCTUnwrap(made)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixels, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        for plane in 0..<2 {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(pixels, plane)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(pixels, plane) {
                for x in 0..<width { base[y * stride + x] = plane == 0 ? luma(x) : (x.isMultiple(of: 2) ? cb : cr) }
            }
        }
        CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return pixels
    }

    private func words(_ buffer: CVPixelBuffer, plane: Int) throws -> [UInt16] {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)).assumingMemoryBound(to: UInt16.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) / MemoryLayout<UInt16>.stride
        let width = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane == 0 ? 1 : 2)
        return (0..<CVPixelBufferGetHeightOfPlane(buffer, plane)).flatMap { y in Array(UnsafeBufferPointer(start: base + y * stride, count: width)) }
    }

    private func bytes(_ buffer: CVPixelBuffer) throws -> [UInt8] {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return try (0..<CVPixelBufferGetPlaneCount(buffer)).flatMap { plane in
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            return (0..<CVPixelBufferGetHeightOfPlane(buffer, plane)).flatMap { y in
                Array(UnsafeBufferPointer(start: base + y * stride, count: CVPixelBufferGetWidth(buffer)))
            }
        }
    }

    private func converter() throws -> HDRConverter {
        XCTAssertNotNil(MTLCreateSystemDefaultDevice(), "A real Metal device is required; shader checks must not silently skip")
        return try XCTUnwrap(HDRConverter(), "The production shader must compile and create its pipeline")
    }

    private func attachment(_ buffer: CVPixelBuffer, _ key: CFString) -> String? {
        CVBufferCopyAttachment(buffer, key, nil) as? String
    }

    func testRampHasLegalTenBitCodesAndBrighterHighlights() throws {
        let source = try buffer { UInt8((16 + 219 * Double($0) / 63).rounded()) }
        let output = try XCTUnwrap(try converter().convert([source])?.first)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(output), kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        let luma = try words(output, plane: 0), chroma = try words(output, plane: 1)
        for code in luma {
            XCTAssertEqual(code & 63, 0, "P010 stores each 10-bit code in the high bits")
            XCTAssertTrue((64...940).contains(Int(code >> 6)))
        }
        for code in chroma { XCTAssertEqual(code, 512 << 6, "Neutral grays must remain neutral") }
        let row = Array(luma.prefix(64)).map { Double($0 >> 6) }
        XCTAssertEqual(row[0], 64)
        for (left, right) in zip(row, row.dropFirst()) { XCTAssertLessThanOrEqual(left, right) }
        // Independently decode HLG back to display light on its 1,000-nit reference display.
        func nits(_ code: Double) -> Double {
            let e = (code - 64) / 876
            let scene = e <= 0.5 ? e * e / 3 : (exp((e - 0.55991073) / 0.17883277) + 0.28466892) / 12
            return pow(scene, 1.2) * 1000
        }
        XCTAssertEqual(nits(row[63]), 481.95, accuracy: 3)
        XCTAssertEqual(nits(row[32]), 203 * pow(((16 + 219 * 32.0 / 63).rounded() - 16) / 219, 2.4), accuracy: 1)
        print("HDR GPU ramp: black=\(row[0]), peak=\(row[63]), peak nits=\(nits(row[63]))")
    }

    func testFullAndVideoRangeEndpointsAgreeAcrossBatchAndResize() throws {
        let converter = try converter()
        let videoBlack = try buffer(luma: { _ in 16 }), videoWhite = try buffer(luma: { _ in 235 })
        let fullBlack = try buffer(width: 32, height: 4, fullRange: true, luma: { _ in 0 })
        let fullWhite = try buffer(width: 32, height: 4, fullRange: true, luma: { _ in 255 })
        let outputs = try XCTUnwrap(converter.convert([videoBlack, fullBlack, videoWhite, fullWhite]))
        XCTAssertEqual(outputs.count, 4)
        XCTAssertEqual(CVPixelBufferGetWidth(outputs[1]), 32)
        XCTAssertEqual(try words(outputs[0], plane: 0).first, try words(outputs[1], plane: 0).first)
        XCTAssertEqual(try words(outputs[2], plane: 0).first, try words(outputs[3], plane: 0).first)
        XCTAssertEqual(try words(outputs[0], plane: 0).first, 64 << 6)
    }

    @MainActor func testHLGFormatMetadataAndSourceArePreserved() throws {
        let source = try buffer(luma: { _ in 126 })
        let before = try bytes(source)
        CVBufferSetAttachment(source, kCVImageBufferGammaLevelKey, NSNumber(value: 2.4), .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferICCProfileKey, Data([1, 2, 3]) as CFData, .shouldPropagate)
        let tag = "HDRConversionTestsTag" as CFString
        CVBufferSetAttachment(source, tag, "keep" as CFString, .shouldPropagate)
        let output = try XCTUnwrap(try converter().convert([source])?.first)
        XCTAssertFalse(output === source)
        XCTAssertEqual(try bytes(source), before)
        XCTAssertEqual(attachment(source, kCVImageBufferTransferFunctionKey), kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        XCTAssertEqual(attachment(output, kCVImageBufferTransferFunctionKey), kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        XCTAssertEqual(attachment(output, kCVImageBufferColorPrimariesKey), kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        XCTAssertEqual(attachment(output, kCVImageBufferYCbCrMatrixKey), kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        XCTAssertEqual(attachment(output, tag), "keep")
        XCTAssertNil(CVBufferCopyAttachment(output, kCVImageBufferGammaLevelKey, nil))
        XCTAssertNil(CVBufferCopyAttachment(output, kCVImageBufferICCProfileKey, nil))
        let format = try CMVideoFormatDescription(imageBuffer: output)
        XCTAssertTrue(VideoEnhancer.isHLG(format), "Display matching must see the converted HLG format")
        XCTAssertFalse(VideoEnhancer.isHLG(try CMVideoFormatDescription(imageBuffer: source)))
    }

    func testSourceMatricesDecodeTheSameColorConsistently() throws {
        let converter = try converter()
        let matrices: [(CFString, Double, Double)] = [(kCVImageBufferYCbCrMatrix_ITU_R_709_2, 0.2126, 0.0722),
                                                    (kCVImageBufferYCbCrMatrix_ITU_R_601_4, 0.299, 0.114),
                                                    (kCVImageBufferYCbCrMatrix_ITU_R_2020, 0.2627, 0.0593)]
        var samples: [[UInt16]] = []
        for (matrix, kr, kb) in matrices {
            let r = 0.8, g = 0.3, b = 0.2, y = kr * r + (1 - kr - kb) * g + kb * b
            let source = try buffer(fullRange: true, luma: { _ in UInt8((y * 255).rounded()) },
                                    cb: UInt8((128 + 255 * (b - y) / (2 * (1 - kb))).rounded()),
                                    cr: UInt8((128 + 255 * (r - y) / (2 * (1 - kr))).rounded()))
            CVBufferSetAttachment(source, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
            let output = try XCTUnwrap(converter.convert([source])?.first)
            samples.append([try XCTUnwrap(words(output, plane: 0).first)] + Array(try words(output, plane: 1).prefix(2)))
        }
        for sample in samples.dropFirst() {
            for (actual, expected) in zip(sample, samples[0]) { XCTAssertEqual(Double(actual >> 6), Double(expected >> 6), accuracy: 4) }
        }
    }

    @MainActor func testNativeHDRTracksAreDetectedBeforeConversion() async throws {
        for name in ["smpte2084", "arib-std-b67"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "mp4"))
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let formats = try await track.load(.formatDescriptions)
            let format = try XCTUnwrap(formats.first)
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            let expected = name == "smpte2084" ? kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ : kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
            XCTAssertEqual(transfer, expected as String, "The encoded fixture must expose its HDR transfer function")
            let hdr = try await VideoEnhancer.containsHDRVideo(asset)
            XCTAssertTrue(hdr, "Native \(name) must remain on AVKit even when output pixels are tone mapped")
            print("Native HDR source bypass: \(name)=\(hdr)")
        }
        let sdrURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "clip", withExtension: "mp4"))
        let sdr = try await VideoEnhancer.containsHDRVideo(AVURLAsset(url: sdrURL))
        XCTAssertFalse(sdr, "SDR tracks must still be eligible for conversion")
    }

    func testNativeHDRAndUnsupportedPixelFormatsAreRefused() throws {
        let converter = try converter()
        for transfer in [kCVImageBufferTransferFunction_ITU_R_2100_HLG, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ] {
            let source = try buffer(luma: { _ in 126 })
            CVBufferSetAttachment(source, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
            let before = try bytes(source)
            XCTAssertNil(converter.convert([source]))
            XCTAssertEqual(try bytes(source), before)
            XCTAssertEqual(attachment(source, kCVImageBufferTransferFunctionKey), transfer as String)
        }
        var bgra: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 8, 8, kCVPixelFormatType_32BGRA, nil, &bgra), kCVReturnSuccess)
        XCTAssertNil(converter.convert([try XCTUnwrap(bgra)]))
        let sdr = try buffer(luma: { _ in 126 })
        XCTAssertNotNil(converter.convert([sdr]), "A refused frame must not poison subsequent SDR conversion")
    }

    @MainActor func testHDRDisplayRatesStayOnStandardCadence() {
        for rate in [24000 / 1001.0, 24, 25, 30000 / 1001.0, 30, 50, 60000 / 1001.0, 60] {
            XCTAssertEqual(VideoEnhancer.displayRate(source: rate + 0.001), rate)
        }
        XCTAssertTrue(VideoEnhancementStatus(converting: true).active)
        XCTAssertFalse(VideoEnhancementStatus().active)
    }
}
#endif
