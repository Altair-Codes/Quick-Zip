// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let universalPrebuilt = "\(packageRoot)/Vendor/prebuilt/universal"
let arm64Prebuilt = "\(packageRoot)/Vendor/prebuilt/arm64"
let vendorPrebuilt = FileManager.default.fileExists(atPath: "\(universalPrebuilt)/lib/libarchive.a")
    ? universalPrebuilt
    : arm64Prebuilt
let vendorInclude = "\(vendorPrebuilt)/include"
let vendorLib = "\(vendorPrebuilt)/lib"

let package = Package(
    name: "QuickZipCore",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "ArchiveCore",
            targets: ["ArchiveCore"]
        ),
        .executable(
            name: "QuickZipProbe",
            targets: ["QuickZipProbe"]
        ),
    ],
    targets: [
        .target(
            name: "CLibArchive",
            path: "ArchiveCore/CLibArchive",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I", vendorInclude]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L", vendorLib,
                    "-larchive",
                    "-llzma",
                ]),
                .linkedLibrary("z"),
                .linkedLibrary("bz2"),
                .linkedLibrary("iconv"),
            ]
        ),
        .target(
            name: "ArchiveCore",
            dependencies: ["CLibArchive"],
            path: "ArchiveCore",
            exclude: [
                "CLibArchive",
                "Probe",
            ],
            sources: [
                "Models",
                "FileIO",
                "Engine",
            ]
        ),
        .executableTarget(
            name: "QuickZipProbe",
            dependencies: ["ArchiveCore"],
            path: "ArchiveCore/Probe"
        ),
        .testTarget(
            name: "ArchiveCoreTests",
            dependencies: ["ArchiveCore"],
            path: "QuickZipTests/ArchiveCoreTests"
        ),
        .testTarget(
            name: "FileIOTests",
            dependencies: ["ArchiveCore"],
            path: "QuickZipTests/FileIOTests"
        ),
    ]
)
