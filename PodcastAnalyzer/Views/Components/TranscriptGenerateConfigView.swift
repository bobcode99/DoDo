import SwiftData
import SwiftUI

/// Idle-state config UI: engine cards, language + options, recognition terms and
/// the primary generate/download action. Derived engine/language logic lives on
/// TranscriptCoordinator so this and TranscriptGeneratingView share one source.
struct TranscriptGenerateConfigView: View {
    @Bindable var viewModel: EpisodeDetailViewModel

    @Environment(\.modelContext) private var modelContext
    @State private var contextPodcast: PodcastInfoModel?
    @State private var showContextEditor = false

    private var effectiveEngine: TranscriptEngine { viewModel.transcript.effectiveEngine }

    /// Whether the current engine + audio state can generate without downloading first.
    private var canGenerate: Bool {
        viewModel.hasLocalAudio || effectiveEngine == .yapServer
    }

    var body: some View {
        VStack(spacing: 16) {
            header

            Divider()

            // Once Download & Transcribe is queued the engine is chosen;
            // only the progress card is left to show.
            if !viewModel.isWaitingToTranscribe {
                engineSelector
            }

            // Generation options are only meaningful once audio is available
            // (or when streaming via Yap). When a download is required first,
            // keep the engine cards — so the user can switch to Yap and skip the
            // download — but hide the language/options noise behind the prompt.
            if canGenerate {
                optionsCard
                engineHint
                contextTermsSection
            }

            if !viewModel.isWaitingToTranscribe {
                Divider()
            }

            primaryActionView

            if canGenerate {
                privacyNote
            }
        }
        .onAppear(perform: loadContextPodcast)
    }

    // MARK: - Header
    //
    // When ready to generate, the engine cards already carry the visual weight —
    // so drop the oversized icon and show a slim title. Keep the big attention
    // icon only for the download-required / failed states.

    @ViewBuilder
    private var header: some View {
        if canGenerate || viewModel.isDownloadInFlight {
            VStack(spacing: 4) {
                Text(headerTitle).font(.headline)
                Text(statusDescription)
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: headerIconName)
                    .font(.system(size: 44))
                    .foregroundStyle(headerIconColor)
                Text(headerTitle).font(.headline)
                Text(statusDescription)
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private var headerIconName: String {
        switch viewModel.downloadState {
        case .failed: return "exclamationmark.triangle.fill"
        case .downloading, .finishing: return "arrow.down.circle.fill"
        case .notDownloaded, .downloaded: return "arrow.down.circle"
        }
    }

    private var headerIconColor: Color {
        switch viewModel.downloadState {
        case .failed: return .red
        case .downloading, .finishing: return .blue
        case .notDownloaded, .downloaded: return .secondary
        }
    }

    // LocalizedStringResource, not String: a String reaches Text via its
    // StringProtocol overload and skips the catalog — this screen stayed English.
    private var headerTitle: LocalizedStringResource {
        if canGenerate { return "Ready to Generate" }
        switch viewModel.downloadState {
        case .downloading: return "Downloading Episode"
        case .finishing: return "Finalizing Download"
        case .failed: return "Download Failed"
        case .notDownloaded, .downloaded: return "Download Required"
        }
    }

    private var statusDescription: LocalizedStringResource {
        if canGenerate {
            if !viewModel.transcript.isModelReady && effectiveEngine == .whisper {
                return "Speech recognition model will be downloaded on first use."
            }
            if effectiveEngine == .yapServer && !viewModel.hasLocalAudio {
                return "The episode will be streamed directly to your Yap server."
            }
            return "Select an engine and language, then tap Generate."
        }
        switch viewModel.downloadState {
        case .downloading, .finishing:
            return viewModel.isWaitingToTranscribe
                ? "The transcript starts as soon as the download finishes."
                : "Tap Transcribe When Done to get a transcript as soon as it finishes."
        case .failed:
            return "Download failed. Retry, or switch to Yap Server to stream instead."
        case .notDownloaded, .downloaded:
            return "The episode downloads first, then the transcript is made on this device. Or switch to Yap Server to stream instead."
        }
    }

    // MARK: - Engine selection (tappable cards)

    private var engineSelector: some View {
        VStack(spacing: 8) {
            ForEach(TranscriptEngine.allCases) { engine in
                engineCard(engine)
            }
        }
    }

    private func engineCard(_ engine: TranscriptEngine) -> some View {
        let selected = effectiveEngine == engine
        return Button {
            viewModel.transcript.selectEngine(engine)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: engine.systemImage)
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(engine.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if engine == .appleSpeech {
                            Text("Recommended")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.tint.opacity(0.15), in: .capsule)
                                .foregroundStyle(.tint)
                        }
                    }
                    Text(engineTagline(engine))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary.opacity(0.4)))
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func engineTagline(_ engine: TranscriptEngine) -> LocalizedStringResource {
        switch engine {
        case .appleSpeech: "Fastest · built-in · 50+ languages"
        case .whisper: "Most accurate · on-device"
        case .yapServer: "Offload to your own machine"
        }
    }

