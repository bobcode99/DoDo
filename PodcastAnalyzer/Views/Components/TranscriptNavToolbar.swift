//
//  TranscriptNavToolbar.swift
//  PodcastAnalyzer
//
//  Trailing navigation-bar toolbar items for EpisodeTranscriptView: just
//  Search and a transcript-actions menu (share + copy + import/regenerate).
//  With nothing transcribed yet both are hidden — every action acts on
//  segments that do not exist, and the empty screen offers Import itself.
//  Translation and subtitle settings live on the language chip in the
//  status strip instead of the nav bar.
//

import SwiftUI

struct TranscriptNavToolbar: ToolbarContent {
    @Bindable var viewModel: EpisodeDetailViewModel
    @Binding var showSearchSheet: Bool
    @Binding var showCopySuccess: Bool
    @Binding var showSRTImporter: Bool

    var onShowRegenerateConfirmation: () -> Void

    var body: some ToolbarContent {
        if !viewModel.transcript.transcriptSegments.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Button("Search transcript", systemImage: "magnifyingglass") {
                    showSearchSheet = true
                }
            }

            ToolbarItem(placement: .primaryAction) {
                transcriptActionsMenu
            }
        }
    }

    // MARK: - Items

    private var transcriptActionsMenu: some View {
        Menu("Transcript actions", systemImage: "doc.text") {
            if let date = viewModel.transcript.cachedTranscriptDate {
                Label(
                    "Generated \(Formatters.formatDate(date, time: .shortened))",
                    systemImage: "clock"
                )
            }

            Section("Share") {
                Button {
                    if let url = TranscriptStore.shared.exportSRTFile(
                        episodeTitle: viewModel.episode.title,
                        podcastTitle: viewModel.podcastTitle
                    ) {
                        PlatformShareSheet.share(url: url)
                    }
                } label: {
                    Label("Share as Subtitles (.srt)", systemImage: "square.and.arrow.up")
                }
                Button {
                    if let url = TranscriptStore.shared.exportShareFile(
                        episodeTitle: viewModel.episode.title,
                        podcastTitle: viewModel.podcastTitle
                    ) {
                        PlatformShareSheet.share(url: url)
                    }
                } label: {
                    Label("Share for DoDo", systemImage: "square.and.arrow.up.on.square")
                }
            }

            Section("Copy") {
                Button {
                    viewModel.transcript.copyTranscriptToClipboard()
                    showCopySuccess = true
                } label: {
                    Label("Copy All (with timestamps)", systemImage: "doc.on.doc")
                }
                Button {
                    PlatformClipboard.string = viewModel.transcript.cleanTranscriptText
                    showCopySuccess = true
                } label: {
                    Label("Copy Text Only", systemImage: "text.alignleft")
                }
            }

            Section {
                Button {
                    showSRTImporter = true
                } label: {
                    Label("Import Subtitles (.srt)", systemImage: "square.and.arrow.down")
                }
                Button(role: .destructive) {
                    onShowRegenerateConfirmation()
                } label: {
                    Label("Regenerate", systemImage: "arrow.clockwise")
                }
            }
        }
    }
}

// MARK: - Preview

#if DEBUG
private struct TranscriptNavToolbarPreviewHost: View {
    @State private var viewModel = EpisodeDetailViewModel(
        episode: PodcastEpisodeInfo(
            title: "Episode 42: The Future of Podcasting",
            podcastEpisodeDescription: "A deep dive into modern podcast tooling.",
            pubDate: .now,
            audioURL: "https://example.com/audio.mp3",
            imageURL: nil,
            duration: 3600,
            guid: "preview-guid"
        ),
        podcastTitle: "The Sample Podcast",
        fallbackImageURL: nil,
        podcastLanguage: "en"
    )
    @State private var showSearchSheet = false
    @State private var showCopySuccess = false
    @State private var showSRTImporter = false

    var body: some View {
        NavigationStack {
            Text("Transcript content goes here")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Transcript")
                .toolbar {
                    TranscriptNavToolbar(
                        viewModel: viewModel,
                        showSearchSheet: $showSearchSheet,
                        showCopySuccess: $showCopySuccess,
                        showSRTImporter: $showSRTImporter,
                        onShowRegenerateConfirmation: {}
                    )
                }
        }
    }
}

#Preview("Default") {
    TranscriptNavToolbarPreviewHost()
}
#endif
