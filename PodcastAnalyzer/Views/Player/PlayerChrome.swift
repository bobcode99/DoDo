import SwiftUI

// Player pieces composed by `ExpandedPlayerContent`.

/// Isolates the per-tick `currentTime` read so playback updates invalidate
/// only the scrubber, not the surrounding layout.
struct PlayerScrubberBar: View {
    let viewModel: ExpandedPlayerViewModel

    var body: some View {
        SmoothScrubber(
            currentTime: viewModel.currentTime,
            duration: viewModel.duration,
            isDurationLoading: viewModel.isDurationLoading,
            chapters: viewModel.chapters,
            onSeek: viewModel.seekToProgress,
            onSelectChapter: viewModel.play(chapter:)
        )
        .padding(.horizontal, 32)
    }
}

/// System volume slider flanked by speaker glyphs (iOS only).
struct PlayerVolumeRow: View {
    var body: some View {
        #if os(iOS)
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            SystemVolumeSlider()
                .frame(height: 44)
            Image(systemName: "speaker.wave.3.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 32)
        #endif
    }
}
