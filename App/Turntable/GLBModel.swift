import Foundation
import ImageIO
import SceneKit
import simd

/// A glTF 2.0 binary (.glb) read into SceneKit, for the Turntable player style (Design/turntable/turntable.glb). It reads what that
/// model uses: float positions, normals and UVs with 16- or 32-bit triangle indices; metallic-roughness materials, their colours
/// and embedded pictures; node translations, rotations and scales; and linear animation clips, kept as data to sample.
struct GLBModel {
    /// The scene's root nodes under one node.
    let root: SCNNode
    let clips: [String: GLBClip]

    enum Failure: Error { case format(String) }

    init(data: Data) throws {
        guard data.count > 28, data.u32(0) == 0x4654_6C67, data.u32(4) == 2 else { throw Failure.format("not a glTF 2.0 binary") }
        let jsonLength = Int(data.u32(12))
        guard data.u32(16) == 0x4E4F_534A, 20 + jsonLength + 8 <= data.count else { throw Failure.format("no JSON chunk") }
        let document = try JSONDecoder().decode(Document.self, from: data.subdata(in: 20..<(20 + jsonLength)))
        let binaryStart = 20 + jsonLength
        let binaryLength = Int(data.u32(binaryStart))
        guard data.u32(binaryStart + 4) == 0x004E_4942, binaryStart + 8 + binaryLength <= data.count else { throw Failure.format("no binary chunk") }
        let reader = Reader(document: document, binary: data.subdata(in: (binaryStart + 8)..<(binaryStart + 8 + binaryLength)))

        let materials = (document.materials ?? []).map { reader.material($0) }
        let meshes = (document.meshes ?? []).map { reader.mesh($0, materials: materials) }
        let nodes = document.nodes.map { node -> SCNNode in
            let item = SCNNode()
            item.name = node.name
            if let t = node.translation, t.count == 3 { item.simdPosition = SIMD3(t[0], t[1], t[2]) }
            if let r = node.rotation, r.count == 4 { item.simdOrientation = simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]) }
            if let s = node.scale, s.count == 3 { item.simdScale = SIMD3(s[0], s[1], s[2]) }
            return item
        }
        for (index, node) in document.nodes.enumerated() {
            if let mesh = node.mesh, meshes.indices.contains(mesh) {
                let parts = meshes[mesh]
                if parts.count == 1 {
                    nodes[index].geometry = parts[0]
                } else {
                    for part in parts { nodes[index].addChildNode(SCNNode(geometry: part)) }
                }
            }
            for child in node.children ?? [] where nodes.indices.contains(child) { nodes[index].addChildNode(nodes[child]) }
        }
        let root = SCNNode()
        root.name = "glTF"
        let scene = document.scenes?[document.scene ?? 0]
        for index in scene?.nodes ?? [] where nodes.indices.contains(index) { root.addChildNode(nodes[index]) }
        self.root = root

        var clips: [String: GLBClip] = [:]
        for animation in document.animations ?? [] {
            let channels = animation.channels.compactMap { channel -> GLBClip.Channel? in
                guard let target = channel.target.node, document.nodes.indices.contains(target),
                      let path = GLBClip.Path(rawValue: channel.target.path), animation.samplers.indices.contains(channel.sampler)
                else { return nil }
                let sampler = animation.samplers[channel.sampler]
                let times = reader.floats(sampler.input)
                let width = path == .rotation ? 4 : 3
                let flat = reader.floats(sampler.output)
                guard flat.count >= times.count * width else { return nil }
                let values = (0..<times.count).map { i in
                    SIMD4<Float>(flat[i * width], flat[i * width + 1], flat[i * width + 2], width == 4 ? flat[i * width + 3] : 0)
                }
                return GLBClip.Channel(node: document.nodes[target].name ?? "", path: path, times: times, values: values)
            }
            clips[animation.name ?? ""] = GLBClip(duration: channels.compactMap { $0.times.last }.max() ?? 0, channels: channels)
        }
        self.clips = clips
    }
}

/// An animation clip: per node, keyframes of a translation, rotation or scale, sampled linearly.
struct GLBClip {
    enum Path: String { case translation, rotation, scale }

    struct Channel {
        let node: String
        let path: Path
        let times: [Float]
        let values: [SIMD4<Float>]

