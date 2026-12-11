// swift-tools-version:6.0
import PackageDescription
import Foundation

// NexioUI needs SwiftUI's macros (@State, @Observable), which ship only with a full Xcode.
// It is always part of the package so Xcode can resolve the product; set NEXIO_CORE_ONLY=1 to build just the
// core targets with the Command Line Tools.
let hasXcode = ProcessInfo.processInfo.environment["NEXIO_CORE_ONLY"] == nil

var package = Package(
    name: "NexioCore",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "NexioDomain", targets: ["NexioDomain"]),
        .library(name: "NexioData", targets: ["NexioData"]),
        .library(name: "NexioStore", targets: ["NexioStore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.9.0"),
    ],
    targets: [
        // Pure Swift: rules, models, agents, AI gateway. No UIKit, so `swift test` runs on a Mac.
        .target(name: "NexioDomain", path: "Sources/NexioDomain"),
        // Providers, Instagram Graph API, media hosting: URLSession only.
        .target(name: "NexioData", dependencies: ["NexioDomain"], path: "Sources/NexioData"),
        // SQLite via GRDB. Same table and column names as the Android Room schema.
        .target(name: "NexioStore", dependencies: ["NexioDomain", "NexioData", .product(name: "GRDB", package: "GRDB.swift")], path: "Sources/NexioStore"),
        .testTarget(name: "NexioDomainTests", dependencies: ["NexioDomain"], path: "Tests/NexioDomainTests"),
    ]
)

if hasXcode {
    // SwiftUI screens and the app container.
    package.products.append(.library(name: "NexioUI", targets: ["NexioUI"]))
    package.targets.append(.target(name: "NexioUI", dependencies: ["NexioDomain", "NexioData", "NexioStore"], path: "Sources/NexioUI", resources: [.process("Resources")]))
}
