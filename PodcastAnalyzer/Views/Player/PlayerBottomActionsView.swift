import SwiftUI

struct PlayerBottomActionsView: View {
    let queueCount: Int
    /// False for a song, which has no episode page or transcript.
    let hasEpisode: Bool
    let onNavigateToEpisodeDetail: () -> Void
    let showsTranscript: Bool
    let onToggleTranscript: () -> Void
    let onOpenQueue: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Side groups split the space Detail leaves, so it stays centered.
            AirPlayButton()
                .frame(width: 44, height: 44)
                .frame(maxWidth: .infinity, alignment: .leading)

            if hasEpisode {
                Button(action: onNavigateToEpisodeDetail) {
                    let label = Label("Detail", systemImage: "info.circle")
                    ViewThatFits(in: .horizontal) {
                        label
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline)
                        label
                            .labelStyle(.iconOnly)
                            .font(.title3)
                    }
                    .foregroundStyle(.primary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                }
            }

            HStack(spacing: 4) {
                if hasEpisode {
                    Button(action: onToggleTranscript) {
                        Image(systemName: showsTranscript ? "captions.bubble.fill" : "captions.bubble")
                            .font(.title3)
                            .foregroundStyle(showsTranscript ? .primary : .secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel("Transcript")
                    .accessibilityAddTraits(showsTranscript ? .isSelected : [])
                }

                queueButton
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1)
        // The icons sit in fixed 44pt targets; past this size they overlap.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 32)
    }

    private var queueButton: some View {
        Button(action: onOpenQueue) {
            HStack(spacing: 4) {
                Image(systemName: "list.bullet")
                if queueCount > 0 {
                    Text("\(queueCount)")
                        .font(.caption)
                        .fontWeight(.medium)
                }
            }
            .font(.title3)
            .foregroundStyle(.secondary)
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(.rect)
        }
        .accessibilityLabel(queueCount > 0 ? "Queue, \(queueCount) items" : "Queue")
    }
}
