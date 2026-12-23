// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftFolderIndex",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SwiftFolderIndex", targets: ["SwiftFolderIndex"])],
    targets: [
        .target(name: "SwiftFolderIndex"),
        .testTarget(name: "SwiftFolderIndexTests", dependencies: ["SwiftFolderIndex"])
    ]
)
