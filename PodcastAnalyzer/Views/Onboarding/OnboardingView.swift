//
//  OnboardingView.swift
//  PodcastAnalyzer
//
//  First-launch onboarding guide. Shown once; skippable.
//  After completion or skip the flag is persisted via AppStorage
//  so the screen never appears again.
//

#if os(iOS)
import CoreData
import SwiftData
import SwiftUI

struct OnboardingView: View {
  @AppStorage(Constants.hasCompletedOnboardingKey) private var hasCompletedOnboarding = false
  @Environment(\.modelContext) private var modelContext
  @State private var currentPage = OnboardingPage.welcome
  /// nil = not checked yet; true = this Apple ID already has subscriptions in
  /// iCloud, so the last page restores instead of asking for an import.
  @State private var hasCloudSubscriptions: Bool?

  var body: some View {
    TabView(selection: $currentPage) {
      WelcomeOnboardingPage(onNext: { withAnimation { currentPage = .finish } })
        .tag(OnboardingPage.welcome)
      if hasCloudSubscriptions == true {
        RestoreFromICloudOnboardingPage(onDone: completeOnboarding)
          .tag(OnboardingPage.finish)
      } else {
        ImportOnboardingPage(onSkip: completeOnboarding)
          .tag(OnboardingPage.finish)
      }
    }
    .tabViewStyle(.page)
    .indexViewStyle(.page(backgroundDisplayMode: .always))
    .ignoresSafeArea()
    .task {
      // A returning user's Apple ID already has subscriptions in iCloud —
      // skip the manual "bring your podcasts" step and restore instead.
      refreshCloudSubscriptionState()
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)) { _ in
      // On a fresh install the mirror is still empty when this view appears —
      // CloudKit's first import lands seconds to minutes later. Checking only
      // once meant a returning user always saw the manual import page.
      refreshCloudSubscriptionState()
    }
  }

  private func refreshCloudSubscriptionState() {
    guard hasCloudSubscriptions != true else { return }
    hasCloudSubscriptions = SubscriptionSyncCoordinator.shared.hasCloudSubscriptions()
  }

  private func completeOnboarding() {
    hasCompletedOnboarding = true
    // Shows that came along can have new episodes to tell about.
    let followed = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.isSubscribed })
    if let count = try? modelContext.fetchCount(followed), count > 0 {
      BackgroundSyncManager.shared.askToNotify()
    }
  }
}

#Preview {
  OnboardingView()
}

#endif
