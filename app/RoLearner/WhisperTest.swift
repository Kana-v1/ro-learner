import AVFoundation
import SwiftUI
import UIKit

/// Settings → Test Whisper on my recordings: the chosen Whisper model hears
/// the answers recorded on the phone again, through the same code and prompt
/// as an episode, and the app's grader marks them. Run once per model on the
/// same recordings to compare models on this phone (on 12B–12D the 626 MB
/// model got 33 of 160 right where the full model on a PC got 71).
///
/// Gentle on the phone: one answer at a time with a rest between, paused
/// while the phone is hot or the app is in the background, never during an
/// episode. Each answer and the summary go to the log, which syncs.
@MainActor
final class WhisperTest: ObservableObject {
    static let shared = WhisperTest()
    /// The newest voiced answers; the same set for every model as long as no
    /// new session is recorded in between.
    static let limit = 150

    struct Clip {
        let session: String
        let file: URL
        let drill: Drill
        let heardBefore: String?      // what Whisper heard in the session, if it ran
    }

    struct Summary: Codable {
        let variant: String
        let date: Date
        let total: Int
        var right = 0
        var almost = 0
        var notQuite = 0
        var nothing = 0
        var seconds = 0.0             // transcribing only
        var done: Int { right + almost + notQuite + nothing }
    }

    enum Phase: Equatable {
        case idle
        case running
        case paused(String)          // why: too hot, app in the background
        case finished
        case stopped
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var current: Summary?
    @Published private(set) var secondsLeft: Double?
    @Published private(set) var past: [String: Summary] =
        (UserDefaults.standard.data(forKey: "whisperTests")
            .flatMap { try? JSONDecoder().decode([String: Summary].self, from: $0) }) ?? [:]
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .running, .paused: return true
        default: return false
        }
    }

    /// The recorded answers to test: newest first, voiced, with their drill
    /// (accepted phrasings included) from the episode when it's still here.
    static func clips(store: PackStore) -> [Clip] {
        var out: [Clip] = []
        for s in store.sessions where s.mode == "voice" {
            let drills = store.packs.first { $0.header.slug == s.episode }?.header.drills ?? []
            for item in s.items {
                let drill = drills.first { $0.id == item.seg }
                    ?? Drill(id: item.seg, cue: item.cue, expected: item.expected, promptStart: 0, promptEnd: 0,
                             answerStart: 0, answerEnd: 0, thinkSeconds: 0, chapter: nil)
                for a in item.attempts where a.voiced != false {
                    guard let name = a.audio else { continue }
                    let url = Recording.url(session: s.key, file: name)
                    guard FileManager.default.fileExists(atPath: url.path) else { continue }
                    let before = a.engine == "whisper" ? a.heard
                        : (a.other?.engine == "whisper" ? a.other?.heard : nil)
                    out.append(Clip(session: s.key, file: url, drill: drill, heardBefore: before))
                    if out.count >= limit { return out }
                }
            }
        }
        return out
    }

    func start(store: PackStore) {
        guard !isRunning, WhisperEngine.shared.isReady else { return }
        let clips = Self.clips(store: store)
        guard !clips.isEmpty else { return }
        let variant = WhisperEngine.shared.variant
        current = Summary(variant: variant, date: Date(), total: clips.count)
        secondsLeft = nil
        phase = .running
        UIApplication.shared.isIdleTimerDisabled = true      // a locked phone would suspend the test
        Log.write("test: \(variant) on \(clips.count) recordings", "bench")
        task = Task { await run(clips, variant: variant) }
    }

    func stop() {
        task?.cancel()
    }

    private func run(_ clips: [Clip], variant: String) async {
        var spent: [Double] = []         // per answer, rest included
        for (k, clip) in clips.enumerated() {
            await waitUntilFit()
            if Task.isCancelled { break }
            let began = CFAbsoluteTimeGetCurrent()
            let url = clip.file
            let audio = await Task.detached(priority: .utility) { Self.samples(url) }.value
            let prompt = ([clip.drill.expected] + clip.drill.accept).joined(separator: " ")
            let t0 = CFAbsoluteTimeGetCurrent()
            let heard = audio.isEmpty ? nil : await WhisperEngine.shared.transcribe(audio, prompt: prompt)
            let took = CFAbsoluteTimeGetCurrent() - t0
            let verdict = Grader.judge(clip.drill, heard: heard).verdict
            if Task.isCancelled { break }
            guard var sum = current else { break }
            switch verdict {
            case .correct: sum.right += 1
            case .close: sum.almost += 1
            case .missed: sum.notQuite += 1
            default: sum.nothing += 1
            }
            sum.seconds += took
            current = sum
            Log.write("test \(variant) \(k + 1)/\(clips.count) \(clip.session)/\(clip.file.lastPathComponent): "
                      + "\"\(heard ?? "")\" for \"\(clip.drill.expected)\" -> \(verdict.rawValue) "
                      + "(\(String(format: "%.1f", took)) s; in the session: \(clip.heardBefore.map { "\"\($0)\"" } ?? "-"))",
                      "bench")
            // A rest after each answer, longer in Low Power Mode, so the
            // Neural Engine never runs flat out for minutes on end.
            let rest = ProcessInfo.processInfo.isLowPowerModeEnabled ? 1.5 : 0.5
            try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000))
            spent.append(CFAbsoluteTimeGetCurrent() - began)
            let recent = spent.suffix(10)
            secondsLeft = recent.reduce(0, +) / Double(recent.count) * Double(clips.count - k - 1)
        }
        finish(variant: variant)
    }

    /// Holds the test while the phone is hot or the app isn't on screen.
    private func waitUntilFit() async {
        while !Task.isCancelled {
            let heat = ProcessInfo.processInfo.thermalState
            if heat == .serious || heat == .critical {
                if phase != .paused("hot") { Log.write("test: paused, phone hot", "bench") }
                phase = .paused("hot")
            } else if UIApplication.shared.applicationState != .active {
                phase = .paused("background")
            } else {
                phase = .running
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }

    private func finish(variant: String) {
        UIApplication.shared.isIdleTimerDisabled = false
        secondsLeft = nil
        guard let sum = current else { phase = .idle; return }
        let complete = sum.done == sum.total
        phase = complete ? .finished : .stopped
        let avg = sum.done > 0 ? sum.seconds / Double(sum.done) : 0
        Log.write("test \(complete ? "done" : "stopped"): \(variant) right \(sum.right), almost \(sum.almost), "
                  + "not quite \(sum.notQuite), nothing \(sum.nothing) of \(sum.done)/\(sum.total); "
                  + "\(String(format: "%.1f", avg)) s per answer", "bench")
        if complete {
            past[variant] = sum
            if let d = try? JSONEncoder().encode(past) { UserDefaults.standard.set(d, forKey: "whisperTests") }
        }
    }

    /// A recording as 16 kHz mono samples (how Recording.write saved it).
    nonisolated static func samples(_ url: URL) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                         channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil
        else { return [] }
        if file.processingFormat == target, let ch = buffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)))
        }
        // Anything else: convert, in case a recording was saved another way.
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(
                  Double(buffer.frameLength) * 16_000 / file.processingFormat.sampleRate) + 1024)
        else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let ch = out.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
    }
}

