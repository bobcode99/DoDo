//
//  NotificationNavigationManager.swift
//  PodcastAnalyzer
//
//  Handles notification tap navigation to EpisodeDetailView
//

import SwiftUI
import Foundation
import Observation
import SwiftData
import OSLog
import UserNotifications

// MARK: - Notification Navigation Target

struct NotificationNavigationTarget: Equatable {
  let podcastTitle: String
  let episodeTitle: String
  let audioURL: String
  let imageURL: String
}

// MARK: - Notification Navigation Manager
@Observable
@MainActor
class NotificationNavigationManager {
    static let shared = NotificationNavigationManager()

    var shouldNavigate = false
    var navigationTarget: NotificationNavigationTarget?
    var shouldExpandPlayer = false

    @ObservationIgnored
    private var modelContext: ModelContext?

    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    func setModelContainer(_ container: ModelContainer) {
        self.modelContext = container.mainContext
    }

    func clearNavigation() {
        shouldNavigate = false
        navigationTarget = nil
    }

    // Improved lookup logic
    func findEpisode(podcastTitle: String, episodeTitle: String) -> (episode: PodcastEpisodeInfo, imageURL: String?, language: String)? {
        guard let podcast = podcast(titled: podcastTitle),
              let episode = podcast.episode(titled: episodeTitle) else {
            return nil
        }

        return (episode, podcast.imageURL, podcast.feedLanguage)
    }

    private func podcast(titled title: String) -> PodcastInfoModel? {
        let descriptor = FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate { $0.title == title }
        )
        return try? modelContext?.fetch(descriptor).first
    }

    /// The page a target points at: the stored episode, or one built from what
    /// the link carried.
    func episodeRoute(for target: NotificationNavigationTarget) -> EpisodeDetailRoute {
        // Prefer lookup by audioURL (unique key) so we always get the full episode
        // including description, transcript, and AI analysis — even for non-ASCII titles.
        if !target.audioURL.isEmpty, let result = findEpisodeByAudioURL(target.audioURL) {
            return EpisodeDetailRoute(
                episode: result.episode,
                podcastTitle: result.podcastTitle,
                fallbackImageURL: result.imageURL,
                podcastLanguage: result.language
            )
        }
        if let result = findEpisode(podcastTitle: target.podcastTitle, episodeTitle: target.episodeTitle) {
            return EpisodeDetailRoute(
                episode: result.episode,
                podcastTitle: target.podcastTitle,
                fallbackImageURL: result.imageURL,
                podcastLanguage: result.language
            )
        }
        // Episode not found in SwiftData — use data from the current playback episode
        // (restored from UserDefaults) so we still have the description and metadata.
        // Only when it *is* that episode: a shared link to anything else showed the
        // playing episode's description and date under the shared one's title.
        let currentEp = AudioManager.shared.currentEpisode.flatMap {
            $0.title == target.episodeTitle && $0.podcastTitle == target.podcastTitle ? $0 : nil
        }
        let episode = PodcastEpisodeInfo(
            title: target.episodeTitle,
            podcastEpisodeDescription: currentEp?.episodeDescription,
            pubDate: currentEp?.pubDate,
            audioURL: target.audioURL.isEmpty ? nil : target.audioURL,
            imageURL: target.imageURL.isEmpty ? nil : target.imageURL,
            duration: currentEp?.duration,
            guid: currentEp?.guid
        )
        return EpisodeDetailRoute(
            episode: episode,
            podcastTitle: target.podcastTitle,
            fallbackImageURL: target.imageURL.isEmpty ? nil : target.imageURL,
            podcastLanguage: podcast(titled: target.podcastTitle)?.feedLanguage
        )
    }

    /// Find episode by audio URL (for widget deep links)
    func findEpisodeByAudioURL(_ audioURL: String) -> (episode: PodcastEpisodeInfo, podcastTitle: String, imageURL: String?, language: String)? {
        guard let (podcast, episode) = try? modelContext?.podcastEpisode(audioURL: audioURL) else { return nil }
        return (episode, podcast.title, podcast.imageURL, podcast.feedLanguage)
    }

    /// Navigate to episode from widget deep link
    func navigateToEpisode(audioURL: String) {
        guard let result = findEpisodeByAudioURL(audioURL) else { return }

        navigationTarget = NotificationNavigationTarget(
            podcastTitle: result.podcastTitle,
            episodeTitle: result.episode.title,
            audioURL: audioURL,
            imageURL: result.imageURL ?? ""
        )
        shouldNavigate = true
    }

    /// Request expanding the player (from widget tap)
    func requestExpandPlayer() {
        shouldExpandPlayer = true
    }

    /// Navigate to episode detail from widget deep link
    func navigateToEpisodeDetail(title: String, podcastTitle: String, audioURL: String, imageURL: String) {
        // Try to find the full episode in SwiftData first
        if !audioURL.isEmpty, let result = findEpisodeByAudioURL(audioURL) {
            navigationTarget = NotificationNavigationTarget(
                podcastTitle: result.podcastTitle,
                episodeTitle: result.episode.title,
                audioURL: audioURL,
                imageURL: result.imageURL ?? imageURL
            )
        } else {
            navigationTarget = NotificationNavigationTarget(
                podcastTitle: podcastTitle,
                episodeTitle: title,
                audioURL: audioURL,
                imageURL: imageURL
            )
        }
        shouldNavigate = true
    }

    var nowPlayingTarget: NotificationNavigationTarget? {
        AudioManager.shared.currentEpisode.map {
            NotificationNavigationTarget(
                podcastTitle: $0.podcastTitle,
                episodeTitle: $0.title,
                audioURL: $0.audioURL,
                imageURL: $0.imageURL ?? ""
            )
        }
    }

    /// Navigate to currently playing episode
    func navigateToNowPlaying() {
        guard let nowPlayingTarget else { return }
        navigationTarget = nowPlayingTarget
        shouldNavigate = true
    }
}

