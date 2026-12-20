import FluidAudio
import Foundation

/// The speech models the app can run. One is installed at a time: Ultra by
/// default, Nano when chosen in settings. Each is a hash-pinned tar from
/// typeme.it's release bucket; `make asr-model-sums MODEL=<ultra|nano>`
/// prints its pin.
enum SpeechModel: String, CaseIterable, Codable, Sendable {
    case ultra, nano

    struct Pin: Sendable {
        /// Names the folder under `ModelStore.asrDirectory`, a meeting's `transcription.asr` and `Settings.speechModelVersion`.
        let version: String
        let fileName: String
        let expectedBytes: Int64
        let sha256: String
        /// The files the loader opens, relative to the model's folder.
        let requiredFiles: [String]
    }

    nonisolated var pin: Pin {
        switch self {
        case .ultra: Pin(
            version: "parakeet-ultra-95eaa59a",
            fileName: "parakeet-ultra-95eaa59a.tar",
            expectedBytes: 632_186_880,
            sha256: "6b3a3cd5220c9597e50c12049384d18fb326ef0eee03b54a83bc05b87ca0cb04",
            requiredFiles: [ModelNames.ASR.preprocessorFile, ModelNames.ASR.encoderFile, ModelNames.ASR.decoderFile,
                            ModelNames.ASR.jointV3File, ModelNames.ASR.vocabularyFile])
        // Cohere Transcribe 2.0 Nano, FluidAudio's q8 Core ML export at
        // Hugging Face revision 98f452ae (Scripts/asr-model.sh nano).
        case .nano: Pin(
            version: "cohere-transcribe-2-nano-98f452ae",
            fileName: "cohere-transcribe-2-nano-98f452ae.tar",
            expectedBytes: 585_297_920,
            sha256: "732f0fbfcf5a07eed5a9e5b208c6098b90c0495c4dfdbab3445c0bd05a3159a9",
            requiredFiles: [ModelNames.CohereTranscribe.encoderV3CompiledFile, CoherePipeline.DecoderVariant.v4.compiledFileName,
                            ModelNames.CohereTranscribe.alignmentHeadCompiledFile, ModelNames.CohereTranscribe.alignmentTokenizer,
                            ModelNames.CohereTranscribe.vocab])
        }
    }

    /// What the settings menu calls it.
    var label: String {
        switch self {
        case .ultra: "parakeet"
        case .nano: "cohere nano"
        }
    }

    nonisolated var directory: URL { ModelStore.asrDirectory.appendingPathComponent(pin.version, isDirectory: true) }

    nonisolated var isInstalled: Bool {
        pin.requiredFiles.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
    }
}

/// Downloads and locates a speech model: its tar untarred to the model's
/// `directory` and loaded from there by `Transcriber`. A new model is a new
/// pin; the upgrade panel and the onboarding step read the name, the reason
/// and the size from here.
final class ModelStore: PinnedDownload {
    static let ultra = ModelStore(.ultra)
    static let nano = ModelStore(.nano)
    /// The model chosen in settings, installed or not.
    static var shared: ModelStore { Settings.shared.speechModel == .nano ? nano : ultra }

    /// What the upgrade panel and the onboarding row call it.
    nonisolated static let displayName = "speech model"
    nonisolated static let upgradeTitle = "a faster speech model"
    /// Why a person on an older model is asked to download this one.
    nonisolated static let upgradeReason = "dictation is about 3× faster, uses a quarter of the memory, and leaves your graphics card free during meetings."

    nonisolated static let modelsDirectory = SupportPaths.directory.appendingPathComponent("models", isDirectory: true)
    /// One folder per speech model version.
    nonisolated static let asrDirectory = modelsDirectory.appendingPathComponent("asr", isDirectory: true)
    /// The Parakeet GGUF earlier releases ran on transcribe.cpp.
    nonisolated static let legacyModelURL = modelsDirectory.appendingPathComponent("parakeet-unified-en-0.6b-Q8_0.gguf")

    /// The model `Transcriber` runs: the chosen one once installed, the
    /// other until then, so dictation keeps working while a switch downloads.
    nonisolated static var active: SpeechModel? {
        let chosen = Settings.storedSpeechModel
        return ([chosen] + SpeechModel.allCases.filter { $0 != chosen }).first { $0.isInstalled }
    }

    /// Some speech model is installed, so dictation and meetings can run.
    nonisolated static var isInstalled: Bool { active != nil }

    /// The version a meeting transcribed now is labelled with.
    nonisolated static var version: String { (active ?? Settings.storedSpeechModel).pin.version }

    let model: SpeechModel

    /// The size as the panel and the onboarding row show it.
    /// In whole megabytes, so the download's count changes once a megabyte
    /// rather than on every tick.
    nonisolated static func sizeLabel(_ bytes: Int64) -> String {
        Measurement(value: Double(bytes), unit: UnitInformationStorage.bytes).converted(to: .megabytes)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
            .lowercased()
    }

    /// Someone who finished onboarding on a model that is no longer the
    /// current one has to download it before dictating. A first run goes
    /// through onboarding instead.
    nonisolated static func needsUpgrade(onboardingComplete: Bool, currentInstalled: Bool) -> Bool {
        onboardingComplete && !currentInstalled
    }

    nonisolated static func downloadURL(_ model: SpeechModel) -> URL {
        #if DEBUG
        // Serves a locally built tar to a debug build before it is published.
        if let override = ProcessInfo.processInfo.environment["TYPEMEIT_MODEL_URL"], let url = URL(string: override) { return url }
        #endif
        return URL(string: "https://typeme.it/models/\(model.pin.fileName)")!
    }

    private init(_ model: SpeechModel) {
        self.model = model
        try? FileManager.default.createDirectory(at: ModelStore.modelsDirectory, withIntermediateDirectories: true)
        let pin = model.pin
        super.init(spec: Spec(name: ModelStore.displayName, url: ModelStore.downloadURL(model), expectedBytes: pin.expectedBytes, sha256: pin.sha256,
                              workDirectory: ModelStore.modelsDirectory, requiredFiles: pin.requiredFiles.map { "\(pin.version)/\($0)" },
                              folders: [.init(name: pin.version, destination: model.directory)], log: Log.model),
                   installed: model.isInstalled)
    }

    /// Called once `model` has loaded: it is recorded as the installed
    /// version, and what it replaced is deleted. Nothing is deleted before
    /// then, so a model that fails to load leaves the old one on disk.
    static func modelLoaded(_ model: SpeechModel) {
        Settings.shared.speechModelVersion = model.pin.version
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: legacyModelURL)
        let folders = (try? fileManager.contentsOfDirectory(at: asrDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.lastPathComponent != model.pin.version { try? fileManager.removeItem(at: folder) }
        for other in [ultra, nano] where other.model != model { other.markRemoved() }
    }

    override func didInstall() {
        Task { await Transcriber.shared.preload() }
    }
}
