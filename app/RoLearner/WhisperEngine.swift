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
/// The model is downloaded once, on request, into Application Support (not
/// backed up to iCloud). The first load compiles it for the phone's Neural
/// Engine, which takes a few minutes; later loads take seconds.
@MainActor
final class WhisperEngine: ObservableObject {
    static let shared = WhisperEngine()

    /// The models Settings offers. On 12B–12D the 626 MB one got 33 of 160
    /// answers right where the same model uncompressed, on a PC, got 71: the
    /// others are there to find out on the phone whether compression is why.
    struct Model: Identifiable, Equatable {
        let id: String            // WhisperKit variant; the folder is "openai_whisper-" + id
        let label: String
        let megabytes: Int
    }
    static let models = [
        Model(id: "large-v3-v20240930_626MB", label: "Large v3 2024, compressed (626 MB)", megabytes: 630),
        Model(id: "large-v3-v20240930", label: "Large v3 2024, full (1.6 GB, may be too big)", megabytes: 1620),
        Model(id: "large-v3_947MB", label: "Large v3 2023, compressed (947 MB, slower)", megabytes: 950),
    ]
    static let defaultModel = models[0].id

    enum State: Equatable {
        case notDownloaded
        case downloading(Double)      // 0...1
        case loading                  // first time: compiling for the Neural Engine
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .notDownloaded
    @Published private(set) var variant: String =
        UserDefaults.standard.string(forKey: "whisperVariant") ?? WhisperEngine.defaultModel
    private var pipe: WhisperKit?

    var model: Model { Self.models.first { $0.id == variant } ?? Self.models[0] }

    private let base: URL = {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Whisper", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    /// A model's folder, looked up under `base` every time. A stored absolute
    /// path breaks: reinstalling the app (a Sideloadly refresh) moves its data
    /// folder, so from 25 November the old path pointed nowhere and the app
    /// fell back to Apple's recogniser without a word.
    private func folder(of variant: String) -> URL? {
        // Hidden folders skipped: the downloader's .cache mirrors the model's
        // folder names but holds only download metadata.
        guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])
        else { return nil }
        let name = "openai_whisper-" + variant
        for case let url as URL in walk where url.lastPathComponent == name {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            if items.contains(where: { $0.hasSuffix(".mlmodelc") }) { return url }
        }
        return nil
    }

    var isReady: Bool { state == .ready }

    /// Whisper is the chosen recogniser but can't run yet: what's wrong and
    /// what to do, in a sentence. Nil when it is ready.
    var problem: String? {
        switch state {
        case .ready: return nil
        case .notDownloaded:
            return "Whisper isn't on this phone, so only Apple's recogniser checks your answers, and it misses short words. Download Whisper (\(model.megabytes) MB, on Wi-Fi)."
        case .downloading(let p):
            return "Whisper is downloading (\(Int(p * 100))%). Until it's ready, only Apple's recogniser checks your answers."
        case .loading:
            return "Whisper is getting ready (the first time takes a few minutes; keep the app open). Until then, only Apple's recogniser checks your answers."
        case .failed(let why):
            return "Whisper didn't start (\(why)), so only Apple's recogniser checks your answers. Try again on Wi-Fi, or pick the compressed model in Settings."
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

    /// Set before a load and cleared after it: still set at launch means the
    /// app was killed while loading (a model too big for the phone), and
    /// loading it again by itself would kill the app on every launch.
    private var loadingVariant: String? {
        get { UserDefaults.standard.string(forKey: "whisperLoading") }
        set { UserDefaults.standard.set(newValue, forKey: "whisperLoading") }
    }

    /// At launch: load the model if it was downloaded before.
    func loadIfDownloaded() {
        guard state == .notDownloaded else { return }
        if loadingVariant == variant {
            loadingVariant = nil
            state = .failed("the app closed while loading it, probably too big for this phone")
            Log.write("whisper: \(variant) not loaded: the app closed while loading it last time", "speech")
            return
        }
        guard let folder = folder(of: variant) else {
            Log.write("whisper: \(variant) not on the phone (looked under \(base.path))", "speech")
            return
        }
        Task { await load(folder) }
    }

    /// Settings → Whisper model. The loaded model is released first: two
    /// large models at once would not fit in the phone's memory.
    func select(_ id: String) {
        guard id != variant else { return }
        switch state {
        case .downloading, .loading: return
        default: break
        }
        Log.write("whisper: model \(variant) -> \(id)", "speech")
        variant = id
        UserDefaults.standard.set(id, forKey: "whisperVariant")
        Task {
            await pipe?.unloadModels()
            pipe = nil
            state = .notDownloaded
            loadIfDownloaded()
        }
    }

    /// Download, or Try again after a failure: fetch the model (WhisperKit
    /// skips files already there), then load it. A model already on the
    /// phone that hasn't been tried yet is just loaded.
    func download() {
        switch state {
        case .downloading, .loading, .ready: return
        default: break
        }
        if state == .notDownloaded, let folder = folder(of: variant) {
            Task { await load(folder) }
            return
        }
        let variant = variant
        state = .downloading(0)
        Log.write("whisper: downloading \(variant)", "speech")
        Task {
            do {
                let folder = try await WhisperKit.download(variant: variant, downloadBase: base) { progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in
                        if case .downloading = WhisperEngine.shared.state {
                            WhisperEngine.shared.state = .downloading(fraction)
                        }
                    }
                }
                Log.write("whisper: downloaded to \(folder.lastPathComponent)", "speech")
                guard variant == self.variant else { return }    // switched model meanwhile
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
        loadingVariant = variant
        do {
            // The tokenizer is fetched on the first load; kept next to the model
            // so later loads work offline.
            let config = WhisperKitConfig(modelFolder: folder.path, tokenizerFolder: base,
                                          verbose: false, logLevel: .error,
                                          prewarm: true, load: true, download: false)
            pipe = try await WhisperKit(config)
            state = .ready
            Log.write("whisper: \(variant) ready in \(String(format: "%.0f", Date().timeIntervalSince(started))) s", "speech")
        } catch {
            pipe = nil
            state = .failed(error.localizedDescription)
            Log.write("whisper: \(variant) load failed: \(error)", "speech")
        }
        loadingVariant = nil
    }

    /// Models on the phone other than the chosen one, and their size, so
    /// Settings can offer to free the space.
    var otherModelsMegabytes: Int {
        Self.models.filter { $0.id != variant && folder(of: $0.id) != nil }.map(\.megabytes).reduce(0, +)
    }

    func deleteOtherModels() {
        for m in Self.models where m.id != variant {
            if let f = folder(of: m.id) {
                try? FileManager.default.removeItem(at: f)
                Log.write("whisper: deleted \(m.id)", "speech")
            }
        }
        objectWillChange.send()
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
