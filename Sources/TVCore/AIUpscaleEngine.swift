import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import Metal

/// Runs the upscalers' models (`AIUpscaler`) on the GPU and the Neural Engine. Pictures stay on the GPU between steps:
/// a comic page is uploaded once, goes through every model of its chain and is read back once; a video frame comes in
/// as a YCbCr pixel buffer and goes out as a BGRA one for the display layer.
///
/// Not thread-safe: each user keeps its own engine and calls it from one queue (the frame queue, or a page actor).
public final class AIUpscaleEngine: @unchecked Sendable {
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private var textureCache: CVMetalTextureCache?
    private var networks: [String: AnyObject] = [:]
    /// Feature maps by size, reused across frames: allocating 8 of them per 1080p frame would cost more than the work.
    private var maps: (size: String, textures: [MTLTexture])?
    private var dummy: MTLTexture?
    /// Intermediate pictures by step and size, reused across video frames.
    private var scratch: [String: MTLTexture] = [:]

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw AIUpscaleError.gpu }
        self.device = device
        self.queue = queue
        do { library = try device.makeLibrary(source: Self.shader, options: nil) }
        catch { throw AIUpscaleError.model("shader: \(error.localizedDescription)") }
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    /// The scale a chain of models gives: 2 for each upscaling model, 1 for restoring ones.
    public func scale(of models: [URL]) throws -> Int {
        try models.reduce(1) { scale, url in
            if url.pathExtension == "a4k" { return scale * (try anime4k(url).description.scale) }
            return scale * Waifu2xNetwork.scale
        }
    }

    // MARK: Pictures

    /// A picture through every model of `models` (their files from `AIUpscaleModels`), in order.
    public func upscale(_ image: CGImage, models: [URL]) throws -> CGImage {
        defer { release() }
        var texture = try upload(image)
        for (index, url) in models.enumerated() { texture = try run(url, on: texture, output: nil, step: index) }
        return try download(texture)
    }

    /// Frees the feature maps and intermediate pictures (a big page's take a few hundred MB).
    public func release() {
        maps = nil
        scratch = [:]
    }

    // MARK: Video frames

    /// A frame (8-bit 4:2:0 YCbCr, or BGRA) through `models`, into a new BGRA buffer from `pool` sized for the result.
    public func upscale(_ frame: CVPixelBuffer, models: [URL], pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess, let output else { throw AIUpscaleError.gpu }
        var keep: [CVMetalTexture] = []
        var texture = try rgb(from: frame, keep: &keep)
        for (index, url) in models.enumerated() {
            let last = index == models.count - 1
            texture = try run(url, on: texture, output: last ? try metalTexture(output, plane: 0, format: .bgra8Unorm, keep: &keep) : nil, step: index)
        }
        CVBufferPropagateAttachments(frame, output)
        // Colour is now RGB: the YCbCr matrix no longer applies.
        CVBufferRemoveAttachment(output, kCVImageBufferYCbCrMatrixKey)
        return output
    }

    /// A pool of BGRA frames of `width` x `height`: the upscaled size.
    public static func pool(width: Int, height: Int) -> CVPixelBufferPool? {
        var pool: CVPixelBufferPool?
        let attributes: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                         kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                                         kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                                         kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey as String: 6] as CFDictionary,
                                attributes as CFDictionary, &pool)
        return pool
    }

    // MARK: Steps

    private func run(_ url: URL, on input: MTLTexture, output: MTLTexture?, step: Int) throws -> MTLTexture {
        if url.pathExtension == "a4k" {
            let network = try anime4k(url)
            let scale = network.description.scale
            let target = try output ?? scratchTexture("step \(step)", width: input.width * scale, height: input.height * scale)
            return try runAnime4K(network, on: input, output: target)
        }
        let target = try output ?? scratchTexture("step \(step)", width: input.width * 2, height: input.height * 2)
        return try runWaifu2x(try waifu2x(url), on: input, output: target)
    }

    private func scratchTexture(_ name: String, width: Int, height: Int) throws -> MTLTexture {
        let key = "\(name) \(width)x\(height)"
        if let texture = scratch[key] { return texture }
        let texture = try makeTexture(width: width, height: height)
        scratch[key] = texture
        return texture
    }

    private func anime4k(_ url: URL) throws -> Anime4KNetwork {
        if let network = networks[url.path] as? Anime4KNetwork { return network }
        let network = try Anime4KNetwork(description: .init(data: Data(contentsOf: url)), device: device)
        networks[url.path] = network
        return network
    }

    private func waifu2x(_ url: URL) throws -> Waifu2xNetwork {
        if let network = networks[url.path] as? Waifu2xNetwork { return network }
        let network = try Waifu2xNetwork(compiled: url)
        networks[url.path] = network
        return network
    }

    private func pipeline(_ name: String) throws -> MTLComputePipelineState {
        if let pipeline = pipelines[name] { return pipeline }
        guard let function = library.makeFunction(name: name) else { throw AIUpscaleError.gpu }
        let pipeline = try device.makeComputePipelineState(function: function)
        pipelines[name] = pipeline
        return pipeline
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, width: Int, height: Int) {
        encoder.setComputePipelineState(pipeline)
        let w = pipeline.threadExecutionWidth, h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreadgroups(MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
    }

    private func makeTexture(width: Int, height: Int, format: MTLPixelFormat = .rgba16Float) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw AIUpscaleError.gpu }
        return texture
    }

    private func featureMaps(count: Int, width: Int, height: Int) throws -> [MTLTexture] {
        let key = "\(width)x\(height)"
        if maps?.size != key { maps = (key, []) }
        while maps!.textures.count < count { maps!.textures.append(try makeTexture(width: width, height: height)) }
        return Array(maps!.textures.prefix(count))
    }

    private func runAnime4K(_ network: Anime4KNetwork, on input: MTLTexture, output result: MTLTexture) throws -> MTLTexture {
        let description = network.description
        let width = input.width, height = input.height
        // Slot 0 is the picture itself (MAIN); every pass writes one of the others.
        let features = try featureMaps(count: description.maps.count - 1, width: width, height: height)
        let slots = [input] + features
        if dummy == nil { dummy = try makeTexture(width: 1, height: 1) }
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw AIUpscaleError.gpu }
        let conv = try pipeline("a4k_conv")
        encoder.setBuffer(network.weights, offset: 0, index: 0)
        for pass in description.passes {
            var bound = slots.map { Optional($0) }
            bound[pass.out] = dummy   // never read and written in one pass
            while bound.count < Anime4KNetwork.slotLimit { bound.append(dummy) }
            encoder.setTextures(bound, range: 0..<Anime4KNetwork.slotLimit)
            encoder.setTexture(slots[pass.out], index: Anime4KNetwork.slotLimit)
            var parameters = SIMD4<UInt32>(UInt32(pass.terms), UInt32(pass.offset / 4), 0, 0)
            encoder.setBytes(&parameters, length: MemoryLayout<SIMD4<UInt32>>.size, index: 1)
            dispatch(encoder, conv, width: width, height: height)
        }
        if description.final.kind == "depthToSpace" {
            let last = description.final.maps.map { slots[$0] }
            encoder.setTexture(input, index: 0)
            encoder.setTexture(last[0], index: 1)
            encoder.setTexture(last.count > 1 ? last[1] : last[0], index: 2)
            encoder.setTexture(last.count > 2 ? last[2] : last[0], index: 3)
            encoder.setTexture(result, index: 4)
            dispatch(encoder, try pipeline("a4k_depth_to_space"), width: result.width, height: result.height)
        } else {
            encoder.setTexture(input, index: 0)
            encoder.setTexture(slots[description.final.maps[0]], index: 1)
            encoder.setTexture(result, index: 2)
            dispatch(encoder, try pipeline("a4k_residual"), width: width, height: height)
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw AIUpscaleError.model("anime4k: \(error.localizedDescription)") }
        return result
    }

    private func runWaifu2x(_ network: Waifu2xNetwork, on input: MTLTexture, output result: MTLTexture) throws -> MTLTexture {
        let width = input.width, height = input.height
        let tile = Waifu2xNetwork.tile, padded = Waifu2xNetwork.input
        let columns = (width + tile - 1) / tile, rows = (height + tile - 1) / tile
        // Each tile with 7 px of its neighbours (edge pixels repeated at the borders) into a pixel buffer for Core ML.
        var keep: [CVMetalTexture] = []
        var tiles: [(x: Int, y: Int, buffer: CVPixelBuffer)] = []
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw AIUpscaleError.gpu }
        let cut = try pipeline("w2x_tile_in")
        for row in 0..<rows {
            for column in 0..<columns {
                let buffer = try network.inputBuffer()
                let texture = try metalTexture(buffer, plane: 0, format: .bgra8Unorm, keep: &keep)
                var origin = SIMD2<Int32>(Int32(column * tile - Waifu2xNetwork.margin), Int32(row * tile - Waifu2xNetwork.margin))
                encoder.setTexture(input, index: 0)
                encoder.setTexture(texture, index: 1)
                encoder.setBytes(&origin, length: MemoryLayout<SIMD2<Int32>>.size, index: 0)
                dispatch(encoder, cut, width: padded, height: padded)
                tiles.append((column * tile, row * tile, buffer))
            }
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let outputs = try network.predict(tiles.map(\.buffer))
        // The results back onto the GPU, each into its place in the doubled picture.
        guard let place = queue.makeCommandBuffer(), let encoder = place.makeComputeCommandEncoder() else { throw AIUpscaleError.gpu }
        let paste = try pipeline("w2x_tile_out")
        for (tile, result16) in zip(tiles, outputs) {
            guard let buffer = result16.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
            else { throw AIUpscaleError.gpu }
            let strides = result16.strides.map(\.intValue)
            var placement = SIMD4<Int32>(Int32(tile.x * 2), Int32(tile.y * 2), Int32(strides[1]), Int32(strides[2]))
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.setBytes(&placement, length: MemoryLayout<SIMD4<Int32>>.size, index: 1)
            encoder.setTexture(result, index: 0)
            dispatch(encoder, paste, width: Waifu2xNetwork.output, height: Waifu2xNetwork.output)
        }
        encoder.endEncoding()
        place.commit()
        place.waitUntilCompleted()
        if let error = place.error { throw AIUpscaleError.model("waifu2x: \(error.localizedDescription)") }
        return result
    }

    // MARK: Textures

    private func upload(_ image: CGImage) throws -> MTLTexture {
        let width = image.width, height = image.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw AIUpscaleError.gpu }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw AIUpscaleError.gpu }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: width * 4)
        }
        return texture
    }

    private func download(_ texture: MTLTexture) throws -> CGImage {
        let width = texture.width, height = texture.height
        // Into a shared 8-bit copy the CPU can read, clamped by the format.
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let readable = device.makeTexture(descriptor: descriptor), let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder() else { throw AIUpscaleError.gpu }
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(readable, index: 1)
        dispatch(encoder, try pipeline("copy_out"), width: width, height: height)
        encoder.endEncoding()
        #if os(macOS)
        if readable.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() { blit.synchronize(resource: readable); blit.endEncoding() }
        #endif
        commands.commit()
        commands.waitUntilCompleted()
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { readable.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw AIUpscaleError.gpu }
        return image
    }

    private func metalTexture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat, keep: inout [CVMetalTexture]) throws -> MTLTexture {
        guard let textureCache else { throw AIUpscaleError.gpu }
        let planar = CVPixelBufferIsPlanar(buffer)
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, buffer, nil, format, width, height, plane, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else { throw AIUpscaleError.gpu }
        keep.append(made)
        return texture
    }

    /// A video frame as linear-light-agnostic RGB (the video's own gamma, as Anime4K and Waifu2x were trained on).
    private func rgb(from frame: CVPixelBuffer, keep: inout [CVMetalTexture]) throws -> MTLTexture {
        let format = CVPixelBufferGetPixelFormatType(frame)
        if format == kCVPixelFormatType_32BGRA { return try metalTexture(frame, plane: 0, format: .bgra8Unorm, keep: &keep) }
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        else { throw AIUpscaleError.model("frame format \(format)") }
        let luma = try metalTexture(frame, plane: 0, format: .r8Unorm, keep: &keep)
        let chroma = try metalTexture(frame, plane: 1, format: .rg8Unorm, keep: &keep)
        let result = try scratchTexture("rgb", width: luma.width, height: luma.height)
        let matrix = CVBufferCopyAttachment(frame, kCVImageBufferYCbCrMatrixKey, nil) as? String
        // BT.709 unless the frame says 601 (SD) or 2020; video range unless full.
        var parameters = SIMD4<Float>(matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? 601
                                      : matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) ? 2020 : 709,
                                      format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? 1 : 0, 0, 0)
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw AIUpscaleError.gpu }
        encoder.setTexture(luma, index: 0)
        encoder.setTexture(chroma, index: 1)
        encoder.setTexture(result, index: 2)
        encoder.setBytes(&parameters, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        dispatch(encoder, try pipeline("ycbcr_to_rgb"), width: luma.width, height: luma.height)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return result
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    // One pass of an Anime4K network: the sum, over its terms, of a 4x4 matrix times a feature map's pixel at an
    // offset (3x3 passes) or in place (1x1), with ReLU (sign 1), negated ReLU (sign -1) or nothing (sign 0) applied
    // first, plus a bias. Terms are five float4s: (map, sign, dx, dy) and the matrix's columns.
    kernel void a4k_conv(array<texture2d<half, access::read>, 16> maps [[texture(0)]],
                         texture2d<half, access::write> out [[texture(16)]],
                         device const float4 *weights [[buffer(0)]],
                         constant uint4 &pass [[buffer(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
        uint width = out.get_width(), height = out.get_height();
        if (gid.x >= width || gid.y >= height) return;
        int2 last = int2(width - 1, height - 1);
        uint at = pass.y;
        float4 sum = 0;
        for (uint t = 0; t < pass.x; t++, at += 5) {
            float4 head = weights[at];
            uint2 pos = uint2(clamp(int2(gid) + int2(head.zw), int2(0), last));
            float4 v = float4(maps[uint(head.x)].read(pos));
            v = head.y > 0.5 ? max(v, 0.0) : (head.y < -0.5 ? max(-v, 0.0) : v);
            sum += float4x4(weights[at + 1], weights[at + 2], weights[at + 3], weights[at + 4]) * v;
        }
        sum += weights[at];
        out.write(half4(sum), gid);
    }

    // The last maps hold each 2x2 block's four new pixels in their four channels: added to the picture enlarged.
    kernel void a4k_depth_to_space(texture2d<half, access::sample> picture [[texture(0)]],
                                   texture2d<half, access::read> r [[texture(1)]],
                                   texture2d<half, access::read> g [[texture(2)]],
                                   texture2d<half, access::read> b [[texture(3)]],
                                   texture2d<half, access::write> out [[texture(4)]],
                                   uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
        constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
        float3 base = float3(picture.sample(linear, uv).rgb);
        uint2 source = gid / 2;
        uint i = (gid.y % 2) * 2 + gid.x % 2;
        float3 detail = float3(r.read(source)[i], g.read(source)[i], b.read(source)[i]);
        out.write(half4(half3(base + detail), 1.0h), gid);
    }

    kernel void a4k_residual(texture2d<half, access::read> picture [[texture(0)]],
                             texture2d<half, access::read> result [[texture(1)]],
                             texture2d<half, access::write> out [[texture(2)]],
                             uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
        out.write(half4(picture.read(gid).rgb + result.read(gid).rgb, 1.0h), gid);
    }

    // A Waifu2x tile: its pixels and a margin around them, edges repeated, into the model's input buffer.
    kernel void w2x_tile_in(texture2d<half, access::read> picture [[texture(0)]],
                            texture2d<half, access::write> tile [[texture(1)]],
                            constant int2 &origin [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= tile.get_width() || gid.y >= tile.get_height()) return;
        int2 last = int2(picture.get_width() - 1, picture.get_height() - 1);
        uint2 pos = uint2(clamp(origin + int2(gid), int2(0), last));
        tile.write(half4(clamp(picture.read(pos).rgb, 0.0h, 1.0h), 1.0h), gid);
    }

    // A tile's result (planar float16 RGB, 0-255) into its place in the enlarged picture; what falls outside is dropped.
    kernel void w2x_tile_out(device const half *planes [[buffer(0)]],
                             constant int4 &place [[buffer(1)]],
                             texture2d<half, access::write> out [[texture(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
        int2 pos = int2(place.x, place.y) + int2(gid);
        if (pos.x >= int(out.get_width()) || pos.y >= int(out.get_height()) || gid.x >= 512 || gid.y >= 512) return;
        uint at = gid.y * uint(place.w) + gid.x;
        half3 rgb = half3(planes[at], planes[uint(place.z) + at], planes[2 * uint(place.z) + at]) / 255.0h;
        out.write(half4(rgb, 1.0h), uint2(pos));
    }

    kernel void ycbcr_to_rgb(texture2d<half, access::read> luma [[texture(0)]],
                             texture2d<half, access::sample> chroma [[texture(1)]],
                             texture2d<half, access::write> out [[texture(2)]],
                             constant float4 &kind [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
        constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
        float y = float(luma.read(gid).r);
        float2 c = float2(chroma.sample(linear, uv).rg);
        if (kind.y < 0.5) { y = (y - 16.0 / 255.0) * (255.0 / 219.0); c = (c - 128.0 / 255.0) * (255.0 / 224.0); }
        else { c = c - 128.0 / 255.0; }
        float3 rgb;
        if (kind.x < 700) rgb = float3(y + 1.402 * c.y, y - 0.344136 * c.x - 0.714136 * c.y, y + 1.772 * c.x);
        else if (kind.x > 2000) rgb = float3(y + 1.4746 * c.y, y - 0.16455 * c.x - 0.57135 * c.y, y + 1.8814 * c.x);
        else rgb = float3(y + 1.5748 * c.y, y - 0.187324 * c.x - 0.468124 * c.y, y + 1.8556 * c.x);
        out.write(half4(half3(clamp(rgb, 0.0, 1.0)), 1.0h), gid);
    }

    kernel void copy_out(texture2d<half, access::read> picture [[texture(0)]],
                         texture2d<half, access::write> out [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
        out.write(half4(clamp(picture.read(gid).rgb, 0.0h, 1.0h), 1.0h), gid);
    }
    """
}

/// An Anime4K network: the weights of an mpv shader turned into a file by Scripts/ai-upscaling/a4k_convert.py (see
/// Docs/ai-upscaling.md): "A4K1", the JSON description's length (UInt32, little-endian), the description, then the
/// weights as float32.
public final class Anime4KNetwork: @unchecked Sendable {
    /// Feature maps one pass can read; the largest network (L) has 10.
    static let slotLimit = 16

    public struct Description: Decodable, Sendable {
        public struct Pass: Decodable, Sendable { public let out: Int; public let terms: Int; public let offset: Int }
        public struct Final: Decodable, Sendable { public let kind: String; public let maps: [Int] }
        public let name: String
        public let scale: Int
        public let maps: [String]
        public let passes: [Pass]
        public let final: Final
        /// The weights, as float32.
        public var weights = Data()

        enum CodingKeys: String, CodingKey { case name, scale, maps, passes, final }

        public init(data: Data) throws {
            guard data.count > 8, data.prefix(4) == Data("A4K1".utf8) else { throw AIUpscaleError.model("not an Anime4K model") }
            let length = Int(data.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            guard 8 + length <= data.count else { throw AIUpscaleError.model("truncated Anime4K model") }
            self = try JSONDecoder().decode(Description.self, from: data.subdata(in: 8..<(8 + length)))
            weights = data.subdata(in: (8 + length)..<data.count)
            let floats = weights.count / 4
            guard maps.count <= slotLimit, scale == 1 || scale == 2, !passes.isEmpty,
                  floats >= 4,
                  passes.allSatisfy({ pass in
                      // Bound the offset and term count before multiplying or adding them.
                      pass.out > 0 && pass.out < maps.count && pass.offset >= 0 && pass.offset % 4 == 0 &&
                      pass.offset <= floats - 4 && pass.terms >= 0 && pass.terms <= (floats - 4 - pass.offset) / 20
                  }),
                  final.maps.allSatisfy({ $0 > 0 && $0 < maps.count }), !final.maps.isEmpty,
                  (final.kind == "depthToSpace" && scale == 2) || (final.kind == "residual" && scale == 1)
            else { throw AIUpscaleError.model("bad Anime4K model") }
            // Every term reads a map made before it.
            var made: Set<Int> = [0]
            for pass in passes {
                for term in 0..<pass.terms {
                    let map = weights.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: (pass.offset + term * 20) * 4, as: Float.self) }
                    guard let index = Int(exactly: map), made.contains(index) else { throw AIUpscaleError.model("bad Anime4K model") }
                }
                made.insert(pass.out)
            }
        }
    }

    public let description: Description
    let weights: MTLBuffer

    init(description: Description, device: MTLDevice) throws {
        self.description = description
        guard let buffer = description.weights.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
        else { throw AIUpscaleError.gpu }
        weights = buffer
    }
}

/// Waifu2x (upconv_7, "art" weights) as Core ML, made by Scripts/ai-upscaling/w2x_convert.py: an RGB image of 270 x 270
/// in, float16 planes of 512 x 512 (0-255) out: twice the tile's middle 256 x 256, the 7 px around it only feeding
/// the convolutions. Pictures go through in tiles of 256.
final class Waifu2xNetwork: @unchecked Sendable {
    static let scale = 2, tile = 256, margin = 7, input = 270, output = 512
    let model: MLModel
    private var pool: CVPixelBufferPool?

    init(compiled: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try MLModel(contentsOf: compiled, configuration: configuration)
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Self.input, kCVPixelBufferHeightKey as String: Self.input,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &pool)
    }

    func inputBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess, let buffer
        else { throw AIUpscaleError.gpu }
        return buffer
    }

    /// All tiles at once: Core ML pipelines a batch on the Neural Engine.
    func predict(_ tiles: [CVPixelBuffer]) throws -> [MLMultiArray] {
        let inputs = try tiles.map { try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: $0)]) }
        let results = try model.predictions(from: MLArrayBatchProvider(array: inputs), options: MLPredictionOptions())
        return try (0..<results.count).map { index in
            guard let array = results.features(at: index).featureValue(for: "output")?.multiArrayValue,
                  array.dataType == .float16, array.shape.count == 4 else { throw AIUpscaleError.model("waifu2x output") }
            return array
        }
    }
}
