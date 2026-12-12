// swift-tools-version: 6.0
import PackageDescription

// Runs the app's own Transcriber (and the meeting chunk loop around it) on WAV files.
// run.sh copies the app's sources in and generates Sources/appasr/Stubs.swift; build with it.
let package = Package(
    name: "appasr",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", revision: "21da845be254c736aa7f02e68e0b5e129f8deb6f")],
    targets: [
        .executableTarget(name: "appasr", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")], path: "Sources/appasr", swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-enable-bare-slash-regex"])]),
    ]
)
