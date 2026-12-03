import Foundation
import WhisperKit

/// Whisper on the phone (Settings → Recognition → Whisper), through WhisperKit.
///
/// Apple's recogniser can't be told what to expect in Romanian — iOS has no
/// Romanian data for its custom language models — so it guesses among all of
/// Romanian, and short or similar-sounding words come back wrong ("Puiul meu"
/// for "Fiul meu", nothing for "mic"). Whisper is an open model (OpenAI, MIT
/// licence) that runs entirely on the phone and takes a text prompt: each
/// answer is transcribed with the drill's expected answer as the prompt, which
/// steers it toward the course's words without forcing them.
///
/// Apple's recogniser keeps running alongside to decide when the learner has
/// finished; Whisper transcribes the recorded answer at that moment. Both
/// transcripts are kept with every attempt, so the two can be compared from
/// the results.
///
/// The model (large-v3, the 2024-09-30 release, compressed to 626 MB) is
/// downloaded once, on request, into Application Support (not backed up to
/// iCloud). The first load compiles it for the phone's Neural Engine, which
/// takes a few minutes; later loads take seconds. Tested on the phone against
/// the full model (too big: iOS kills the app while loading it) and the 2023
/// large-v3 at 947 MB (34 right of 150 against this one's 53, at 2.6 s an
/// answer against 1.1 s): this is the best one the phone can run.
@MainActor
final class WhisperEngine: ObservableObject {
    static let shared = WhisperEngine()
    static let variant = "large-v3-v20240930_626MB"
    static let megabytes = 630

    enum State: Equatable {
        case notDownloaded
        case downloading(Double)      // 0...1
        case loading                  // first time: compiling for the Neural Engine
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .notDownloaded
    private var pipe: WhisperKit?

    private let base: URL = {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Whisper", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    private static let folderName = "openai_whisper-" + variant

    /// The downloaded model, looked up under `base` every time. A stored
    /// absolute path breaks: reinstalling the app (a Sideloadly refresh) moves
    /// its data folder, so from 25 November the old path pointed nowhere and
    /// the app fell back to Apple's recogniser without a word.
    private var modelFolder: URL? {
        // Hidden folders skipped: the downloader's .cache mirrors the model's
        // folder names but holds only download metadata.
        guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])
        else { return nil }
        for case let url as URL in walk where url.lastPathComponent == Self.folderName {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            if items.contains(where: { $0.hasSuffix(".mlmodelc") }) { return url }
        }
        return nil
    }

    /// The models tried in the December 2026 test (1.6 GB and 947 MB), and
    /// their download metadata: gigabytes on the phone that nothing uses.
    private func deleteOtherModels() {
        guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey])
        else { return }
        var doomed: [URL] = []
        for case let url as URL in walk {
            let name = url.lastPathComponent
            if name.hasPrefix("openai_whisper-") && name != Self.folderName {
                doomed.append(url)
                walk.skipDescendants()
            }
        }
        for url in doomed {
            try? FileManager.default.removeItem(at: url)
            Log.write("whisper: deleted \(url.lastPathComponent)", "speech")
        }
        for key in ["whisperVariant", "whisperTests", "whisperLoading", "whisperFolder"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    var isReady: Bool { state == .ready }

    /// Whisper is the chosen recogniser but can't run yet: what's wrong and
    /// what to do, in a sentence. Nil when it is ready.
    var problem: String? {
        switch state {
        case .ready: return nil
        case .notDownloaded:
            return "Whisper isn't on this phone, so only Apple's recogniser checks your answers, and it misses short words. Download Whisper (\(Self.megabytes) MB, on Wi-Fi)."
        case .downloading(let p):
            return "Whisper is downloading (\(Int(p * 100))%). Until it's ready, only Apple's recogniser checks your answers."
        case .loading:
            return "Whisper is getting ready (the first time takes a few minutes; keep the app open). Until then, only Apple's recogniser checks your answers."
        case .failed(let why):
            return "Whisper didn't start (\(why)), so only Apple's recogniser checks your answers. Try again, on Wi-Fi."
        }
    }

    var statusText: String {
        switch state {
        case .notDownloaded: return "not downloaded"
        case .downloading(let p): return "downloading, \(Int(p * 100))%"
        case .loading: return "preparing — the first time takes a few minutes"
        case .ready: return "ready"
        case .failed(let why): return "failed: \(why)"
        }
    }

    /// At launch: load the model if it was downloaded before.
    func loadIfDownloaded() {
        guard state == .notDownloaded else { return }
        deleteOtherModels()
        guard let folder = modelFolder else {
            Log.write("whisper: no model on the phone (looked under \(base.path))", "speech")
            return
        }
        Task { await load(folder) }
    }

    /// Download, or Try again after a failure: fetch the model (WhisperKit
    /// skips files already there), then load it. A model already on the
    /// phone that hasn't been tried yet is just loaded.
    func download() {
        switch state {
        case .downloading, .loading, .ready: return
        default: break
        }
        if state == .notDownloaded, let folder = modelFolder {
            Task { await load(folder) }
            return
        }
        state = .downloading(0)
        Log.write("whisper: downloading \(Self.variant)", "speech")
        Task {
            do {
                let folder = try await WhisperKit.download(variant: Self.variant, downloadBase: base) { progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in
                        if case .downloading = WhisperEngine.shared.state {
                            WhisperEngine.shared.state = .downloading(fraction)
                        }
                    }
                }
                Log.write("whisper: downloaded to \(folder.lastPathComponent)", "speech")
                await load(folder)
            } catch {
                state = .failed(error.localizedDescription)
                Log.write("whisper: download failed: \(error)", "speech")
            }
        }
    }

    private func load(_ folder: URL) async {
        state = .loading
        let started = Date()
        do {
            // The tokenizer is fetched on the first load; kept next to the model
            // so later loads work offline.
            let config = WhisperKitConfig(modelFolder: folder.path, tokenizerFolder: base,
                                          verbose: false, logLevel: .error,
                                          prewarm: true, load: true, download: false)
            pipe = try await WhisperKit(config)
            state = .ready
            Log.write("whisper: ready in \(String(format: "%.0f", Date().timeIntervalSince(started))) s", "speech")
        } catch {
            pipe = nil
            state = .failed(error.localizedDescription)
            Log.write("whisper: load failed: \(error)", "speech")
        }
    }

    /// Transcribe one answer (16 kHz mono). `prompt` is the drill's expected
    /// answer and its accepted phrasings: Whisper reads it as the text that
    /// came just before, which makes those words likely without forcing them.
    func transcribe(_ audio: [Float], prompt: String) async -> String? {
        guard let pipe, !audio.isEmpty else { return nil }
        var options = DecodingOptions()
        options.language = "ro"
        options.detectLanguage = false
        options.temperature = 0
        options.temperatureFallbackCount = 2
        options.usePrefillPrompt = true
        options.skipSpecialTokens = true
        options.withoutTimestamps = true
        if let tokenizer = pipe.tokenizer {
            let begin = tokenizer.specialTokens.specialTokenBegin
            options.promptTokens = tokenizer.encode(text: " " + prompt).filter { $0 < begin }
        }
        do {
            let results = try await pipe.transcribe(audioArray: audio, decodeOptions: options)
            let text = results.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        } catch {
            Log.write("whisper: transcribe failed: \(error)", "speech")
            return nil
        }
    }
}
