import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// An episode about to open in the player, and whether to pick up where it
/// stopped. Carries no saved position itself: the engine reads the latest one
/// from the store when it starts. A snapshot here went stale (reopening an
/// episode resumed from the launch before last), and a fresh id per launch
/// keeps SwiftUI from treating a reopened episode as the same sheet.
struct PlayerLaunch: Identifiable {
    let pack: Pack
    let resume: Bool
    let id = UUID()
}

struct HomeView: View {
    @EnvironmentObject private var store: PackStore
    @AppStorage("voiceMode") private var voiceMode = true
    // Off by default: in call mode the AirPods mic missed answers and presses
    // were unreliable. Kept as an experiment (voice-chat mode) until it works.
    @AppStorage("headsetMicExperimental") private var headsetMic = false
    @AppStorage("recognitionMode") private var recognitionMode = "whisper"
    @ObservedObject private var whisper = WhisperEngine.shared
    @AppStorage("onboarded") private var onboarded = false
    @State private var importing = false
    @State private var linking = false
    // The episode playing, kept here rather than in the player screen so it
    // keeps running when the player is swiped down; the mini-player at the
    // bottom brings it back. The X (player or mini-player) ends it.
    @State private var active: SessionEngine?
    @State private var showPlayer = false
    // The player zooms out of the mini-player and folds back into it, so the
    // bar stays in place under the player; the X keeps it until the player
    // has gone, then removes it.
    @Namespace private var playerZoom
    @State private var closing = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var resumeCandidate: Pack?
    @State private var pendingLaunch: PlayerLaunch?
    // An episode held back because Whisper can't run yet: the learner decides
    // whether to practise with Apple's recogniser alone.
    @State private var whisperGate: PlayerLaunch?
    @State private var share: ShareItem?
    @State private var showResults = false
    @State private var showFeedback = false
    @State private var showWhisperTest = false
    @State private var filter: EpisodeFilter = .all
    @AppStorage("episodeSort") private var sort: EpisodeSort = .newest
    @State private var query = ""
    @State private var flipped: Set<Int> = []    // lessons opened/closed against their default
    @State private var ghRepo = "Kana-v1/ro-learner-data"
    @State private var ghToken = ""
    @State private var ghMessage: String?
    @State private var connecting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if whisperMissing, let problem = whisper.problem {
                    WhisperCard(state: whisper.state, problem: problem) { whisper.download() }
                }
                NextStepCard(step: store.nextStep, linked: store.autoSync,
                             syncing: store.syncing, act: act)
                if let first = store.inProgress.first, !isContinueStep {
                    ContinueCard(pack: first.pack, progress: first.progress) { open(first.pack) }
                }
                episodes
                settings
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .refreshable { await store.sync() }
        .safeAreaInset(edge: .bottom) {
            if let e = active {
                MiniPlayer(engine: e, zoom: playerZoom, open: { showPlayer = true }, close: closePlayer)
            }
        }
        .onChange(of: scenePhase) { _, p in
            if p != .active { active?.persist("app in background") }
        }
        .task {
            if recognitionMode == "tuned" { recognitionMode = "whisper" }    // the old Apple custom model
            whisper.loadIfDownloaded()
            Log.write("iOS \(UIDevice.current.systemVersion); the player opens "
                      + (playerZooms ? "with the zoom" : "as a sheet"), "ui")
        }
        .shakeForLog()
        .background(Theme.bg.ignoresSafeArea())
        .foregroundStyle(Theme.text)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Log.write("import picked \(urls.count) file(s)", "ui")
                store.importPicked(urls)
            case .failure(let error):
                Log.write("import picker failed: \(error)", "ui")
            }
        }
        // Swiping it down only hides it: the episode carries on under the
        // mini-player.
        .playerCover(isPresented: $showPlayer, zoom: playerZoom, onDismiss: playerGone) {
            if let e = active {
                PlayerView(engine: e, store: store, onClose: closePlayer)
                    .environmentObject(store)
                    .presentationBackground(Theme.bg)
            }
        }
        .sheet(item: $resumeCandidate, onDismiss: {
            play(pendingLaunch)
            pendingLaunch = nil
        }) { pack in
            ResumeSheet(pack: pack, progress: store.progress[pack.header.slug],
                        onContinue: {
                            pendingLaunch = PlayerLaunch(pack: pack, resume: true)
                            resumeCandidate = nil
                        },
                        onStartOver: {
                            store.startOver(pack.header.slug)
                            pendingLaunch = PlayerLaunch(pack: pack, resume: false)
                            resumeCandidate = nil
                        })
                .presentationDetents([.height(440)])
                .presentationBackground(Theme.raised)
        }
        .sheet(item: $share) { item in
            ShareSheet(items: [item.url]) { done in
                if done { store.markSent(item.keys) }
                share = nil
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showResults) {
            ResultsView().environmentObject(store)
        }
        .sheet(isPresented: $showWhisperTest) {
            WhisperTestView(episodeOpen: active != nil).environmentObject(store)
        }
        .sheet(isPresented: $showFeedback) {
            FeedbackSheet(about: nil, kinds: FeedbackSheet.homeKinds) { kind, text in
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
                store.addFeedback(FeedbackNote(id: "fb_\(Int(Date().timeIntervalSince1970))", created: Date(),
                                               kind: kind, text: text, app: version))
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(Theme.raised)
        }
        .fullScreenCover(isPresented: Binding(get: { !onboarded }, set: { onboarded = !$0 })) {
            OnboardingView { onboarded = true }.environmentObject(store)
        }
        .alert(whisperGateTitle, isPresented: Binding(
            get: { whisperGate != nil },
            set: { if !$0 { whisperGate = nil } }
        )) {
            switch whisper.state {
            case .notDownloaded, .failed:
                Button(whisper.state == .notDownloaded ? "Download Whisper" : "Try again") { whisper.download() }
                Button("Practise with Apple only") { start(whisperGate) }
                Button("Cancel", role: .cancel) {}
            default:
                Button("Start anyway") { start(whisperGate) }
                Button("Wait", role: .cancel) {}
            }
        } message: {
            Text(whisper.problem ?? "")
        }
        .alert("Import problem", isPresented: Binding(
            get: { store.lastError != nil },
            set: { if !$0 { store.lastError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(store.lastError ?? "")
        }
    }

    private var isContinueStep: Bool {
        if case .continueEpisode = store.nextStep { return true }
        return false
    }

    private var header: some View {
        HStack {
            Text("Vorbește").font(Theme.display(32))
            Spacer()
            CircleIconButton(symbol: "exclamationmark.bubble", label: "Feedback for Claude") { showFeedback = true }
            CircleIconButton(symbol: "chart.bar", label: "Results") { showResults = true }
        }
    }

    // MARK: episodes — grouped, filtered, searchable, for a course of ~200 parts

    private var visiblePacks: [Pack] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = store.packs.filter { pack in
            (filter.state.map { store.state(of: pack) == $0 } ?? true)
                && (q.isEmpty || pack.header.title.lowercased().contains(q)
                    || pack.header.slug.lowercased().contains(q))
        }
        switch sort {
        case .course:
            return list
        case .newest:
            return list.reversed()
        case .recent:
            return list.sorted { (store.lastPlayed($0) ?? .distantPast) > (store.lastPlayed($1) ?? .distantPast) }
        case .weakest:
            // practised episodes, lowest score first; never-played ones after
            return list.sorted { (store.lastScore($0) ?? 2) < (store.lastScore($1) ?? 2) }
        }
    }

    private var episodes: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Episodes").font(.system(size: 17, weight: .semibold))
                Text("\(store.packs.count)").font(.system(size: 15)).foregroundStyle(Theme.muted)
                Spacer()
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(EpisodeSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 36).overlay(Circle().stroke(Theme.line))
                }
                .foregroundStyle(Theme.text)
                .accessibilityLabel("Sort episodes")
                Button { importing = true } label: {
                    Label("Import", systemImage: "plus").font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 12).frame(height: 36)
                        .overlay(Capsule().stroke(Theme.line))
                }
                .foregroundStyle(Theme.text)
            }
            if store.packs.count > 6 {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                    TextField("Search episodes", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(Theme.muted)
                            .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 12).frame(height: 40)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
            }
            if !store.packs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(EpisodeFilter.allCases) { f in
                            let count = f.state.map { st in store.packs.filter { store.state(of: $0) == st }.count }
                                ?? store.packs.count
                            Button { filter = f } label: {
                                Text("\(f.rawValue) \(count)")
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 12).frame(height: 32)
                                    .foregroundStyle(filter == f ? Theme.onAccent : Theme.text2)
                                    .background(filter == f ? Theme.accent : Theme.surface, in: Capsule())
                                    .overlay(Capsule().stroke(filter == f ? Color.clear : Theme.line))
                            }
                        }
                    }
                }
            }
            if store.packs.isEmpty {
                Text("No episodes yet.").foregroundStyle(Theme.muted)
            } else if visiblePacks.isEmpty {
                Text("Nothing matches.").foregroundStyle(Theme.muted)
            } else if sort == .course || sort == .newest {
                ForEach(lessons, id: \.self) { lesson in
                    lessonGroup(lesson)
                }
            } else {
                episodeList(visiblePacks)
            }
        }
    }

    private var lessons: [Int] {
        let all = Array(Set(visiblePacks.map(\.header.lesson))).sorted()
        return sort == .newest ? all.reversed() : all
    }

    /// The lesson being worked through: the one played most recently, or,
    /// before anything has been played, the one with the next new episode.
    private var currentLesson: Int? {
        let played = store.packs.compactMap { p in store.lastPlayed(p).map { (lesson: p.header.lesson, at: $0) } }
        if let recent = played.max(by: { $0.at < $1.at }) { return recent.lesson }
        return store.packs.first(where: store.isNew)?.header.lesson
    }

    /// Only the current lesson is open, the rest folded, unless the user
    /// opened or closed one; while filtering or searching everything is open.
    private func isOpen(_ lesson: Int) -> Bool {
        if filter != .all || !query.isEmpty { return true }
        return (lesson == currentLesson) != flipped.contains(lesson)
    }

    private func lessonGroup(_ lesson: Int) -> some View {
        let parts = visiblePacks.filter { $0.header.lesson == lesson }
        let all = store.packs.filter { $0.header.lesson == lesson }
        let done = all.filter { store.state(of: $0) == .done }.count
        let open = isOpen(lesson)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if flipped.contains(lesson) { flipped.remove(lesson) } else { flipped.insert(lesson) }
            } label: {
                HStack {
                    Text(lesson == 0 ? "Other" : "Lesson \(lesson)").font(.system(size: 15, weight: .semibold))
                    Text("\(done)/\(all.count) done").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.text)
            .accessibilityLabel("Lesson \(lesson), \(done) of \(all.count) done, \(open ? "open" : "closed")")
            if open { episodeList(parts) }
        }
    }

    private func episodeList(_ packs: [Pack]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(packs.enumerated()), id: \.element.id) { k, pack in
                EpisodeRow(pack: pack, subtitle: store.subtitle(for: pack), state: store.state(of: pack)) {
                    open(pack)
                }
                .overlay(alignment: .top) {
                    if k > 0 { Rectangle().fill(Color(hex: 0x232934)).frame(height: 1) }
                }
                .contextMenu {
                    Button(role: .destructive) { store.delete(pack) } label: {
                        Label("Remove episode", systemImage: "trash")
                    }
                }
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line))
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.system(size: 17, weight: .semibold)).padding(.top, 8)
            CardBox {
                gitHubSettings
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("iCloud folder").font(.system(size: 15, weight: .semibold))
                            Text(driveStatus).font(.system(size: 13)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        // GitHub, when connected, is what syncs; iCloud is idle then
                        if store.syncing && !store.githubConfigured { ProgressView().tint(Theme.accent) }
                    }
                    if store.linkedFolder == nil {
                        Button("Link iCloud Drive folder") {
                            Log.write("tapped Link Drive folder", "ui")
                            linking = true
                        }
                        .buttonStyle(OutlineButtonStyle())
                    } else {
                        HStack(spacing: 10) {
                            Button("Sync now") {
                                Log.write("tapped Sync now", "ui")
                                Task { await store.sync() }
                            }
                            .buttonStyle(OutlineButtonStyle())
                            Button("Unlink") { store.unlinkFolder() }.buttonStyle(OutlineButtonStyle())
                        }
                    }
                    Text(store.githubConfigured
                         ? "Not used while GitHub sync is on."
                         : "A folder in iCloud Drive. Slower than GitHub: iCloud uploads and downloads when it chooses to.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Divider().overlay(Theme.line)
                Toggle("Listen to my answers", isOn: $voiceMode).tint(Theme.accent)
                HStack {
                    Text("Recognition")
                    Spacer()
                    Picker("Recognition", selection: $recognitionMode) {
                        Text("Whisper on the phone").tag("whisper")
                        Text("Apple's servers").tag("server")
                        Text("Apple, on the phone").tag("phone")
                    }
                    .tint(Theme.accent)
                }
                Text(recognitionNote)
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                if recognitionMode == "whisper" {
                    HStack {
                        Text("Whisper model")
                        Spacer()
                        Picker("Whisper model", selection: Binding(get: { whisper.variant },
                                                                   set: { whisper.select($0) })) {
                            ForEach(WhisperEngine.models) { m in Text(m.label).tag(m.id) }
                        }
                        .tint(Theme.accent)
                        .disabled(WhisperTest.shared.isRunning)
                    }
                    switch whisper.state {
                    case .notDownloaded, .failed:
                        Button(whisper.state == .notDownloaded
                               ? "Download Whisper (\(whisper.model.megabytes) MB, use Wi-Fi)" : "Try again") {
                            whisper.download()
                        }
                        .buttonStyle(OutlineButtonStyle())
                    case .downloading(let p):
                        ProgressView(value: p).tint(Theme.accent)
                    case .loading:
                        HStack(spacing: 8) {
                            ProgressView().tint(Theme.accent)
                            Text("Preparing Whisper — the first time takes a few minutes. Keep the app open.")
                                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        }
                    case .ready:
                        EmptyView()
                    }
                    Button("Test Whisper on my recordings") { showWhisperTest = true }
                        .buttonStyle(OutlineButtonStyle())
                    let others = whisper.otherModelsMegabytes
                    if others > 0 {
                        Button("Delete the other Whisper models (\(others) MB)") { whisper.deleteOtherModels() }
                            .buttonStyle(OutlineButtonStyle())
                            .disabled(WhisperTest.shared.isRunning)
                    }
                }
                Toggle("Headphone microphone (experimental)", isOn: $headsetMic).tint(Theme.accent)
                Text("With listening off, episodes play straight through and you mark misses yourself. The headphone microphone runs the app like a phone call: call-quality sound, noise suppression, and AirPods presses as pause/resume. Still being tested; off, the phone's microphone listens and playback stays full quality.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
        .linkFolderPicker(isPresented: $linking, store: store)
    }

    private var recognitionNote: String {
        switch recognitionMode {
        case "server":
            return "Your answers go to Apple to be recognised. A general model: short single words are often missed. Needs a connection."
        case "phone":
            return "Recognised on the phone by a general model, no connection needed."
        default:
            return "OpenAI's Whisper on the phone and Apple's recogniser both listen; an answer counts as well as the better of the two heard it. They miss different things, so together they miss less. Whisper: \(whisper.statusText)."
        }
    }

    private var gitHubSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("GitHub sync").font(.system(size: 15, weight: .semibold))
                    Text(gitHubStatus).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if store.syncing || connecting { ProgressView().tint(Theme.accent) }
            }
            if store.githubConfigured {
                HStack(spacing: 10) {
                    Button("Sync now") {
                        Log.write("tapped Sync now", "ui")
                        Task { await store.sync() }
                    }
                    .buttonStyle(OutlineButtonStyle())
                    Button("Disconnect") { store.disconnectGitHub() }.buttonStyle(OutlineButtonStyle())
                }
            } else {
                TextField("owner/repo", text: $ghRepo)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 12).frame(height: 40)
                    .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10))
                SecureField("Access token", text: $ghToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 12).frame(height: 40)
                    .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10))
                Button("Connect") {
                    connecting = true
                    ghMessage = nil
                    Task {
                        ghMessage = await store.connectGitHub(repo: ghRepo, token: ghToken)
                        if ghMessage == nil { ghToken = "" }
                        connecting = false
                    }
                }
                .buttonStyle(OutlineButtonStyle())
                .disabled(connecting || ghToken.isEmpty)
                if let ghMessage {
                    Text(ghMessage).font(.system(size: 12)).foregroundStyle(Theme.notQuite)
                }
            }
            Text("A private GitHub repository: new episodes come in from it and your results go straight to it for Claude, each time the app opens or an episode ends. The token is kept in the iPhone's Keychain.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }

    private var gitHubStatus: String {
        guard let repo = store.githubRepo, store.githubConfigured else { return "Not connected" }
        if let p = store.syncProblem { return "\(repo) · \(p)" }
        if let t = store.lastSync { return "\(repo) · synced \(t.formatted(date: .omitted, time: .shortened))" }
        return repo
    }

    private var driveStatus: String {
        guard let name = store.linkedFolder else { return "Not linked" }
        if let p = store.syncProblem { return "\(name) · \(p)" }
        if let t = store.lastSync { return "\(name) · synced \(t.formatted(date: .omitted, time: .shortened))" }
        return name
    }

    private func act(_ step: NextStep) {
        switch step {
        case .importEpisodes, .allDone:
            if store.autoSync { Task { await store.sync() } } else { importing = true }
        case .upload:
            if store.autoSync { Task { await store.sync() } } else { share = store.exportUnsent() }
        case .askClaude:
            store.markAnalysed(store.awaiting.map(\.key))
        case .continueEpisode(let pack, _), .practise(let pack):
            open(pack)
        }
    }

    private func open(_ pack: Pack) {
        // The episode already playing (minimised): just bring it back.
        if let e = active, e.pack.id == pack.id {
            showPlayer = true
            return
        }
        if store.progress[pack.header.slug] != nil {
            resumeCandidate = pack
        } else {
            play(PlayerLaunch(pack: pack, resume: false))
        }
    }

    /// Whisper is the chosen recogniser for listened answers but can't run.
    private var whisperMissing: Bool {
        voiceMode && recognitionMode == "whisper" && !whisper.isReady
    }

    private var whisperGateTitle: String {
        switch whisper.state {
        case .downloading, .loading: return "Whisper isn't ready yet"
        default: return "Whisper is off"
        }
    }

    /// Start an episode in the player, after asking first if Whisper can't
    /// listen: without it the answers are graded by Apple's recogniser alone,
    /// which once went on for a week unnoticed (12E–13B).
    private func play(_ launch: PlayerLaunch?) {
        guard let launch else { return }
        if whisperMissing {
            whisperGate = launch
            return
        }
        start(launch)
    }

    /// One episode plays at a time.
    private func start(_ launch: PlayerLaunch?) {
        guard let launch else { return }
        Log.write("start \(launch.pack.header.slug) with \(whisperMissing ? "Apple only: whisper \(whisper.statusText)" : "whisper ready")", "speech")
        WhisperTest.shared.stop()        // the episode needs Whisper to itself
        active?.close()
        active = SessionEngine(pack: launch.pack, store: store, voiceMode: voiceMode,
                               headsetMic: headsetMic, resume: launch.resume)
        // One turn later, so the mini-player is on screen for the player to
        // zoom out of; in the same update there is nothing to zoom from.
        DispatchQueue.main.async { showPlayer = true }
    }

    private func closePlayer() {
        active?.close()
        if showPlayer {
            closing = true
            showPlayer = false        // playerGone() clears it once the player has folded away
        } else {
            active = nil
        }
    }

    private func playerGone() {
        if closing {
            closing = false
            active = nil
        }
    }
}

