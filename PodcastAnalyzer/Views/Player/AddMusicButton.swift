#if os(iOS)
import MusicKit
import SwiftUI

/// Adds Apple Music songs to the queue: asks for access, then opens the system
/// music picker.
struct AddMusicButton: View {
  @State private var isPickerPresented = false
  @State private var problem: Problem?
  @State private var picked: [Song] = []

  private enum Problem {
    case noAccess
    case cannotPlay
  }

  var body: some View {
    Button("Add Music", systemImage: "music.note.list") {
      Task { await addMusic() }
    }
    .musicPicker(isPresented: $isPickerPresented, selection: $picked)
    // Once the picker is gone, so a full queue can say so.
    .onChange(of: isPickerPresented || picked.isEmpty) { _, isWaiting in
      guard !isWaiting else { return }
      AudioManager.shared.addToQueue(songs: picked)
      picked = []
    }
    .alert("Can't Add Music", item: $problem) { problem in
      if problem == .noAccess, let settings = URL(string: UIApplication.openSettingsURLString) {
        Button("Open Settings") { UIApplication.shared.open(settings) }
      }
      Button("OK", role: .cancel) {}
    } message: { problem in
      switch problem {
      case .noAccess: Text("Allow DoDo to use Apple Music in Settings to queue songs between episodes.")
      case .cannotPlay: Text("Apple Music isn't available right now. Check your subscription and connection.")
      }
    }
  }

  private func addMusic() async {
    guard await MusicAuthorization.request() == .authorized else {
      problem = .noAccess
      return
    }
    // Asked now, or a missing subscription only shows when the song's turn comes.
    guard let subscription = try? await MusicSubscription.current, subscription.canPlayCatalogContent else {
      problem = .cannotPlay
      return
    }
    isPickerPresented = true
  }
}

/// The one setting for everything about songs. Off, DoDo is a podcast player only.
struct MusicSettingsSection: View {
  @AppStorage(Constants.musicInQueueKey) private var isOn = false

  var body: some View {
    Section {
      Toggle("Music", isOn: $isOn)
        .onChange(of: isOn) {
          if !isOn { AudioManager.shared.removeSongs() }
        }
    } footer: {
      Text("Play Apple Music songs between episodes, and find the song at the end of an episode. Playing songs requires an Apple Music subscription.")
    }
  }
}
#endif
