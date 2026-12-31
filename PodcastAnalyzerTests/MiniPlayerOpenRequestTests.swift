//
//  MiniPlayerOpenRequestTests.swift
//  PodcastAnalyzerTests
//
//  The Control Center control and the widget can launch the app and ask for the
//  player before the mini player is on screen. Nested in the serialized player
//  suite: it sets `AudioManager.shared.currentEpisode`.
//

#if os(iOS)
import SwiftData
import SwiftUI
import Testing
@testable import PodcastAnalyzer

extension PlayerInteractionFlowTests {

@MainActor
@Suite("Asking for the player before the mini player exists")
struct MiniPlayerOpenRequest {

    @Test("The player opens once the bar appears, and the request is spent")
    func requestBeforeBarOpensPlayer() async throws {
        let manager = AudioManager.shared
        manager.restoreLastEpisode()  // spend the one-shot restore so it can't overwrite ours
        let previous = manager.currentEpisode
        defer { manager.currentEpisode = previous }
        manager.currentEpisode = PlaybackEpisode(
            id: EpisodeKeyUtils.makeKey(podcastTitle: "Show", episodeTitle: "Loaded"),
            title: "Loaded", podcastTitle: "Show", audioURL: "https://example.com/loaded.mp3")

        let schema = Schema([PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])

        // Its own manager: the host app's mini player answers the shared one.
        let navigation = NotificationNavigationManager()
        navigation.requestExpandPlayer()

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: Host(navigation: navigation).modelContainer(container))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        for _ in 0..<100 where host.presentedViewController == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(host.presentedViewController != nil)
        #expect(!navigation.shouldExpandPlayer)
        host.dismiss(animated: false)
    }

    private struct Host: View {
        let navigation: NotificationNavigationManager
        @State private var isPlayerOpen = false

        var body: some View {
            MiniPlayerBar(navigation: navigation, showExpandedPlayer: $isPlayerOpen)
        }
    }
}

}
#endif