// MARK: - pieces

struct NextStepCard: View {
    let step: NextStep
    let linked: Bool
    let syncing: Bool
    let act: (NextStep) -> Void

    private let stages = ["Import", "Practise", "Upload", "Ask Claude"]

    var body: some View {
        CardBox {
            HStack {
                SectionLabel(text: "NEXT STEP", color: Theme.accent)
                Spacer()
                Text("\(step.stage + 1) of 4").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { k in
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(k <= step.stage ? Theme.accent : Theme.line).frame(height: 4)
                        Text(stages[k]).font(.system(size: 11, weight: k == step.stage ? .semibold : .regular))
                            .foregroundStyle(k == step.stage ? Theme.text : Theme.muted)
                    }
                }
            }
            Text(title).font(.system(size: 20, weight: .semibold))
            Text(detail).font(.system(size: 15)).foregroundStyle(Theme.text2)
                .fixedSize(horizontal: false, vertical: true)
            if case .askClaude = step {
                PhraseBox()
                Button("I've asked Claude") { act(step) }.buttonStyle(OutlineButtonStyle())
            } else {
                Button { act(step) } label: {
                    HStack(spacing: 8) {
                        if syncing && syncs { ProgressView().tint(Theme.onAccent) } else { Image(systemName: symbol) }
                        Text(buttonTitle)
                    }
                }
                .buttonStyle(AccentButtonStyle())
                .disabled(syncing && syncs)
            }
        }
    }

    /// Only these buttons run a sync; Continue or Start must not wait for the
    /// background check the app does on opening.
    private var syncs: Bool {
        guard linked else { return false }
        switch step {
        case .importEpisodes, .allDone, .upload: return true
        default: return false
        }
    }

    private var title: String {
        switch step {
        case .importEpisodes: return "Import your episodes"
        case .continueEpisode(let p, _): return "Continue \(p.header.title)"
        case .practise(let p): return "Practise \(p.header.title)"
        case .upload(let n): return n == 1 ? "Upload your results" : "Upload \(n) sessions of results"
        case .askClaude: return "Ask Claude to read your results"
        case .allDone: return "Every episode practised"
        }
    }

    private var detail: String {
        switch step {
        case .importEpisodes:
            return linked ? "New episodes arrive in your sync folder by themselves. Pull down or tap below to check now."
                          : "Import .rolesson files — or link an iCloud Drive folder in Settings and they arrive by themselves."
        case .continueEpisode(let p, let progress):
            let done = progress.record.mainItems.count
            return "\(p.header.slug) · drill \(min(done + 1, p.header.drills.count)) of \(p.header.drills.count) · stopped at \(timeString(progress.position))"
        case .practise(let p):
            return "\(p.header.slug) · \(p.header.drills.count) drills · \(Int((p.header.duration / 60).rounded())) min"
        case .upload:
            return linked ? "They go into your sync folder for Claude. Then ask Claude to read them; your next episodes will focus on what you missed."
                          : "Share them to where Claude can read them — or link an iCloud Drive folder in Settings and this happens by itself."
        case .askClaude:
            return "Your results are synced. In Claude, say:"
        case .allDone:
            return "Ask Claude for the next episodes, then import them."
        }
    }

    private var buttonTitle: String {
        switch step {
        case .importEpisodes, .allDone: return linked ? "Check for new episodes" : "Import files"
        case .continueEpisode: return "Continue"
        case .practise: return "Start"
        case .upload: return linked ? "Sync now" : "Share results"
        case .askClaude: return ""
        }
    }

    private var symbol: String {
        switch step {
        case .importEpisodes, .allDone: return "square.and.arrow.down"
        case .continueEpisode, .practise: return "play.fill"
        case .upload: return "arrow.up.doc"
        case .askClaude: return "text.bubble"
        }
    }
}

