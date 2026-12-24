//
//  ObserveChanges.swift
//  PodcastAnalyzer
//

import Observation

/// Calls `action` shortly after this returns and then after every change to the
/// observable properties `read` touches, until the returned token is released.
///
/// The first call matters: tracking only begins at the next suspension, so a
/// change made right after registering is never reported as one.
func observeChanges(
  of read: @escaping @MainActor () -> Void, perform action: @escaping @MainActor () -> Void
) -> ObservationTracking.Token {
  withContinuousObservation(options: .didSet) { _ in
    read()
    // In its own task, so the properties `action` reads aren't observed too:
    // it would then run again for its own writes.
    Task { action() }
  }
}
