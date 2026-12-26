//
//  EpisodeTranscriptView.swift
//  PodcastAnalyzer
//
//  Composition:
//   • Nav-bar toolbar items (search, display mode, transcript actions) are
//     contributed via `.toolbar` so the host's translate + ellipsis menu
//     merge naturally.
//   • A slim TranscriptStatusStrip shows the reading language.
//   • Scrolling pauses auto-follow; a "Jump to playing" pill resumes it, and
//     so does tapping a line.
//

import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct EpisodeTranscriptView: View {
    @Bindable var viewModel: EpisodeDetailViewModel

    var onShowTranslationPicker: () -> Void
    var onShowSubtitleSettings: () -> Void
    var onShowRegenerateConfirmation: () -> Void

    @State private var autoScrollEnabled = true
    @State private var showRegenerateConfirmation = false
    @State private var showSearchSheet = false
    @State private var showCopySuccess = false
    @State private var showSRTImporter = false
    @State private var srtImportError: String?

    /// Search query cached for the lifetime of this view so reopening the
    /// search sheet recalls the last text. Cleared on view deinit (it's
    /// @State on a per-push view-model page), and the active query that
    /// drives the in-transcript highlights is wiped whenever the sheet
    /// closes — only the cached string survives.
    @State private var lastSearchQuery: String = ""

    /// Sentence the user picked from the search sheet. Drives a one-second
    /// flash highlight so the destination row is easy to spot after the
    /// sheet dismisses and the active search query is cleared.
    @State private var flashedSentenceID: Int?
    @State private var flashClearTask: Task<Void, Never>?

    /// Sentence to scroll to after the search sheet dismisses. Set by the
    /// sheet's onSelect closure (which doesn't have the `ScrollViewReader`
    /// proxy in scope) and consumed by an `.onChange` inside the reader.
    @State private var pendingSearchScrollTarget: Int?

    /// Reading audioManager.currentTime here registers @Observable observation,
    /// so the view re-evaluates as playback advances.
    ///
    /// During resume/seek/buffer transitions AVPlayer can briefly report
    /// `currentTime == 0` (or NaN) before settling on the saved position. If
    /// we surface that 0 directly, `activeID(at:)` returns nil and the karaoke
    /// highlight disappears for a frame or two — which the user perceives as
    /// "the highlight vanishes when I tap play after jumping to playing".
    /// Fall back to the saved playback position so the highlight stays put.
    private var currentTime: TimeInterval? {
        if viewModel.isCurrentEpisode {
            let live = viewModel.audioManager.currentTime
            if live.isFinite && live > 0 { return live }
            // Bridge only transient AVPlayer 0/NaN hiccups *while this episode
            // is the active one*. The sticky cache must stay scoped to this
            // branch: surfacing it when the episode is no longer current would
            // pin the highlight to the last-played time (a forward-ratcheted
            // value) instead of this episode's true position — the "playhead
            // at 9:00 but highlight at 9:52" bug.
            if let lastValidLiveTime { return lastValidLiveTime }
        }
        // Not the current episode: the authoritative position is the persisted
        // one for THIS episode, never the forward live cache.
        let saved = viewModel.lastPlaybackPosition
        return saved > 0 ? saved : nil
    }

    /// Last non-nil active sentence id. Used as a sticky fallback when
    /// `currentTime` momentarily can't resolve a match (e.g. AVPlayer reports
    /// 0/NaN during a seek), so the karaoke highlight doesn't blip out for a
    /// frame or two between updates.
    @State private var stickyActiveSentenceID: Int?

    /// Most recently observed *valid* `audioManager.currentTime`. Updated on
    /// every body render where the live time was finite and > 0. Used as the
    /// fallback inside `currentTime` so a transient AVPlayer hiccup doesn't
    /// rubber-band the highlight backwards to `viewModel.lastPlaybackPosition`
    /// (which is only persisted on pause/exit and can lag by minutes).
    @State private var lastValidLiveTime: TimeInterval?

    /// Deadline that gates `.onChange(of: activeSentenceID)`'s auto-scroll. Set
    /// whenever we kick off a programmatic scroll (Jump-to-Playing or the
    /// search-pick destination). While this is in the
    /// future, sentence boundary advances do NOT re-fire `proxy.scrollTo` —
    /// otherwise the programmatic spring would be interrupted mid-flight by
    /// an `easeInOut` aimed at a newer sentence, the scroll would land
    /// somewhere between targets, and whichever row was genuinely active by
    /// the end of that fight would sit offscreen with no visible highlight.
    @State private var suppressAutoScrollUntil: Date = .distantPast

    /// Start time of the top visible sentence, shown while the user swipes so
    /// they can tell where in the episode they are. Updated only when the set
    /// of visible rows changes, not per scroll frame.
    @State private var scrubTime: TimeInterval?
    /// The line the reader last scrolled or jumped to, so a width change can
    /// put it back. Not updated by the rewrap itself, which moves the rows.
    @State private var browsedSentenceID: Int?
    /// True while a finger drags the transcript or it coasts after a flick.
    /// Programmatic scrolls (auto-scroll, Jump to playing) report `.animating`
    /// and leave it false, so the time only shows when the user is swiping.
    @State private var isUserScrolling = false

    /// Live lookup of the active sentence at `currentTime` — `nil` when the
    /// time is before the first sentence or unresolved.
    private var liveActiveSentenceID: Int? {
        guard let time = currentTime else { return nil }
        return viewModel.transcript.transcriptSentences.activeID(at: time)
    }

    /// Id of the sentence to highlight + auto-scroll to. Sticky — once we
    /// have a valid live id we cache it; if the live lookup briefly returns
    /// nil the highlight stays put instead of flashing off.
    private var activeSentenceID: Int? {
        liveActiveSentenceID ?? stickyActiveSentenceID
    }

    /// Pill is shown when the user has paused auto-scroll while the episode
    /// is loaded; hidden during search to avoid stacking UI.
    private var showJumpToPlaying: Bool {
        !autoScrollEnabled
            && activeSentenceID != nil
            && viewModel.transcript.transcriptSearchQuery.isEmpty
    }

    private struct DurationMismatch: Equatable {
        let audio: TimeInterval
        let transcript: TimeInterval
    }

    /// Audio file duration vs. the transcript's last timestamp. Non-nil only
    /// when they differ enough to actually drift the highlight — a transcript
    /// normally ends a little before the audio (outro/credits aren't
    /// transcribed), so we require both an absolute (90s) and relative (5%)
    /// gap before warning. The usual real cause is Dynamic Ad Insertion: the
    /// played mp3 was re-stitched with ads after the transcript was generated.
    private var durationMismatch: DurationMismatch? {
        let audio = (viewModel.isCurrentEpisode && viewModel.audioManager.duration > 0)
            ? viewModel.audioManager.duration
            : viewModel.savedDuration
        guard audio > 0,
              let transcriptEnd = viewModel.transcript.transcriptSentences.last?.endTime,
              transcriptEnd > 0 else { return nil }
        let diff = abs(audio - transcriptEnd)
        guard diff > 90, diff > audio * 0.05 else { return nil }
        return DurationMismatch(audio: audio, transcript: transcriptEnd)
    }

    /// Last mismatch observed on this page, kept so the banner stays up for
    /// the whole visit. The length it compares against swaps the moment
    /// playback starts (persisted duration → live player duration), and the
    /// two disagree whenever the file being played isn't the cut the
    /// transcript was made from — so the warning used to vanish on play and
    /// leave the reader with a silently drifting highlight. Cleared only when
    /// the sentence list itself changes (regenerate / import / translation
    /// regroup), which is the one time the old numbers stop being true.
    @State private var stickyDurationMismatch: DurationMismatch?

    var body: some View {
        let source = viewModel.transcriptSource
        VStack(spacing: 0) {
            if source == "rss" && viewModel.hasTranscript {
                RSSTranscriptWarningBanner(
                    showRegenerateConfirmation: $showRegenerateConfirmation,
                    hasLocalAudio: viewModel.hasLocalAudio
                )
            } else if viewModel.hasTranscript,
                      let mismatch = durationMismatch ?? stickyDurationMismatch {
                TranscriptDurationMismatchBanner(
                    audioDuration: mismatch.audio,
                    transcriptDuration: mismatch.transcript
                )
            }

            if viewModel.hasTranscript && !viewModel.transcript.isTranscriptProcessing {
                TranscriptStatusStrip(
                    viewModel: viewModel,
                    onShowTranslationPicker: onShowTranslationPicker,
                    onShowSubtitleSettings: onShowSubtitleSettings
                )
                Divider()
                transcriptScrollContent(isGenerated: source == "local" || source == "yapServer")
            } else {
                transcriptStatusSection
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            TranscriptNavToolbar(
                viewModel: viewModel,
                showSearchSheet: $showSearchSheet,
                showCopySuccess: $showCopySuccess,
                showSRTImporter: $showSRTImporter,
                onShowRegenerateConfirmation: onShowRegenerateConfirmation
            )
        }
        // SRT files often carry no specific UTType (public.data), so accept
        // broadly and validate by parsing instead of by content type.
        .fileImporter(isPresented: $showSRTImporter, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url):
                importSRT(from: url)
            case .failure(let error):
                srtImportError = error.localizedDescription
            }
        }
        .alert("Import Failed", item: $srtImportError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error)
        }
        .onChange(of: showRegenerateConfirmation) { _, isShowing in
            if isShowing {
                onShowRegenerateConfirmation()
                showRegenerateConfirmation = false
            }
        }
        .onChange(of: durationMismatch, initial: true) { _, mismatch in
            if let mismatch { stickyDurationMismatch = mismatch }
        }
        .onChange(of: viewModel.transcript.transcriptSentences.count) { _, _ in
            // If the underlying sentence list changes (regroup after
            // translation toggle, transcript regenerated, etc.) the sticky
            // cache may point at an id that no longer exists. Drop it so the
            // next live lookup re-seeds it cleanly.
            stickyActiveSentenceID = nil
            browsedSentenceID = nil
            stickyDurationMismatch = durationMismatch
        }
        .onChange(of: SubtitleSettingsManager.shared.hideMusicSections) {
            viewModel.transcript.regroupSentences()
        }
        .onChange(of: viewModel.isCurrentEpisode) { _, isCurrent in
            // When another episode takes over, drop the forward-ratcheted
            // caches so the highlight falls back to this episode's persisted
            // position instead of the last live value we observed while it
            // was playing.
            if !isCurrent {
                lastValidLiveTime = nil
                stickyActiveSentenceID = nil
            }
        }
        .onChange(of: showSearchSheet) { _, isShowing in
            if isShowing {
                // Reopen: restore the previously typed query so the input
                // field is pre-filled and highlights re-appear.
                viewModel.transcript.transcriptSearchQuery = lastSearchQuery
            } else {
                // Dismiss: stash the query for the next reopen, then clear
                // the active query so transcript highlights disappear.
                lastSearchQuery = viewModel.transcript.transcriptSearchQuery
                viewModel.transcript.transcriptSearchQuery = ""
            }
        }
        .sheet(isPresented: $showSearchSheet) {
            TranscriptSearchSheet(viewModel: viewModel) { sentenceID in
                // Pause auto-scroll — the user explicitly chose where to land,
                // so we shouldn't keep snapping back to the playhead.
                autoScrollEnabled = false
                pendingSearchScrollTarget = sentenceID
                flashedSentenceID = sentenceID
                flashClearTask?.cancel()
                flashClearTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.25)) {
                        flashedSentenceID = nil
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if showCopySuccess {
                Label("Copied", systemImage: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showCopySuccess)
        .task(id: showCopySuccess) {
            guard showCopySuccess else { return }
            AccessibilityNotification.Announcement(String.appLocalized("Copied")).post()
            try? await Task.sleep(for: .seconds(1.5))
            showCopySuccess = false
        }
    }

    // MARK: - Scroll Content

    /// `isGenerated`: DoDo made this transcript with speech recognition, so
    /// the reader is told up front it can be wrong. A feed's or an imported
    /// file's accuracy is the publisher's to state.
    private func transcriptText(isGenerated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if isGenerated {
                Label(
                    "Generated automatically, so it may contain mistakes, especially names and terms.",
                    systemImage: "waveform"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            SentenceBasedTranscriptView(
                sentences: viewModel.transcript.transcriptSentences,
                currentTime: currentTime,
                searchQuery: viewModel.transcript.transcriptSearchQuery,
                onSegmentTap: { segment in
                    autoScrollEnabled = true
                    viewModel.transcript.seekToSegment(segment)
                },
                subtitleMode: viewModel.translation.effectiveDisplayMode,
                flashedSentenceID: flashedSentenceID
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        #if os(iOS)
        // Same reading column as the episode page.
        .frame(maxWidth: Self.columnWidth)
        .frame(maxWidth: .infinity)
        #endif
    }

    /// iOS only; on the Mac the text fills its pane.
    private nonisolated static let columnWidth: CGFloat = 720

    /// The time under the top line while the reader scrolls by hand.
    private var scrubTimeBadge: some View {
        VStack {
            if isUserScrolling, let scrubTime {
                Text(Formatters.formatPlaybackTime(scrubTime))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        // Appear at once; linger briefly after the scroll settles.
        .animation(isUserScrolling ? .easeIn(duration: 0.15) : .easeOut(duration: 0.35).delay(0.6),
                   value: isUserScrolling)
        // Rows already carry their own times for VoiceOver.
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func transcriptScrollContent(isGenerated: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                transcriptText(isGenerated: isGenerated)
            }
            // NOTE: do NOT add `.scrollPosition(id:anchor:.top)` here. Pairing
            // that binding (which keeps a chosen sentence anchored to .top)
            // with `proxy.scrollTo(id, anchor: .center)` makes the two modifiers
            // fight in opposite directions — the system writes the new top
            // sentence id into the binding as the scroll moves toward center,
            // and `.scrollPosition` immediately re-scrolls that sentence to
            // top, which inverts the direction. The user saw this as the
            // transcript bouncing between the very top of the credits and
            // the playing sentence, continuously.
            .onScrollPhaseChange { _, newPhase in
                if newPhase == .interacting {
                    if autoScrollEnabled { browsedSentenceID = activeSentenceID }
                    autoScrollEnabled = false
                }
                isUserScrolling = newPhase == .interacting || newPhase == .decelerating
            }
            .onScrollTargetVisibilityChange(idType: Int.self) { ids in
                guard let top = ids.first else { return }
                if isUserScrolling { browsedSentenceID = top }
                scrubTime = viewModel.transcript.transcriptSentences.first { $0.id == top }?.startTime
            }
            .overlay(alignment: .top) { scrubTimeBadge }
            .onChange(of: liveActiveSentenceID, initial: true) { _, newID in
                // Promote any non-nil live lookup into the sticky cache so
                // the highlight survives transient AVPlayer time hiccups.
                if let newID { stickyActiveSentenceID = newID }
                // Cheap cache update: only fires on sentence boundary
                // (every few seconds), not per audio tick. Within a sentence
                // the value is stale, but the fallback only matters during
                // an AVPlayer hiccup — being stale by < 1 sentence is far
                // better than rubber-banding to `lastPlaybackPosition`.
                let live = viewModel.audioManager.currentTime
                if live.isFinite && live > 0 { lastValidLiveTime = live }
            }
            .onChange(of: activeSentenceID) { _, newID in
                guard autoScrollEnabled,
                      let id = newID,
                      viewModel.transcript.transcriptSearchQuery.isEmpty,
                      Date.now >= suppressAutoScrollUntil else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .task {
                // Open on the playing (or last listened) line, not the top.
                if let id = activeSentenceID {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            // A new width rewraps every line above, which moves the reader's
            // place off screen: opening iPhone Duo, or resizing a window.
            .onGeometryChange(for: CGFloat.self) { geometry in
                #if os(iOS)
                min(geometry.size.width, Self.columnWidth)
                #else
                geometry.size.width
                #endif
            } action: { old, new in
                guard old > 0, old != new else { return }
                if autoScrollEnabled, let id = activeSentenceID {
                    proxy.scrollTo(id, anchor: .center)
                } else if let id = browsedSentenceID {
                    proxy.scrollTo(id, anchor: .top)
                }
            }
            .onChange(of: pendingSearchScrollTarget) { _, target in
                guard let target else { return }
                pendingSearchScrollTarget = nil
                browsedSentenceID = target
                suppressAutoScrollUntil = Date.now.addingTimeInterval(0.45)
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
            .overlay {
                JumpToPlayingPill(isVisible: showJumpToPlaying) {
                    autoScrollEnabled = true
                    suppressAutoScrollUntil = Date.now.addingTimeInterval(0.45)
                    if let id = activeSentenceID {
                        withAnimation(.easeInOut(duration: 0.4)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Status Section

    @ViewBuilder
    private var transcriptStatusSection: some View {
        // Scrolls so the engine config can't overflow up under the nav title
        // when it's taller than the space above the mini player.
        ScrollView {
            VStack(spacing: 16) {
                EpisodeTranscriptStatusView(viewModel: viewModel)
                if !viewModel.transcript.isTranscriptProcessing {
                    Button("Import Subtitles (.srt)", systemImage: "square.and.arrow.down") {
                        showSRTImporter = true
                    }
                    .font(.subheadline)
                }
            }
            .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - SRT Import

    /// Imports a user-picked .srt file as this episode's transcript.
    /// Validates by parsing — an unparseable file must not overwrite an
    /// existing transcript with an empty one.
    private func importSRT(from url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url),
              let content = SRTParser.decodeText(data),
              !SRTParser.parseSegments(from: content).isEmpty else {
            srtImportError = String(
                format: String.appLocalized("Couldn't read subtitles from “%@”. Make sure it's a valid SRT file."),
                url.lastPathComponent
            )
            return
        }
        do {
            try TranscriptStore.shared.saveTranscript(
                srtContent: content,
                episodeTitle: viewModel.episode.title,
                podcastTitle: viewModel.podcastTitle,
                source: "imported"
            )
            viewModel.transcript.checkTranscriptStatus()
        } catch {
            srtImportError = error.localizedDescription
        }
    }
}

// MARK: - Preview

#if DEBUG
private enum EpisodeTranscriptPreview {
    static func viewModel(lines: [String] = []) -> EpisodeDetailViewModel {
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
        guard !lines.isEmpty else { return viewModel }
        let transcript = viewModel.transcript
        transcript.transcriptSegments = lines.enumerated().map { index, text in
            TranscriptSegment(
                id: index, startTime: Double(index) * 6, endTime: Double(index) * 6 + 5, text: text)
        }
        transcript.transcriptText = lines.joined(separator: "\n")
        transcript.transcriptState = .completed
        transcript.regroupSentences()
        return viewModel
    }

    static let lines = [
        "♪ Welcome back to the show.",
        "Today we're talking about Swift concurrency.",
        "Actors protect their state from data races.",
        "Every call into an actor from outside is async.",
        "Sendable marks values that are safe to share.",
        "Main actor isolation keeps UI work on the main thread.",
        "Tasks inherit the actor they were created on.",
        "Detached tasks don't inherit anything.",
        "That's it for today, thanks for listening.",
    ]
}

#Preview("Transcript") {
    NavigationStack {
        EpisodeTranscriptView(
            viewModel: EpisodeTranscriptPreview.viewModel(lines: EpisodeTranscriptPreview.lines),
            onShowTranslationPicker: {},
            onShowSubtitleSettings: {},
            onShowRegenerateConfirmation: {}
        )
        .navigationTitle("Transcript")
    }
    .modelContainer(for: PodcastInfoModel.self, inMemory: true)
}

#Preview("No transcript yet") {
    NavigationStack {
        EpisodeTranscriptView(
            viewModel: EpisodeTranscriptPreview.viewModel(),
            onShowTranslationPicker: {},
            onShowSubtitleSettings: {},
            onShowRegenerateConfirmation: {}
        )
        .navigationTitle("Transcript")
    }
    .modelContainer(for: PodcastInfoModel.self, inMemory: true)
}
#endif
