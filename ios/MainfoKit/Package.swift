// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MainfoKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "MainfoKit", targets: ["MainfoKit"])],
    targets: [
        .target(name: "MainfoKit"),
        .testTarget(name: "MainfoKitTests", dependencies: ["MainfoKit"]),
    ],
    swiftLanguageModes: [.v6]
)
