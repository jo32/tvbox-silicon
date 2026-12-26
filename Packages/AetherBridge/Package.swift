// swift-tools-version: 6.1
import PackageDescription

// YXAether: the app's AetherEngine player engine as one dynamic framework (Docs/aether-engine.md). The app loads it at
// run time and never links it (App/AetherBridging.swift), so the engine keeps its own floor (iOS / tvOS 17.4) and calls
// its own FFmpeg frameworks, not the app's static FFmpeg. Scripts/build-apple-aether.sh builds it for every platform.
let package = Package(
    name: "AetherBridge",
    platforms: [.iOS("17.4"), .tvOS("17.4"), .macOS(.v15)],
    products: [.library(name: "YXAether", type: .dynamic, targets: ["YXAether"])],
    dependencies: [
        // Pinned exactly: Vendor/Aether/UPSTREAM.md names this tag as the source the app ships (LGPL-3.0). Four of its
        // optional components are on. Two for Dolby Vision 7 with a full enhancement layer (FEL, Docs/dolby-vision-fel.md):
        // the dual-layer composer, which decodes both layers and composes the picture on the GPU, and the curve fold,
        // which folds the layer into the 8.1 RPU where the composer doesn't run. Two for sound with heights (Docs/object-audio.md):
        // the TrueHD Atmos and DTS:X decoders, whose objects are rendered to 7.1.4. Their licence note is in UPSTREAM.md.
        .package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.83.1",
                 traits: ["DualLayerDolbyVision", "DolbyVisionFelCurves", "TrueHDObjectAudio", "DTSXObjectAudio"]),
    ],
    targets: [
        .target(
            name: "YXAether",
            dependencies: [.product(name: "AetherEngine", package: "AetherEngine")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            // The engine's FFmpeg frameworks sit next to this one in the app's Frameworks folder.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@loader_path/..",
                                           "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../.."])]
        ),
    ]
)