/// The test's screen: which model, progress with time left, and each model's
/// last complete result side by side.
struct WhisperTestView: View {
    @EnvironmentObject private var store: PackStore
    @ObservedObject private var test = WhisperTest.shared
    @ObservedObject private var whisper = WhisperEngine.shared
    let episodeOpen: Bool
    @State private var appleSpeech: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Test Whisper").font(.system(size: 24, weight: .semibold))
                CardBox {
                    SectionLabel(text: "APPLE'S NEW RECOGNISERS")
                    Text(appleSpeech ?? "Checking…").font(.system(size: 14))
                }
                Text("Whisper hears your recorded answers again and the app marks them, as in an episode. Run it once per model, on Wi-Fi or not: it doesn't use the network. One answer at a time with a rest between; it pauses if the phone gets hot or you leave the app.")
                    .font(.system(size: 14)).foregroundStyle(Theme.text2)
                Text("Model: \(whisper.model.label) · \(whisper.statusText)")
                    .font(.system(size: 14, weight: .medium))
                progress
                results
            }
            .padding(20)
        }
        .background(Theme.raised.ignoresSafeArea())
        .foregroundStyle(Theme.text)
        .task { appleSpeech = await NewAppleSpeech.check() }
    }

    @ViewBuilder private var progress: some View {
        if let sum = test.current, test.phase != .idle {
            CardBox {
                let fraction = Double(sum.done) / Double(max(sum.total, 1))
                HStack {
                    Text("\(Int(fraction * 100))%").font(.system(size: 28, weight: .semibold))
                    Spacer()
                    Text("\(sum.done) of \(sum.total)").foregroundStyle(Theme.text2)
                }
                ProgressView(value: fraction).tint(Theme.accent)
                Text(statusLine).font(.system(size: 14)).foregroundStyle(Theme.text2)
                if test.isRunning {
                    Button("Stop") { test.stop() }.buttonStyle(OutlineButtonStyle())
                }
            }
        }
        if !test.isRunning {
            let count = WhisperTest.clips(store: store).count
            Button(count == 0 ? "No recordings on the phone yet" : "Test on \(count) recordings") {
                test.start(store: store)
            }
            .buttonStyle(AccentButtonStyle())
            .disabled(count == 0 || !whisper.isReady || episodeOpen)
            if episodeOpen {
                Text("Close the episode first: the test and an episode can't share Whisper.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else if !whisper.isReady {
                Text("The chosen model isn't ready: download or load it in Settings first.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
    }

    private var statusLine: String {
        switch test.phase {
        case .paused("hot"): return "Paused: the phone is hot. It carries on when it cools down."
        case .paused: return "Paused while the app is in the background."
        case .finished: return "Done."
        case .stopped: return "Stopped. A stopped test isn't kept for comparison."
        default:
            guard let left = test.secondsLeft else { return "Working out the time left…" }
            let minutes = Int((left / 60).rounded(.up))
            return left < 60 ? "Less than a minute left" : "About \(minutes) min left"
        }
    }

    @ViewBuilder private var results: some View {
        let done = WhisperEngine.models.compactMap { m in test.past[m.id].map { (m, $0) } }
        if !done.isEmpty {
            SectionLabel(text: "LAST COMPLETE TEST PER MODEL")
            ForEach(done.indices, id: \.self) { i in
                let m = done[i].0
                let s = done[i].1
                CardBox {
                    Text(m.label).font(.system(size: 15, weight: .semibold))
                    Text("Right \(s.right) of \(s.total) (\(Int(Double(s.right) / Double(max(s.total, 1)) * 100))%) · almost \(s.almost) · not quite \(s.notQuite) · nothing \(s.nothing)")
                        .font(.system(size: 14))
                    Text("\(String(format: "%.1f", s.seconds / Double(max(s.done, 1)))) s per answer · \(s.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
        }
    }
}
