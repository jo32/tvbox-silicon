// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "TVCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [.library(name: "TVCore", targets: ["TVCore"]), .library(name: "WidgetData", targets: ["WidgetData"]), .executable(name: "TVBoxProbe", targets: ["TVBoxProbe"])],
    dependencies: [.package(url: "https://github.com/swhitty/SwiftDraw", exact: "0.29.0")],
    targets: [.executableTarget(name: "TVBoxProbe", dependencies: ["TVCore"]), .target(name: "TVCore", dependencies: ["DexRuntime", "QuickJS", "TVMedia", "SMBClient", "CArchive", "WidgetData", .product(name: "SwiftDraw", package: "SwiftDraw")], resources: [.process("Resources"), .copy("ScriptAssets")]),
        .target(name: "DexRuntime", path: "Vendor/DexRuntime", exclude: ["LICENSE", "UPSTREAM.md", "Core/Base/dx_fuzz.c", "Core/DEX/dx_verifier.c"], publicHeadersPath: "include", cSettings: [.define("NDEBUG")], linkerSettings: [.linkedLibrary("z")]), .target(name: "QuickJS", path: "Vendor/QuickJS", exclude: ["LICENSE", "UPSTREAM.md"], sources: ["quickjs.c", "libregexp.c", "libunicode.c", "dtoa.c", "TVScript.c"], publicHeadersPath: "include", cSettings: [.define("_GNU_SOURCE"), .define("QUICKJS_NG_BUILD"), .define("NDEBUG")]),
        // SMB shares in Cloud Files (Sources/TVCore/SMB.swift). Written before strict concurrency.
        .target(name: "SMBClient", path: "Vendor/SMBClient", exclude: ["LICENSE", "UPSTREAM.md"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // RAR, RAR 5 and 7-Zip comic archives (Sources/TVCore/ComicLibArchive.swift): the libarchive every Apple SDK ships.
        .systemLibrary(name: "CArchive", path: "Sources/CArchive"),
        // Scripts/build-apple-ffmpeg.sh makes the library Vendor/FFmpeg links to.
        .binaryTarget(name: "FFmpeg", path: "Vendor/FFmpeg/FFmpeg.xcframework"),
        // Scripts/build-apple-libass.sh makes the library Vendor/LibASS links to: libass, FreeType, HarfBuzz, FriBidi.
        .binaryTarget(name: "LibASS", path: "Vendor/LibASS/LibASS.xcframework"),
        .target(name: "TVMedia", dependencies: ["FFmpeg", "LibASS"], publicHeadersPath: "include", cSettings: [.define("NDEBUG")], linkerSettings: [.linkedLibrary("z"), .linkedLibrary("iconv"), .linkedLibrary("c++"), .linkedLibrary("hvf"), .linkedFramework("CoreText"), .linkedFramework("AudioToolbox"), .linkedFramework("VideoToolbox"), .linkedFramework("CoreMedia"), .linkedFramework("CoreVideo"), .linkedFramework("CoreFoundation"), .linkedFramework("Foundation"), .linkedFramework("Metal")]),
        // What the widgets show (Docs/widgets.md): the only module the widget extension links, so it stays tiny.
        .target(name: "WidgetData"),
        .testTarget(name: "TVCoreTests", dependencies: ["TVCore", "WidgetData"], resources: [.copy("Fixtures")])]
)