/// On the home screen while Whisper is the chosen recogniser but can't run:
/// says so, and offers the one thing that fixes it.
struct WhisperCard: View {
    let state: WhisperEngine.State
    let problem: String
    let fix: () -> Void

    var body: some View {
        CardBox(stroke: Theme.notQuite) {
            SectionLabel(text: title, color: Theme.notQuite)
            Text(problem).font(.system(size: 15)).foregroundStyle(Theme.text2)
            switch state {
            case .notDownloaded:
                Button("Download Whisper", action: fix).buttonStyle(AccentButtonStyle())
            case .failed:
                Button("Try again", action: fix).buttonStyle(AccentButtonStyle())
            case .downloading(let p):
                ProgressView(value: p).tint(Theme.accent)
            case .loading:
                ProgressView().tint(Theme.accent)
            case .ready:
                EmptyView()
            }
        }
    }

    private var title: String {
        switch state {
        case .downloading, .loading: return "WHISPER ISN'T READY YET"
        default: return "WHISPER IS OFF"
        }
    }
}

struct ContinueCard: View {
    let pack: Pack
    let progress: SavedProgress
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "CONTINUE")
                Text(pack.header.title).font(.system(size: 18, weight: .semibold))
                Text("\(pack.header.slug) · drill \(min(progress.record.mainItems.count + 1, pack.header.drills.count)) of \(pack.header.drills.count) · \(timeString(progress.position))")
                    .font(.system(size: 13)).foregroundStyle(Theme.text2)
                ProgressView(value: min(progress.position / max(pack.header.duration, 1), 1))
                    .tint(Theme.accent)
            }
            Button(action: action) {
                Image(systemName: "play.fill").font(.system(size: 22))
                    .frame(width: 56, height: 56)
                    .background(Theme.accent, in: Circle())
                    .foregroundStyle(Theme.onAccent)
            }
            .accessibilityLabel("Continue \(pack.header.title)")
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line))
    }
}

