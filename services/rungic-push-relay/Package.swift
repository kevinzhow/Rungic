// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "rungic-push-relay",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "rungic-push-relay", targets: ["Run"]),
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", from: "4.119.0"),
        .package(url: "https://github.com/vapor/apns.git", exact: "5.1.0"),
        // Same URL vapor/apns uses; declared directly so the APNSCore types can be imported.
        .package(url: "https://github.com/kylebrowning/APNSwift.git", from: "7.1.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.29.0"),
        // X509 reads the peer certificate (Vapor exposes it as X509.ValidatedCertificateChain);
        // tests also use it to generate throwaway certificates.
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.14.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.0.0"),
        // FCM (Android): signs the service account's OAuth2 assertion (RS256); AsyncHTTPClient
        // reaches Google's token endpoint and FCM (tests: also the mTLS client).
        .package(url: "https://github.com/vapor/jwt-kit.git", from: "5.0.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.25.0"),
    ],
    targets: [
        .target(
            name: "RungicPushRelay",
            dependencies: [
                .product(name: "Vapor", package: "vapor"),
                .product(name: "VaporAPNS", package: "apns"),
                .product(name: "APNS", package: "APNSwift"),
                .product(name: "APNSCore", package: "APNSwift"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "JWTKit", package: "jwt-kit"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
            ]
        ),
        .executableTarget(
            name: "Run",
            dependencies: [
                .target(name: "RungicPushRelay"),
            ]
        ),
        .testTarget(
            name: "RungicPushRelayTests",
            dependencies: [
                .target(name: "RungicPushRelay"),
                .product(name: "XCTVapor", package: "vapor"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "APNSCore", package: "APNSwift"),
                .product(name: "JWTKit", package: "jwt-kit"),
                // A throwaway RSA key for the fake Google token endpoint.
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ]
        ),
    ]
)
