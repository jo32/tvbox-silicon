// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "TVCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [.library(name: "TVCore", targets: ["TVCore"]), .library(name: "WidgetData", targets: ["WidgetData"]), .executable(name: "TVBoxProbe", targets: ["TVBoxProbe"])],
    // Read Aloud's GPU voice (KokoroMLX).
    dependencies: [.package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.33.0")],
    targets: [.executableTarget(name: "TVBoxProbe", dependencies: ["TVCore"]), .target(name: "TVCore", dependencies: ["OnnxRuntimeC", "DexRuntime", "QuickJS", "TVMedia", "TVMPV", "SMBClient", "CArchive", "WidgetData", "CrashSignal",
                                                 // Read Aloud's Kokoro voice; Apple TV has only ONNX Runtime from it, for OnnxRuntimeC (Sources/TVCore/KokoroVoice.swift).
                                                 .target(name: "SherpaOnnx", condition: .when(platforms: [.iOS, .macOS])),
                                                 .target(name: "KokoroMLX", condition: .when(platforms: [.iOS, .macOS]))], resources: [.process("Resources"), .copy("ScriptAssets")]),
        .target(name: "DexRuntime", path: "Vendor/DexRuntime", exclude: ["LICENSE", "UPSTREAM.md", "Core/Base/dx_fuzz.c", "Core/DEX/dx_verifier.c"], publicHeadersPath: "include", cSettings: [.define("NDEBUG")], linkerSettings: [.linkedLibrary("z")]), .target(name: "QuickJS", path: "Vendor/QuickJS", exclude: ["LICENSE", "UPSTREAM.md"], sources: ["quickjs.c", "libregexp.c", "libunicode.c", "dtoa.c", "TVScript.c"], publicHeadersPath: "include", cSettings: [.define("_GNU_SOURCE"), .define("QUICKJS_NG_BUILD"), .define("NDEBUG")]),
        // SMB shares in Cloud Files (Sources/TVCore/SMB.swift). Written before strict concurrency.
        .target(name: "SMBClient", path: "Vendor/SMBClient", exclude: ["LICENSE", "UPSTREAM.md"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // RAR, RAR 5 and 7-Zip comic archives (Sources/TVCore/ComicLibArchive.swift): the libarchive every Apple SDK ships.
        .systemLibrary(name: "CArchive", path: "Sources/CArchive"),
        // Scripts/build-apple-ffmpeg.sh makes the library Vendor/FFmpeg links to.
        .binaryTarget(name: "FFmpeg", path: "Vendor/FFmpeg/FFmpeg.xcframework"),
        // Scripts/build-apple-libass.sh makes the library Vendor/LibASS links to: libass, FreeType, HarfBuzz, FriBidi.
        .binaryTarget(name: "LibASS", path: "Vendor/LibASS/LibASS.xcframework"),
        // Scripts/build-apple-mpv.sh makes the library Vendor/MPV links to: libmpv and libplacebo, against the FFmpeg and
        // libass above (Docs/mpv-player-plan.md).
        .binaryTarget(name: "MPV", path: "Vendor/MPV/MPV.xcframework"),
        // Scripts/build-apple-sherpa-onnx.sh makes the library Vendor/SherpaOnnx links to: sherpa-onnx's C API and ONNX Runtime.
        .binaryTarget(name: "SherpaOnnx", path: "Vendor/SherpaOnnx/SherpaOnnx.xcframework"),
        // ONNX Runtime's own C API over the same library, for AI Coloring's model (Vendor/OnnxRuntimeC/UPSTREAM.md).
        .target(name: "OnnxRuntimeC", dependencies: ["SherpaOnnx"], path: "Vendor/OnnxRuntimeC",
                exclude: ["UPSTREAM.md"], publicHeadersPath: "include", linkerSettings: [.linkedLibrary("c++"), .linkedFramework("Foundation")]),
        // Kokoro on the GPU (Read Aloud): mlx-audio-swift's Kokoro network on MLX, Docs/novel-read-aloud.md.
        // The products carry the platform condition too: without it Xcode links MLX into the Apple TV app as well.
        .target(name: "KokoroMLX", dependencies: [.product(name: "MLX", package: "mlx-swift", condition: .when(platforms: [.iOS, .macOS])),
                                                  .product(name: "MLXNN", package: "mlx-swift", condition: .when(platforms: [.iOS, .macOS])),
                                                  .product(name: "MLXFast", package: "mlx-swift", condition: .when(platforms: [.iOS, .macOS]))],
                exclude: ["LICENSE.mlx-audio-swift", "UPSTREAM.md"]),
        .target(name: "TVMPV", dependencies: ["MPV", "FFmpeg", "LibASS"], publicHeadersPath: "include", linkerSettings: [.linkedLibrary("z"), .linkedLibrary("iconv"), .linkedLibrary("c++"), .linkedFramework("AVFoundation"), .linkedFramework("CoreMedia"), .linkedFramework("CoreVideo"), .linkedFramework("VideoToolbox"), .linkedFramework("AudioToolbox"), .linkedFramework("CoreImage"), .linkedFramework("CoreText"), .linkedFramework("Metal"), .linkedFramework("QuartzCore"), .linkedFramework("CoreFoundation"), .linkedFramework("Foundation"), .linkedFramework("UIKit", .when(platforms: [.iOS, .tvOS])), .linkedFramework("AppKit", .when(platforms: [.macOS])), .linkedFramework("CoreAudio", .when(platforms: [.macOS])), .linkedFramework("AudioUnit", .when(platforms: [.macOS]))]),
        .target(name: "TVMedia", dependencies: ["FFmpeg", "LibASS"], publicHeadersPath: "include", cSettings: [.define("NDEBUG")], linkerSettings: [.linkedLibrary("z"), .linkedLibrary("iconv"), .linkedLibrary("c++"), .linkedLibrary("hvf"), .linkedFramework("CoreText"), .linkedFramework("AudioToolbox"), .linkedFramework("VideoToolbox"), .linkedFramework("CoreMedia"), .linkedFramework("CoreVideo"), .linkedFramework("CoreFoundation"), .linkedFramework("Foundation"), .linkedFramework("Metal")]),
        // Where a crash was, on Apple TV, which has no MetricKit (Sources/TVCore/CrashReports.swift).
        .target(name: "CrashSignal", path: "Sources/CrashSignal"),
        // What the widgets show (Docs/widgets.md): the only module the widget extension links, so it stays tiny.
        .target(name: "WidgetData"),
        .testTarget(name: "TVCoreTests", dependencies: ["TVCore", "WidgetData"], resources: [.copy("Fixtures")])]
)