        /// The value at a time, clamped to the clip.
        func sample(_ time: Float) -> SIMD4<Float> {
            guard let first = times.first, let last = times.last, time > first else { return values.first ?? .zero }
            guard time < last else { return values[values.count - 1] }
            var low = 0, high = times.count - 1
            while high - low > 1 {
                let middle = (low + high) / 2
                if times[middle] <= time { low = middle } else { high = middle }
            }
            let span = times[high] - times[low]
            let u = span > 0 ? (time - times[low]) / span : 0
            if path == .rotation {
                let a = simd_quatf(vector: values[low]), b = simd_quatf(vector: values[high])
                return simd_slerp(a, b, u).vector
            }
            return simd_mix(values[low], values[high], SIMD4(repeating: u))
        }
    }

    let duration: Float
    let channels: [Channel]

    func channel(_ node: String, _ path: Path) -> Channel? { channels.first { $0.node == node && $0.path == path } }
}

// MARK: Reading

private struct Document: Decodable {
    struct Node: Decodable {
        var name: String?
        var children: [Int]?
        var mesh: Int?
        var translation: [Float]?
        var rotation: [Float]?
        var scale: [Float]?
    }
    struct Mesh: Decodable {
        struct Primitive: Decodable {
            var attributes: [String: Int]
            var indices: Int?
            var material: Int?
            var mode: Int?
        }
        var name: String?
        var primitives: [Primitive]
    }
    struct Accessor: Decodable {
        var bufferView: Int?
        var byteOffset: Int?
        var componentType: Int
        var count: Int
        var type: String
    }
    struct BufferView: Decodable {
        var byteOffset: Int?
        var byteLength: Int
        var byteStride: Int?
    }
    struct Material: Decodable {
        struct TextureReference: Decodable { var index: Int }
        struct PBR: Decodable {
            var baseColorFactor: [Float]?
            var baseColorTexture: TextureReference?
            var metallicFactor: Float?
            var roughnessFactor: Float?
        }
        var name: String?
        var pbrMetallicRoughness: PBR?
        var emissiveFactor: [Float]?
        var alphaMode: String?
        var doubleSided: Bool?
    }
    struct Texture: Decodable { var source: Int? }
    struct Image: Decodable {
        var bufferView: Int?
        var mimeType: String?
    }
    struct Animation: Decodable {
        struct Channel: Decodable {
            struct Target: Decodable {
                var node: Int?
                var path: String
            }
            var sampler: Int
            var target: Target
        }
        struct Sampler: Decodable {
            var input: Int
            var output: Int
        }
        var name: String?
        var channels: [Channel]
        var samplers: [Sampler]
    }
    struct Scene: Decodable { var nodes: [Int]? }

    var nodes: [Node]
    var meshes: [Mesh]?
    var accessors: [Accessor]
    var bufferViews: [BufferView]
    var materials: [Material]?
    var textures: [Texture]?
    var images: [Image]?
    var animations: [Animation]?
    var scenes: [Scene]?
    var scene: Int?
}

private struct Reader {
    let document: Document
    let binary: Data

    private static func width(_ type: String) -> Int {
        switch type {
        case "SCALAR": 1
        case "VEC2": 2
        case "VEC3": 3
        case "VEC4": 4
        case "MAT4": 16
        default: 0
        }
    }

    /// An accessor's float components, packed.
    func floats(_ index: Int) -> [Float] {
        guard document.accessors.indices.contains(index) else { return [] }
        let accessor = document.accessors[index]
        guard accessor.componentType == 5126, let viewIndex = accessor.bufferView, document.bufferViews.indices.contains(viewIndex) else { return [] }
        let view = document.bufferViews[viewIndex]
        let width = Self.width(accessor.type)
        let stride = view.byteStride ?? width * 4
        let start = (view.byteOffset ?? 0) + (accessor.byteOffset ?? 0)
        guard width > 0, start + stride * max(0, accessor.count - 1) + width * 4 <= binary.count else { return [] }
        var result = [Float]()
        result.reserveCapacity(accessor.count * width)
        binary.withUnsafeBytes { bytes in
            for item in 0..<accessor.count {
                for component in 0..<width {
                    result.append(bytes.loadUnaligned(fromByteOffset: start + item * stride + component * 4, as: Float.self))
                }
            }
        }
        return result
    }

