// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenHoyiIpad",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "HoyiProtocol", targets: ["HoyiProtocol"]),
        .library(name: "HoyiSession", targets: ["HoyiSession"]),
        .library(name: "HoyiDiagnostics", targets: ["HoyiDiagnostics"]),
        .library(name: "HoyiData", targets: ["HoyiData"]),
        .library(name: "HoyiPresentation", targets: ["HoyiPresentation"]),
        .library(name: "HoyiBluetooth", targets: ["HoyiBluetooth"]),
        .library(name: "HoyiAI", targets: ["HoyiAI"]),
        .library(name: "HoyiNetwork", targets: ["HoyiNetwork"]),
    ],
    targets: [
        .target(
            name: "HoyiProtocol"
        ),
        .target(
            name: "HoyiSession",
            dependencies: ["HoyiProtocol"]
        ),
        .target(
            name: "HoyiDiagnostics"
        ),
        .target(
            name: "HoyiData",
            dependencies: ["HoyiProtocol", "HoyiSession"],
            resources: [.process("Resources")]
        ),
        .target(
            name: "HoyiPresentation",
            dependencies: ["HoyiProtocol", "HoyiSession", "HoyiData"]
        ),
        .target(
            name: "HoyiBluetooth",
            dependencies: ["HoyiProtocol", "HoyiSession", "HoyiDiagnostics"]
        ),
        .target(
            name: "HoyiAI",
            dependencies: ["HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"]
        ),
        .target(
            name: "HoyiNetwork",
            dependencies: ["HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"]
        ),
        .testTarget(
            name: "HoyiProtocolTests",
            dependencies: ["HoyiProtocol"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "HoyiSessionTests",
            dependencies: ["HoyiSession", "HoyiProtocol"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "HoyiDiagnosticsTests",
            dependencies: ["HoyiDiagnostics"]
        ),
        .testTarget(
            name: "HoyiDataTests",
            dependencies: ["HoyiData", "HoyiProtocol", "HoyiSession"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "HoyiPresentationTests",
            dependencies: ["HoyiPresentation", "HoyiProtocol", "HoyiSession", "HoyiData"]
        ),
        .testTarget(
            name: "HoyiBluetoothTests",
            dependencies: ["HoyiBluetooth", "HoyiProtocol", "HoyiSession", "HoyiDiagnostics"]
        ),
        .testTarget(
            name: "HoyiAITests",
            dependencies: ["HoyiAI", "HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"]
        ),
        .testTarget(
            name: "HoyiNetworkTests",
            dependencies: ["HoyiNetwork", "HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"]
        ),
    ]
)
