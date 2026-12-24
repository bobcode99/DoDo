//
//  FeedProblemBanner.swift
//  PodcastAnalyzer
//
//  Top of a show's page when its feed has stopped answering: since when, why,
//  and what can be done about it.
//

import SwiftUI

struct FeedProblemBanner: View {
  let podcast: PodcastInfoModel
  let problem: FeedProblem
  let onRetry: () async -> Void

  @State private var isWorking = false
  @State private var isChangingAddress = false
  @State private var newAddress = ""
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          if let since = podcast.feedFailingSince {
            Text("Can't update since \(Formatters.formatDate(since))")
              .font(.subheadline.weight(.semibold))
          }
          Text(problem.explanation)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityElement(children: .combine)

      HStack(spacing: 8) {
        Button("Try Again") { work { await onRetry() } }
        Button("Change Feed URL…") {
          newAddress = ""
          isChangingAddress = true
        }
        if isWorking {
          ProgressView()
            .controlSize(.small)
        }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(isWorking)
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.orange.opacity(0.12), in: .rect(cornerRadius: 12))
    .alert("Change Feed URL", isPresented: $isChangingAddress) {
      TextField("https://example.com/feed.xml", text: $newAddress)
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        .keyboardType(.URL)
        #endif
      Button("Change", action: changeAddress)
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Paste this show's new RSS address. Your episodes and settings stay.")
    }
    .alert("Couldn't Change Feed URL", item: $errorMessage) { _ in
      Button("OK", role: .cancel) {}
    } message: { message in
      Text(message)
    }
  }

  private func changeAddress() {
    work {
      do {
        try await podcast.moveFeed(to: newAddress)
        await onRetry()
      } catch FeedMoveError.addressInUse {
        errorMessage = String.appLocalized("A show in your library already uses this address.")
      } catch {
        errorMessage = String.appLocalized("No podcast feed loaded from this address.")
      }
    }
  }

  private func work(_ action: @escaping () async -> Void) {
    isWorking = true
    Task {
      await action()
      isWorking = false
    }
  }
}
