import CoreML
import FluidAudio
import Foundation

// items.json: [{"id", "path"}] of 16 kHz mono WAVs (systems/fluid_common.wav makes them). Writes the
// fluidasr shape: {"clips": [{"id","text","ms","audioSeconds","cappedWindows","tokens","alignmentError"}],
// "loadSeconds", "peakBytes"}. `tokens` are FluidAudio's timed tokens, a leading "▁" where a word
// starts (`s`, `e` in ms, `c` the CTC confidence), when the folder holds the word timestamp heads.
// `sliding` is FluidAudio's default for English: 35 s windows every 30 s, stitched in the overlap.
// `pause` cuts windows of at most 30 s at the quietest point, as the PyTorch runs (cohere2_worker.py) do.
struct Item: Decodable { let id: String; let path: String }
struct TokenOut: Encodable { let t: String; let c: Float; let s: Int; let e: Int }
struct ClipOut: Encodable {
    let id: String; let text: String; let ms: Double; let audioSeconds: Double; let cappedWindows: Int
    let tokens: [TokenOut]?; let alignmentError: String?
}
struct RunOut: Encodable { let clips: [ClipOut]; let loadSeconds: Double; let peakBytes: Int }

let windowSeconds: Float = 30
let chunkings: [String: CoherePipeline.ChunkingMode] = ["sliding": .sliding, "pause": .pauseAligned(maxSeconds: windowSeconds)]

func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }

func peakResidentBytes() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int(usage.ru_maxrss)
}

func samples(of url: URL) throws -> [Float] {
    let data = try Data(contentsOf: url)
    // ffmpeg writes a plain 44-byte header for 16-bit PCM; find the data chunk rather than assume it.
    guard let marker = data.range(of: Data("data".utf8)) else { throw CocoaError(.fileReadCorruptFile) }
    let pcm = data[(marker.upperBound + 4)...]
    return pcm.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
}

let arguments = CommandLine.arguments
guard arguments.count == 5, let chunking = chunkings[arguments[1]] else {
    FileHandle.standardError.write(Data("usage: cohereasr <sliding|pause> <q8 model folder> <items.json> <out.json>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[2])
let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[3])))

let loadStart = ContinuousClock.now
let models = try await CoherePipeline.loadModels(encoderDir: folder, decoderDir: folder, vocabDir: folder, model: .transcribe2Nano)
let pipeline = CoherePipeline()
_ = try await pipeline.transcribe(audio: [Float](repeating: 0, count: 32000), models: models)
let loadSeconds = seconds(ContinuousClock.now - loadStart)

var clips: [ClipOut] = []
for item in items {
    let audio = try samples(of: URL(fileURLWithPath: item.path))
    let start = ContinuousClock.now
    let result = try await pipeline.transcribeLong(audio: audio, models: models, language: .english, transcriptMode: .verbatim, chunking: chunking)
    let elapsed = seconds(ContinuousClock.now - start)
    let tokens = result.tokenTimings?.map { TokenOut(t: $0.token, c: $0.confidence, s: Int($0.startTime * 1000), e: Int($0.endTime * 1000)) }
    clips.append(ClipOut(id: item.id, text: result.text, ms: elapsed * 1000, audioSeconds: Double(audio.count) / 16000, cappedWindows: result.cappedWindows,
                         tokens: tokens, alignmentError: result.alignmentError))
    print(item.id, Int(Double(audio.count) / 16000), "s audio", Int(elapsed * 1000), "ms", result.cappedWindows, "capped",
          "encoder", Int(result.encoderSeconds * 1000), "decoder", Int(result.decoderSeconds * 1000), "alignment", Int(result.alignmentSeconds * 1000),
          "tokens", result.tokenIds.count)
}
try JSONEncoder().encode(RunOut(clips: clips, loadSeconds: loadSeconds, peakBytes: peakResidentBytes())).write(to: URL(fileURLWithPath: arguments[4]))
