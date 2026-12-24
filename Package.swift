// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AIQuotaBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AIQuotaCore", targets: ["AIQuotaCore"]),
        .executable(name: "AIQuotaBar", targets: ["AIQuotaBar"])
    ],
    targets: [
        .target(
            name: "AIQuotaCore",
            path: "Sources/AIQuotaCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "AIQuotaBar",
            dependencies: ["AIQuotaCore"],
            path: "Sources/AIQuotaBar",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("WebKit"),
                .linkedFramework("Network")
            ]
        ),
        .testTarget(
            name: "AIQuotaBarTests",
            dependencies: ["AIQuotaCore"],
            path: "Tests/AIQuotaBarTests"
        )
    ]
)
