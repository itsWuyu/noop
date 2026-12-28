// swift-tools-version: 5.9
import PackageDescription

// Zepp OS (Amazfit Helio Strap) BLE protocol: framing, auth, history fetch, record decoders, plus the
// one-time auth-key lookup. No CoreBluetooth. Derived from OpenCircuit; see NOTICE.md for the terms.
let package = Package(
    name: "ZeppProtocol",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "ZeppProtocol", targets: ["ZeppProtocol"]),
    ],
    targets: [
        .target(name: "ZeppProtocol"),
        .testTarget(name: "ZeppProtocolTests", dependencies: ["ZeppProtocol"]),
    ]
)