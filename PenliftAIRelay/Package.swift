// swift-tools-version: 5.9
import PackageDescription

// The Penlift AI relay: a small web service that lets a signed-in Penlift customer use
// Generate and Write's summary without an Anthropic account. It checks the customer's
// sign-in with the Sasan Platform, keeps the allowance and the budget, and passes the
// request to Anthropic with a key only it holds. The rules are the app's own, from
// CNCCore; this package adds the network and the file the counts are kept in.
let package = Package(
    name: "PenliftAIRelay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../CNCCore"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.21.0"),
        // Used directly by the server, so named here and not left to arrive with the others.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "RelayCore",
            dependencies: [.product(name: "CNCCore", package: "CNCCore")]
        ),
        .executableTarget(
            name: "penlift-ai-relay",
            dependencies: [
                "RelayCore",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore"]),
    ]
)