// MARK: - New Episode Notification Actions

/// Buttons on the expanded (long-press / 3D-touch) new-episode notification.
enum NewEpisodeNotification {
    static let categoryIdentifier = "NEW_EPISODE"
    static let playAction = "NEW_EPISODE_PLAY"
    static let openAction = "NEW_EPISODE_OPEN"

    /// Registered once at launch; categories are matched by identifier when the
    /// notification is delivered, so this must run before any is scheduled.
    static func registerCategory() {
        let play = UNNotificationAction(
            identifier: playAction,
            title: String.appLocalized("Play"),
            options: [])
        let open = UNNotificationAction(
            identifier: openAction,
            title: String.appLocalized("Open in DoDo"),
            options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(
                identifier: categoryIdentifier,
                actions: [play, open],
                intentIdentifiers: [],
                options: [])
        ])
    }
}

// MARK: - System Notification Delegate

/// Bridges UNUserNotificationCenter callbacks to in-app navigation. Without a
/// delegate, new-episode banners are suppressed while the app is foreground
/// (where sync runs most) and taps do nothing — the userInfo payload is dead.
/// Assigned in the app's init().
final class NotificationTapDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationTapDelegate()

    /// Show the banner even when the app is in the foreground.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    /// Route a new-episode tap to its detail screen.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        guard info["type"] as? String == "newEpisode",
              let podcastTitle = info["podcastTitle"] as? String,
              let episodeTitle = info["episodeTitle"] as? String else { return }
        let audioURL = info["audioURL"] as? String ?? ""
        let imageURL = info["imageURL"] as? String ?? ""

        if response.actionIdentifier == NewEpisodeNotification.playAction, !audioURL.isEmpty {
            await MainActor.run {
                let episode = PlaybackEpisode(
                    id: EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle),
                    title: episodeTitle,
                    podcastTitle: podcastTitle,
                    audioURL: audioURL,
                    imageURL: imageURL.isEmpty ? nil : imageURL)
                AudioManager.shared.ensurePlaying(episode)
            }
            return
        }

        // Default tap and "Open in DoDo" both land on the episode detail screen.
        await MainActor.run {
            NotificationNavigationManager.shared.navigateToEpisodeDetail(
                title: episodeTitle, podcastTitle: podcastTitle,
                audioURL: audioURL, imageURL: imageURL)
        }
    }
}
