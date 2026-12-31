#if os(iOS)
import SwiftUI

/// Shown once after an update that adds something worth pointing out.
/// For the next one, replace the content and raise `edition`.
struct WhatsNewSheet: View {
  static let edition = 1

  /// Someone new gets the onboarding instead, so for them it counts as seen.
  static func isDue(seenEdition: Int, hasCompletedOnboarding: Bool) -> Bool {
    hasCompletedOnboarding && seenEdition < edition
  }

  @AppStorage(Constants.musicInQueueKey) private var isMusicOn = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ScrollView {
      VStack(spacing: 28) {
        Text("What's New")
          .font(.largeTitle)
          .bold()
          .padding(.top, 40)

        queuePreview

        VStack(spacing: 20) {
          FeatureRow(
            icon: "music.note.list",
            color: .pink,
            title: "Songs Between Episodes",
            description: "Add Apple Music songs to your queue. Requires a subscription."
          )
          FeatureRow(
            icon: "waveform.badge.magnifyingglass",
            color: .blue,
            title: "What Was That Song?",
            description: "Find the song at the end of an episode, right on its page."
          )
        }
      }
      .padding(.horizontal, 28)
      .onboardingColumn()
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
    .safeAreaBar(edge: .bottom) { actions }
  }

  /// What a queue with a song in it looks like.
  private var queuePreview: some View {
    VStack(spacing: 0) {
      previewRow(icon: "mic.fill", tint: .purple, title: "Podcast")
      Divider().padding(.leading, 62)
      previewRow(icon: "music.note", tint: .pink, title: "Song")
      Divider().padding(.leading, 62)
      previewRow(icon: "mic.fill", tint: .orange, title: "Podcast")
    }
    .background(.fill.tertiary, in: .rect(cornerRadius: 16))
    .accessibilityHidden(true)
  }

  private func previewRow(icon: String, tint: Color, title: LocalizedStringKey) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon)
        .foregroundStyle(.white)
        .frame(width: 36, height: 36)
        .background(tint.gradient, in: .rect(cornerRadius: 8))
      Text(title)
        .font(.subheadline)
      Spacer()
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private var actions: some View {
    VStack(spacing: 12) {
      Button {
        isMusicOn = true
        dismiss()
      } label: {
        Text(isMusicOn ? "Continue" : "Turn On Music")
          .font(.headline)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 16)
          .accentFilled(in: .rect(cornerRadius: 14))
      }
      .buttonStyle(.plain)

      if !isMusicOn {
        Button("Not Now") { dismiss() }
          .font(.subheadline)
        Text("You can turn it on later in Settings → Playback.")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 12)
    .onboardingColumn()
    .frame(maxWidth: .infinity)
  }
}

#Preview {
  WhatsNewSheet()
}
#endif
