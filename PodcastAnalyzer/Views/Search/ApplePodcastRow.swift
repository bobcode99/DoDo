//
//  ApplePodcastRow.swift
//  PodcastAnalyzer
//
//  Search result row for an Apple Podcasts directory hit, with an inline
//  subscribe button.
//

import SwiftUI

struct ApplePodcastRow: View {
    let podcast: Podcast
    let isSubscribed: Bool
    let onSubscribe: () async -> Void

    @State private var isSubscribing = false

    var body: some View {
        HStack(spacing: 12) {
            CachedArtworkImage(urlString: podcast.artworkUrl100, size: 56, cornerRadius: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(podcast.collectionName)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                Text("Show · \(podcast.artistName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            // Subscribe button or checkmark
            if isSubscribed {
                Image(systemName: "checkmark")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.green)
                    .accessibilityLabel("Following")
            } else if isSubscribing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button(action: subscribe) {
                    Label("Follow", systemImage: "plus")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Follow")
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }

    private func subscribe() {
        isSubscribing = true
        Task {
            await onSubscribe()
            isSubscribing = false
        }
    }
}
