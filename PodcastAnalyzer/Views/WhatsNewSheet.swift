#if os(iOS)
import SwiftData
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

  /// The user's own shows, for the picture at the top.
  @Query(Self.twoShows) private var shows: [PodcastInfoModel]
  @ScaledMetric private var iconWidth: Double = 40

  private static var twoShows: FetchDescriptor<PodcastInfoModel> {
    var descriptor = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.isSubscribed })
    descriptor.fetchLimit = 2
    return descriptor
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 32) {
        covers
          .padding(.top, 48)

        VStack(spacing: 6) {
          Text("What's New")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.pink)
          Text("Your Podcasts, Now With Music")
            .font(.largeTitle)
            .bold()
        }
        .multilineTextAlignment(.center)

        VStack(alignment: .leading, spacing: 24) {
          feature(
            icon: "music.note.list", tint: .pink, title: "Songs Between Episodes",
            description: "Queue Apple Music songs. They play when the episode ends. Requires a subscription.")
          feature(
            icon: "waveform.badge.magnifyingglass", tint: .blue, title: "What Was That Song?",
            description: "Find the songs in an episode, and jump to where it plays.")
          feature(
            icon: "text.below.photo", tint: .orange, title: "A Clearer Episode Page",
            description: "Bigger titles, and Play right where you expect it.")
        }
      }
      .padding(.horizontal, 28)
      .padding(.bottom, 24)
      .onboardingColumn()
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
    .background(alignment: .top) {
      LinearGradient(colors: [.pink.opacity(0.22), .clear], startPoint: .top, endPoint: .bottom)
        .frame(height: 320)
        .ignoresSafeArea()
    }
    .safeAreaBar(edge: .bottom) { actions }
  }

  /// A song between two of the user's shows.
  private var covers: some View {
    ZStack {
      showCover(shows.first, fallback: .purple)
        .rotationEffect(.degrees(-10))
        .offset(x: -102, y: 10)
      showCover(shows.dropFirst().first, fallback: .orange)
        .rotationEffect(.degrees(10))
        .offset(x: 102, y: 10)
      Image(systemName: "music.note")
        .font(.system(size: 60, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 136, height: 136)
        .background(.pink.gradient, in: .rect(cornerRadius: 26))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
    }
    .frame(height: 150)
    .accessibilityHidden(true)
  }

  @ViewBuilder
  private func showCover(_ show: PodcastInfoModel?, fallback: Color) -> some View {
    Group {
      if let show {
        CachedArtworkImage(urlString: show.imageURL, size: 112, cornerRadius: 20)
      } else {
        Image(systemName: "mic.fill")
          .font(.system(size: 40))
          .foregroundStyle(.white)
          .frame(width: 112, height: 112)
          .background(fallback.gradient, in: .rect(cornerRadius: 20))
      }
    }
    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
  }

  private func feature(
    icon: String, tint: Color, title: LocalizedStringKey, description: LocalizedStringKey
  ) -> some View {
    HStack(alignment: .top, spacing: 16) {
      Image(systemName: icon)
        .font(.title)
        .foregroundStyle(tint)
        .frame(width: iconWidth)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.headline)
        Text(description)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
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
    .modelContainer(for: PodcastInfoModel.self, inMemory: true)
}
#endif
