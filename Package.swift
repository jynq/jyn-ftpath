// swift-tools-version:6.0

import PackageDescription

let package = Package(
    name: "JynFTPathCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RemoteFileSystem", targets: ["RemoteFileSystem"]),
        .library(name: "FileTransferDomain", targets: ["FileTransferDomain"]),
        .library(name: "LocalFileSystem", targets: ["LocalFileSystem"]),
        .library(name: "PlatformSecurity", targets: ["PlatformSecurity"]),
        .library(name: "SFTPTransport", targets: ["SFTPTransport"]),
        .executable(name: "transfer-benchmark", targets: ["TransferBenchmark"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/Citadel.git", exact: "0.12.1"),
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", "0.3.8"..<"0.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.0.0"),
    ],
    targets: [
        .target(name: "RemoteFileSystem"),
        .target(name: "RemoteFileSystemTesting", dependencies: ["RemoteFileSystem"]),
        .target(name: "FileTransferDomain", dependencies: ["RemoteFileSystem"]),
        .target(name: "LocalFileSystem", dependencies: ["RemoteFileSystem"]),
        .target(name: "PlatformSecurity", dependencies: ["FileTransferDomain"]),
        .target(name: "CBcryptBridge"),
        .target(
            name: "SFTPTransport",
            dependencies: [
                "RemoteFileSystem",
                "FileTransferDomain",
                "CBcryptBridge",
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .executableTarget(
            name: "TransferBenchmark",
            dependencies: ["RemoteFileSystem", "SFTPTransport", .product(name: "Crypto", package: "swift-crypto")]
        ),
        .testTarget(
            name: "SFTPTransportTests",
            dependencies: ["RemoteFileSystem", "FileTransferDomain", "LocalFileSystem", "SFTPTransport"]
        ),
        .testTarget(
            name: "FileTransferDomainTests",
            dependencies: ["RemoteFileSystem", "RemoteFileSystemTesting", "FileTransferDomain"]
        ),
        .testTarget(name: "LocalFileSystemTests", dependencies: ["RemoteFileSystem", "LocalFileSystem"]),
    ]
)
