// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FostaCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FostaCore",
            targets: ["FostaCore"]
        )
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite",
            pkgConfig: "sqlite3",
            providers: [
                .apt(["libsqlite3-dev"])
            ]
        ),
        .systemLibrary(
            name: "CZLib",
            pkgConfig: "zlib",
            providers: [
                .apt(["zlib1g-dev"])
            ]
        ),
        .target(
            name: "FostaCore",
            dependencies: [
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
                .target(name: "CZLib", condition: .when(platforms: [.linux]))
            ],
            path: "Sources/FostaCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "FostaCoreTests",
            dependencies: ["FostaCore"],
            path: "Tests/FostaCoreTests"
        )
    ]
)