    /// An accessor's indices as 32-bit integers.
    func indices(_ index: Int) -> [UInt32] {
        guard document.accessors.indices.contains(index) else { return [] }
        let accessor = document.accessors[index]
        guard let viewIndex = accessor.bufferView, document.bufferViews.indices.contains(viewIndex) else { return [] }
        let view = document.bufferViews[viewIndex]
        let size = accessor.componentType == 5125 ? 4 : accessor.componentType == 5123 ? 2 : accessor.componentType == 5121 ? 1 : 0
        let stride = view.byteStride ?? size
        let start = (view.byteOffset ?? 0) + (accessor.byteOffset ?? 0)
        guard size > 0, start + stride * max(0, accessor.count - 1) + size <= binary.count else { return [] }
        return binary.withUnsafeBytes { bytes in
            (0..<accessor.count).map { item in
                let offset = start + item * stride
                switch size {
                case 4: return bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                case 2: return UInt32(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                default: return UInt32(bytes[offset])
                }
            }
        }
    }

    func image(_ textureIndex: Int) -> CGImage? {
        guard let textures = document.textures, textures.indices.contains(textureIndex), let source = textures[textureIndex].source,
              let images = document.images, images.indices.contains(source), let viewIndex = images[source].bufferView,
              document.bufferViews.indices.contains(viewIndex) else { return nil }
        let view = document.bufferViews[viewIndex]
        let start = view.byteOffset ?? 0
        guard start + view.byteLength <= binary.count,
              let decoder = CGImageSourceCreateWithData(binary.subdata(in: start..<(start + view.byteLength)) as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(decoder, 0, nil)
    }

    func material(_ source: Document.Material) -> SCNMaterial {
        let material = SCNMaterial()
        material.name = source.name
        material.lightingModel = .physicallyBased
        let pbr = source.pbrMetallicRoughness
        let factor = pbr?.baseColorFactor ?? [1, 1, 1, 1]
        if let texture = pbr?.baseColorTexture, let image = image(texture.index) {
            material.diffuse.contents = image
            material.diffuse.wrapS = .clamp
            material.diffuse.wrapT = .clamp
            material.diffuse.mipFilter = .linear
            material.diffuse.maxAnisotropy = 8
        } else {
            material.diffuse.contents = GLBColor.linear(factor)
        }
        material.metalness.contents = NSNumber(value: pbr?.metallicFactor ?? 1)
        material.roughness.contents = NSNumber(value: pbr?.roughnessFactor ?? 1)
        if let emissive = source.emissiveFactor, emissive.count == 3, emissive.contains(where: { $0 > 0 }) {
            material.emission.contents = GLBColor.linear(emissive + [1])
        }
        if source.alphaMode == "BLEND" {
            material.transparency = CGFloat(factor.count > 3 ? factor[3] : 1)
            material.blendMode = .alpha
            material.transparencyMode = .dualLayer
            material.writesToDepthBuffer = false
        }
        material.isDoubleSided = source.doubleSided ?? false
        return material
    }

    func mesh(_ source: Document.Mesh, materials: [SCNMaterial]) -> [SCNGeometry] {
        source.primitives.compactMap { primitive -> SCNGeometry? in
            guard (primitive.mode ?? 4) == 4, let positionIndex = primitive.attributes["POSITION"] else { return nil }
            let positions = floats(positionIndex)
            let count = positions.count / 3
            guard count > 0 else { return nil }
            var sources = [Self.source(positions, semantic: .vertex, width: 3)]
            if let normal = primitive.attributes["NORMAL"] {
                let normals = floats(normal)
                if normals.count == count * 3 { sources.append(Self.source(normals, semantic: .normal, width: 3)) }
            }
            if let uv = primitive.attributes["TEXCOORD_0"] {
                let uvs = floats(uv)
                if uvs.count == count * 2 { sources.append(Self.source(uvs, semantic: .texcoord, width: 2)) }
            }
            let order: [UInt32] = primitive.indices.map { indices($0) } ?? (0..<UInt32(count)).map { $0 }
            guard order.count >= 3 else { return nil }
            let element = SCNGeometryElement(data: order.withUnsafeBufferPointer { Data(buffer: $0) }, primitiveType: .triangles,
                                             primitiveCount: order.count / 3, bytesPerIndex: 4)
            let geometry = SCNGeometry(sources: sources, elements: [element])
            geometry.name = source.name
            if let index = primitive.material, materials.indices.contains(index) { geometry.materials = [materials[index]] }
            return geometry
        }
    }

    private static func source(_ values: [Float], semantic: SCNGeometrySource.Semantic, width: Int) -> SCNGeometrySource {
        SCNGeometrySource(data: values.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: semantic, vectorCount: values.count / width,
                          usesFloatComponents: true, componentsPerVector: width, bytesPerComponent: 4, dataOffset: 0,
                          dataStride: width * 4)
    }
}

enum GLBColor {
    /// A glTF colour factor (linear RGB) as a colour SceneKit reads in that space.
    static func linear(_ components: [Float]) -> CGColor {
        let values = (components + [1, 1, 1, 1]).prefix(4).map { CGFloat($0) }
        let space = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGColor(colorSpace: space, components: values) ?? CGColor(gray: 0.5, alpha: 1)
    }
}

private extension Data {
    func u32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }
}
