// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TelegramSupport",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [.library(name: "TelegramSupport", targets: ["TelegramSupport"])],
    dependencies: [.package(url: "https://github.com/Swiftgram/TDLibKit.git", revision: "72f8e593c4dc4c122b5af394160686aa615f3a0e")],
    targets: [
        .target(name: "TelegramSupport", dependencies: [.product(name: "TDLibKit", package: "TDLibKit")]),
        .testTarget(name: "TelegramSupportTests", dependencies: ["TelegramSupport"])
    ],
    swiftLanguageModes: [.v5]
)
