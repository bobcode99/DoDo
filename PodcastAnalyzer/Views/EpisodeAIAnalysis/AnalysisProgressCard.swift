//
//  AnalysisProgressCard.swift
//  PodcastAnalyzer
//
//  What the Analysis tab shows while a reply is being generated.
//

import SwiftUI

struct AnalysisProgressCard: View {
  let title: String
  let startedAt: Date?
  let characterCount: Int
  let stop: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        ProgressView()
        Text(title)
          .font(.headline)
      }

      // A slow model and a stalled request look identical without these.
      if let startedAt {
        Text(startedAt, style: .timer)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      if characterCount > 0 {
        Text("\(characterCount) characters received")
          .foregroundStyle(.secondary)
      }

      Button("Stop", systemImage: "stop.circle", role: .destructive, action: stop)
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity)
    }
    .font(.subheadline)
    .padding()
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.tint.opacity(0.05), in: .rect(cornerRadius: 12))
  }
}
