// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dotshelf",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Dotshelf",
            path: "Sources/Dotshelf",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("Quartz"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Vision"),
                .linkedFramework("PDFKit"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
    ]
)
