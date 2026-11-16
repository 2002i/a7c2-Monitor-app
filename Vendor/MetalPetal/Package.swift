// swift-tools-version:5.1
import PackageDescription
let package = Package(name: "MetalPetal", platforms: [.iOS(.v11), .macOS(.v10_13)], products: [.library(name: "MetalPetal", targets: ["MetalPetal"])], targets: [.target(name: "MetalPetal", dependencies: ["MetalPetalObjectiveC"]), .target(name: "MetalPetalObjectiveC", dependencies: [])], cxxLanguageStandard: .cxx14)