struct EpisodeRow: View {
    let pack: Pack
    let subtitle: String
    let state: PackStore.EpisodeState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(pack.header.slug.uppercased())
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text2)
                    .frame(width: 46, height: 26)
                    .background(Color(hex: 0x1F2530), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.header.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                switch state {
                case .new:
                    Pill(text: "New", foreground: Theme.onAccent, background: Theme.accent)
                case .inProgress:
                    Image(systemName: "play.circle").font(.system(size: 18)).foregroundStyle(Theme.accent)
                case .done:
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.right)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(state.rawValue)
    }
}

enum EpisodeFilter: String, CaseIterable, Identifiable {
    case all = "All", new = "New", inProgress = "In progress", done = "Done"
    var id: String { rawValue }
    var state: PackStore.EpisodeState? {
        switch self {
        case .all: return nil
        case .new: return .new
        case .inProgress: return .inProgress
        case .done: return .done
        }
    }
}

enum EpisodeSort: String, CaseIterable, Identifiable {
    case newest = "Newest first", course = "Course order", recent = "Recently played", weakest = "Lowest score"
    var id: String { rawValue }
}

struct ResumeSheet: View {
    let pack: Pack
    let progress: SavedProgress?
    let onContinue: () -> Void
    let onStartOver: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "PICK UP WHERE YOU LEFT OFF", color: Theme.accent)
                Text(pack.header.title).font(Theme.display(28))
                if let p = progress {
                    Text("\(pack.header.slug) · stopped \(p.savedAt.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 15)).foregroundStyle(Theme.text2)
                }
            }
            if let p = progress {
                HStack(spacing: 10) {
                    stat("\(min(p.record.mainItems.count + 1, pack.header.drills.count)) / \(pack.header.drills.count)", "drill")
                    stat(timeString(p.position), "of \(timeString(pack.header.duration))")
                    stat("\(p.record.rightFirstTime)", "right so far")
                }
            }
            Button { onContinue() } label: {
                Label("Continue at drill \(min((progress?.record.mainItems.count ?? 0) + 1, pack.header.drills.count))",
                      systemImage: "play.fill")
            }
            .buttonStyle(AccentButtonStyle())
            Button("Start over", action: onStartOver).buttonStyle(OutlineButtonStyle())
            Text("Answers you have given so far are kept either way.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity)
        }
        .padding(24)
        .foregroundStyle(Theme.text)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 20, weight: .semibold))
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.text2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// The bar at the bottom while an episode plays with the player swiped away:
/// what's playing, where, pause/resume, and the X that ends it. Tap to reopen.
struct MiniPlayer: View {
    @ObservedObject var engine: SessionEngine
    let zoom: Namespace.ID
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.accent).frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(engine.pack.header.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the player")
            if engine.phase != .finished {
                Button { engine.togglePause() } label: {
                    Image(systemName: engine.phase == .paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 18, weight: .semibold)).frame(width: 40, height: 40)
                }
                .accessibilityLabel(engine.phase == .paused ? "Resume" : "Pause")
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 40)
            }
            .accessibilityLabel("Close the episode")
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 14)
        .frame(height: 62)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line))
        .playerZoomSource(zoom)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var icon: String {
        switch engine.phase {
        case .listening, .secondTry: return "mic.fill"
        case .paused: return "pause.circle"
        case .finished: return "checkmark.circle"
        default: return "waveform"
        }
    }

    private var subtitle: String {
        if engine.phase == .finished { return "Finished — tap for your results" }
        let paused = engine.phase == .paused ? " · paused" : ""
        return "\(engine.pack.header.slug.uppercased()) · drill \(engine.drillLabel)\(paused)"
    }
}

