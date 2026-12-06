// swift-tools-version:6.0
import PackageDescription

// Keep this version equal to the exact libsignal version in the Xcode project.
// Checksum published by signalapp/libsignal in the v0.109.1 GitHub release.
let package = Package(
    name: "SignalBinary",
    platforms: [.iOS(.v16)],
    products: [.library(name: "LibSignalFfi", targets: ["LibSignalFfi"])],
    targets: [
        .binaryTarget(
            name: "LibSignalFfi",
            url: "https://build-artifacts.signal.org/libraries/libsignal-client-ios-build-v0.109.1.xcframework.zip",
            checksum: "922e59d4f44bee00d5690a36a9bc82975f6c855f697b31adf1ca8e028626b1c3"
        )
    ]
)
