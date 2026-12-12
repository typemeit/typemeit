// swift-tools-version: 6.0
import PackageDescription

// Transcribes WAV files with Cohere Transcribe 2 Nano through FluidAudio's CoherePipeline (Core ML,
// INT8 encoder + FP16 decoder). Its own package because fluidasr pins FluidAudio 0.17.5 for the
// Parakeet-family systems, and Cohere Transcribe 2 arrived in 0.18.6. Pinned to the main commit
// that holds word timestamps (#1240), the re-exported models some Neural Engines need (#1243) and the
// fix for word timestamps running 6x slower on an M4 (#1248), none of them in a tagged release yet.
// usage: cohereasr <sliding|pause> <q8 model folder> <items.json> <out.json>
let package = Package(
    name: "cohereasr",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", revision: "21da845be254c736aa7f02e68e0b5e129f8deb6f")],
    targets: [
        .executableTarget(name: "cohereasr", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")], path: "Sources/cohereasr", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