// MARK: - the player opening out of the mini-player

// From the feedback: swiped down, the player sheet slid all the way off the
// screen and only then did the mini-player appear. From iOS 18 the player is
// full screen with the zoom transition instead: it grows out of the mini-player,
// and swiped down it shrinks under the finger back into it. iOS 17 has no zoom,
// and a full-screen player can't be swiped away there, so it keeps the sheet.
private let playerZoomID = "player"

var playerZooms: Bool {
    if #available(iOS 18.0, *) { return true }
    return false
}

extension View {
    /// Marks the mini-player as where the player zooms from and folds back to.
    @ViewBuilder
    func playerZoomSource(_ namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: playerZoomID, in: namespace) { source in
                source.clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        } else {
            self
        }
    }

    /// Presents the player: zooming full screen from iOS 18, a sheet before.
    @ViewBuilder
    func playerCover<Player: View>(isPresented: Binding<Bool>, zoom namespace: Namespace.ID,
                                   onDismiss: @escaping () -> Void,
                                   @ViewBuilder player: @escaping () -> Player) -> some View {
        if #available(iOS 18.0, *) {
            fullScreenCover(isPresented: isPresented, onDismiss: onDismiss) {
                player()
                    // a full-screen cover has no grabber of its own; this one
                    // says it can be swiped down, as the sheet's did
                    .overlay(alignment: .top) {
                        Capsule().fill(Theme.lineStrong).frame(width: 36, height: 5)
                            .padding(.top, 4)
                            .allowsHitTesting(false)
                    }
                    .navigationTransition(.zoom(sourceID: playerZoomID, in: namespace))
            }
        } else {
            sheet(isPresented: isPresented, onDismiss: onDismiss) {
                player().presentationDragIndicator(.visible)
            }
        }
    }
}
