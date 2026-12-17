import CoreGraphics
import Testing
@testable import TVCore

struct OpaqueArtworkTests {
    private func image(_ alpha: CGImageAlphaInfo, draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue)!
        draw(context)
        return context.makeImage()!
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    @Test func aTransparentCoverIsDrawnOverBlack() {
        // A logo: a red left half on a transparent canvas.
        let logo = image(.premultipliedLast) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
        }
        let flat = OpaqueArtwork.onBlack(logo)
        #expect([.none, .noneSkipFirst, .noneSkipLast].contains(flat.alphaInfo))
        let bytes = pixels(flat)
        for row in 0..<4 {
            let left = row * 16, right = row * 16 + 12
            // Red stays red (give or take the colour space), opaque.
            #expect(bytes[left] > 200 && bytes[left + 2] < 60 && bytes[left + 3] == 255)
            #expect(Array(bytes[right..<right + 4]) == [0, 0, 0, 255])
        }
    }

    @Test func anOpaqueCoverIsKeptAsItIs() {
        let photo = image(.noneSkipLast) { context in
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        #expect(OpaqueArtwork.onBlack(photo) === photo)
    }
}
