// swift-tools-version: 5.8
import PackageDescription

let package = Package(
    name: "A7C2Core",
    platforms: [.macOS(.v12), .iOS(.v15)],
    products: [.library(name: "A7C2Core", targets: ["A7C2Core"])],
    targets: [.target(name: "A7C2Core"), .testTarget(name: "A7C2CoreTests", dependencies: ["A7C2Core"])]
)
