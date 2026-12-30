// swift-tools-version:5.9
import PackageDescription

let release = "__RELEASE_URL__"

let package = Package(
    name: "SellwildSDK",
    platforms: [
        .iOS(.v15),
    ],
    products: [
        .library(name: "SellwildSDK", targets: ["SellwildSDK", "SellwildSDKDependencies"]),
    ],
    dependencies: [
        // Google Mobile Ads SDK (native render). Supports 12.0 through 13.x.
        .package(url: "https://github.com/googleads/swift-package-manager-google-mobile-ads.git", "12.0.0"..<"14.0.0"),
    ],
    targets: [
        .binaryTarget(
            name: "SellwildSDK",
            url: "\(release)/SellwildSDK.xcframework.zip",
            checksum: "__SHA_SellwildSDK__"
        ),
        // What the SDK links to. A binary target can't declare dependencies, so this empty one does.
        .target(
            name: "SellwildSDKDependencies",
            dependencies: [
                "SellwildPrebidSDK",
                "OMSDK_Sellwild",
                "Boltive",
                .product(name: "GoogleMobileAds", package: "swift-package-manager-google-mobile-ads"),
            ],
            path: "Sources/SellwildSDKDependencies"
        ),
        .binaryTarget(
            name: "SellwildPrebidSDK",
            url: "\(release)/SellwildPrebidSDK.xcframework.zip",
            checksum: "__SHA_SellwildPrebidSDK__"
        ),
        .binaryTarget(
            name: "OMSDK_Sellwild",
            url: "\(release)/OMSDK_Sellwild.xcframework.zip",
            checksum: "__SHA_OMSDK_Sellwild__"
        ),
        .binaryTarget(
            name: "Boltive",
            url: "__BOLTIVE_URL__",
            checksum: "__BOLTIVE_SHA__"
        ),
    ]
)
