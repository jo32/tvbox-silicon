import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TVCore

private func scratch(_ name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "feedback-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appending(path: name)
}

/// A picture of `width`×`height`, with a GPS location and a camera when `metadata` is set.
private func picture(_ name: String, type: UTType, width: Int, height: Int, metadata: Bool = true) throws -> URL {
    let file = try scratch(name)
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = metadata ? [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.29, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: 103.85, kCGImagePropertyGPSLongitudeRef: "E"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
    ] : [:]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return file
}

private func properties(_ file: URL) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
}

@Test func feedbackPicturesLoseTheirLocationAndCamera() async throws {
    let photo = try picture("photo.heic", type: .heic, width: 600, height: 400)
    #expect(try properties(photo)[kCGImagePropertyGPSDictionary] != nil)
    let attachment = try await Feedback.attachment(from: photo)
    defer { Feedback.discard([attachment]) }
    // HEIC becomes JPEG, which every browser shows.
    #expect(attachment.kind == .image && attachment.type == "image/jpeg" && attachment.file.pathExtension == "jpg")
    let kept = try properties(attachment.file)
    #expect(kept[kCGImagePropertyGPSDictionary] == nil)
    #expect((kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)
    #expect(kept[kCGImagePropertyPixelWidth] as? Int == 600)
    #expect(attachment.size > 0 && attachment.thumbnail != nil)
    #expect(attachment.file.path.hasPrefix(Feedback.folder.path))

    // A screenshot stays PNG; a huge one is made smaller.
    let screenshot = try picture("screen.png", type: .png, width: 6000, height: 300, metadata: false)
    let small = try await Feedback.attachment(from: screenshot)
    defer { Feedback.discard([small]) }
    #expect(small.type == "image/png")
    #expect(try properties(small.file)[kCGImagePropertyPixelWidth] as? Int == Feedback.pictureSide)
}

/// A second of video, tagged with where it was filmed.
private func video() async throws -> URL {
    let file = try scratch("clip.mov")
    let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
    let location = AVMutableMetadataItem()
    location.identifier = .quickTimeMetadataLocationISO6709
    location.value = "+01.2900+103.8500/" as NSString
    location.dataType = kCMMetadataBaseDataType_UTF8 as String
    writer.metadata = [location]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<10 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 20), CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        #expect(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
    return file
}

@Test func feedbackVideosLoseWhereTheyWereFilmed() async throws {
    let clip = try await video()
    let tagged = try await AVURLAsset(url: clip).load(.metadata)
    #expect(tagged.contains { $0.identifier == .quickTimeMetadataLocationISO6709 })
    let attachment = try await Feedback.attachment(from: clip)
    defer { Feedback.discard([attachment]) }
    #expect(attachment.kind == .video && attachment.type == "video/quicktime" && attachment.thumbnail != nil)
    let asset = AVURLAsset(url: attachment.file)
    let kept = try await asset.load(.metadata)
    #expect(!kept.contains { $0.identifier == .quickTimeMetadataLocationISO6709 || $0.commonKey == .commonKeyLocation })
    #expect(try await asset.load(.duration).seconds > 0.5)
}

@Test func feedbackSendsTheUploadsIdsWithTheMessage() throws {
    let payload = Feedback.payload("Look", kind: .bug, install: "0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0", attachments: ["a", "b"])
    let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
    #expect(json["attachments"] as? [String] == ["a", "b"])
    #expect(Feedback.refusal(Data(#"{"limit":"uploads","max":30,"retryAfter":600}"#.utf8), now: Date(timeIntervalSince1970: 0))
        == .uploadLimit(until: Date(timeIntervalSince1970: 600)))
}