    // MARK: - Options card (language + split / music)

    @ViewBuilder
    private var optionsCard: some View {
        let settings = SubtitleSettingsManager.shared
        VStack(spacing: 0) {
            languagePicker
                .padding(.vertical, 6)
            // Split is a local Apple Speech optimization (parallel chunks) —
            // Yap and Whisper run their own pipeline, so it's Apple-Speech-only.
            if effectiveEngine == .appleSpeech {
                Divider()
                Toggle(isOn: Bindable(settings).splitLongAudio) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Split long audio")
                        Text("Transcribe long files in parallel chunks — faster.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            // Music detection (Yap forwards detect_music; Whisper has none).
            if effectiveEngine == .appleSpeech || effectiveEngine == .yapServer {
                Divider()
                Toggle(isOn: Bindable(settings).enableMusicDetection) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Music detection")
                        Text("Mark lines spoken over music with ♪ so you can hide them.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }

    @ViewBuilder
    private var languagePicker: some View {
        @Bindable var transcript = viewModel.transcript
        Picker("Language", selection: $transcript.languagePickerSelection) {
            if effectiveEngine == .whisper {
                Text("Auto-detect").tag("auto")
            }
            ForEach(viewModel.transcript.pickerLocales) { locale in
                Text(locale.displayName).tag(locale.id)
            }
        }
        .pickerStyle(.menu)
        .font(.subheadline)
    }

    @ViewBuilder
    private var engineHint: some View {
        if effectiveEngine == .whisper {
            Text("Auto-detect identifies the language automatically.")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        } else if effectiveEngine == .appleSpeech {
            Text("Apple Speech requires a model download per language.")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    // MARK: - Recognition terms (Apple Speech contextual strings)

    @ViewBuilder
    private var contextTermsSection: some View {
        if effectiveEngine == .appleSpeech, let podcast = contextPodcast {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Recognition Terms", systemImage: "character.book.closed")
                        .font(.subheadline)
                    Spacer()
                    Button(podcast.transcriptionTerms.isEmpty ? "Add" : "Edit") {
                        showContextEditor = true
                    }
                    .font(.caption)
                }
                if podcast.transcriptionTerms.isEmpty {
                    Text("Add host/guest names & jargon so they're transcribed correctly.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(podcast.transcriptionTerms, id: \.self) { term in
                                Text(term)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.regularMaterial, in: .capsule)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sheet(isPresented: $showContextEditor) {
                NavigationStack {
                    TranscriptContextEditorView(podcast: podcast)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showContextEditor = false }
                            }
                        }
                }
            }
        }
    }

    private func loadContextPodcast() {
        let title = viewModel.podcastTitle
        guard !title.isEmpty else { return }
        var descriptor = FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate { $0.title == title }
        )
        descriptor.fetchLimit = 1
        contextPodcast = try? modelContext.fetch(descriptor).first
    }

    // MARK: - Primary action + privacy note

    @ViewBuilder
    private var primaryActionView: some View {
        if canGenerate {
            Button(action: { viewModel.transcript.generateTranscript() }) {
                Label("Generate Transcript", systemImage: "text.bubble")
                    .font(.subheadline)
                    .padding(.horizontal, 20).padding(.vertical, 10)
            }
            .buttonStyle(.accentProminent)
        } else {
            DownloadActionView(viewModel: viewModel)
        }
    }

    /// Footnote reassuring the user that on-device engines keep audio local.
    /// Hidden for Yap Server, which streams the episode to a remote machine.
    @ViewBuilder
    private var privacyNote: some View {
        if effectiveEngine != .yapServer {
            Label("Runs privately on this device · no audio uploaded", systemImage: "lock.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

/// Isolated subview so that the high-frequency `downloadState` observation only
/// invalidates this small block — not the engine/language pickers above it.
private struct DownloadActionView: View {
    @Bindable var viewModel: EpisodeDetailViewModel

    var body: some View {
        switch viewModel.downloadState {
        case .downloading, .finishing:
            progressRow
        case .failed(let error):
            failedRow(error: error)
        case .notDownloaded, .downloaded:
            Button(action: { viewModel.transcript.generateTranscript() }) {
                Label("Download & Transcribe", systemImage: "arrow.down.circle")
                    .font(.subheadline)
                    .padding(.horizontal, 20).padding(.vertical, 10)
            }
            .buttonStyle(.accentProminent)
        }
    }

    private var progressRow: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                if viewModel.downloadState == .finishing {
                    ProgressView()
                        .frame(width: 32, height: 32)
                } else {
                    // Live ring — viewModel.downloadState only changes on state
                    // transitions, so progress must be read live, not captured.
                    LiveDownloadProgressRing(
                        episodeKey: episodeKey, size: 32, lineWidth: 3, symbol: "arrow.down")
                }
                Text(viewModel.downloadState == .finishing ? "Finalizing download…" : "Downloading…")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if viewModel.downloadState != .finishing {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text((DownloadManager.shared.inFlightProgress[episodeKey] ?? 0)
                            .formatted(.percent.precision(.fractionLength(0))))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .background(.fill.tertiary, in: .rect(cornerRadius: 16))

            if !viewModel.isWaitingToTranscribe {
                Button(action: { viewModel.transcript.generateTranscript() }) {
                    Label("Transcribe When Done", systemImage: "text.bubble")
                        .font(.subheadline)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                }
                .buttonStyle(.accentProminent)
            }

            Button("Cancel", role: .cancel) {
                // Cancelling a Download & Transcribe drops both halves.
                if viewModel.isWaitingToTranscribe { viewModel.transcript.cancelTranscript() }
                viewModel.cancelDownload()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .disabled(viewModel.downloadState == .finishing)
        }
        .frame(maxWidth: 360)
    }

    private var episodeKey: String {
        EpisodeKeyUtils.makeKey(podcastTitle: viewModel.podcastTitle, episodeTitle: viewModel.episode.title)
    }

    private func failedRow(error: String) -> some View {
        VStack(spacing: 8) {
            Text(error)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Button(action: { viewModel.transcript.generateTranscript() }) {
                Label("Retry Download", systemImage: "arrow.clockwise")
                    .font(.subheadline)
                    .padding(.horizontal, 20).padding(.vertical, 10)
            }
            .buttonStyle(.accentProminent)
        }
    }
}

// MARK: - Preview

#if DEBUG
/// The two states this view can actually reach in a preview.
///
/// `canGenerate` is `hasLocalAudio || engine == .yapServer`, and `hasLocalAudio`
/// is derived from the download store rather than being settable — so Yap is the
/// only lever that reaches the ready state without a real downloaded file. The
/// Apple Speech "Recognition Terms" section needs *both* that engine and local
/// audio, so it stays out of reach here; exercise it on device.
private enum TranscriptConfigPreview {
    static func viewModel(engine: TranscriptEngine?) -> EpisodeDetailViewModel {
        let episode = PodcastEpisodeInfo(
            title: "Understanding Swift Concurrency",
            podcastEpisodeDescription: "A deep dive into async/await.",
            pubDate: Date.now,
            audioURL: "https://example.com/episode.mp3",
            duration: 1800
        )
        let viewModel = EpisodeDetailViewModel(
            episode: episode,
            podcastTitle: "The Swift Podcast",
            fallbackImageURL: nil,
            podcastLanguage: "en"
        )
        viewModel.transcript.selectedTranscriptEngine = engine
        return viewModel
    }
}

#Preview("Download required") {
    ScrollView {
        TranscriptGenerateConfigView(
            viewModel: TranscriptConfigPreview.viewModel(engine: .appleSpeech)
        )
        .padding()
    }
    .modelContainer(for: PodcastInfoModel.self, inMemory: true)
}

#Preview("Ready to generate") {
    ScrollView {
        TranscriptGenerateConfigView(
            viewModel: TranscriptConfigPreview.viewModel(engine: .yapServer)
        )
        .padding()
    }
    .modelContainer(for: PodcastInfoModel.self, inMemory: true)
}

#Preview("Ready to generate · Dark") {
    ScrollView {
        TranscriptGenerateConfigView(
            viewModel: TranscriptConfigPreview.viewModel(engine: .yapServer)
        )
        .padding()
    }
    .modelContainer(for: PodcastInfoModel.self, inMemory: true)
    .preferredColorScheme(.dark)
}
#endif

private extension EpisodeDetailViewModel {
    var isDownloadInFlight: Bool {
        switch downloadState {
        case .downloading, .finishing: true
        default: false
        }
    }

    /// Download & Transcribe is queued: the transcript job waits on this download.
    var isWaitingToTranscribe: Bool {
        TranscriptManager.shared.isGenerating(episodeTitle: episode.title, podcastTitle: podcastTitle)
    }
}
