// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Quintfold",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Quintfold", targets: ["Quintfold"])
    ],
    targets: [
        .target(
            name: "CMultitouch",
            path: "Sources/CMultitouch",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CWindowBridge",
            path: "Sources/CWindowBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedLibrary("objc")
            ]
        ),
        .executableTarget(
            name: "Quintfold",
            dependencies: ["CMultitouch", "CWindowBridge"],
            path: "Sources/Quintfold"
        )
    ]
)
