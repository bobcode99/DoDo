# CLAUDE.md

iOS/macOS podcast player — SwiftUI + SwiftData, MVVM.

## Build & Test

```bash
# Build (iOS Simulator)
xcodebuild -project PodcastAnalyzer.xcodeproj -scheme PodcastAnalyzer \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

# Build (macOS)
xcodebuild -project PodcastAnalyzer.xcodeproj -scheme PodcastAnalyzer \
  -destination 'platform=macOS' build

# All tests
xcodebuild test -project PodcastAnalyzer.xcodeproj -scheme PodcastAnalyzer \
  -destination 'platform=iOS Simulator,name=iPhone 17'

# Single test
xcodebuild test ... -only-testing:PodcastAnalyzerTests/SuiteName/testName
```

## Check every change

Tests passing is not enough. After each change:

1. Build, run the full test suite, and run `swiftlint lint --quiet`. Fix new warnings.
2. Run the app in the simulator and use the screens the change touches, including the way in, the way back and a relaunch.
3. Read the log while doing it. Explain or fix every error and runtime issue; say which are system noise. "tried to update multiple times per frame" never reaches `log stream`: look for it in Xcode's console, or in the app output of a UI test launched with `OS_ACTIVITY_DT_MODE=YES`.

```bash
xcrun simctl spawn booted log stream --style compact --level debug --predicate \
  'process == "DoDo" AND (subsystem == "com.podcast.analyzer" OR subsystem == "com.apple.runtime-issues" OR messageType == error OR messageType == fault)'
```

4. Look at the screenshots, not only the log. Report what was not checked (real device, Mac, watch).

## Architecture

`View → ViewModel → Service → SwiftData Model`

**Entry:** `PodcastAnalyzerApp.swift` → `ContentView.swift` (TabView: Home / Settings / Search + MiniPlayerBar overlay)

**Key services (singletons unless noted):**
| Service | Notes |
|---------|-------|
| `AudioManager.shared` | AVPlayer, Now Playing, SRT captions; one concern per `AudioManager+*.swift` |
| `PodcastRssService` | Actor — RSS parsing via FeedKit |
| `DownloadManager.shared` | URLSession background downloads |
| `FileStorageManager.shared` | Actor — audio (`~/Library/Audio/`), captions (`~/Documents/Captions/`) |

**SwiftData models:** `PodcastInfoModel`, `PodcastEpisodeModel` (one row per episode; delete a show with `ModelContext.deletePodcast`), `EpisodeDownloadModel`, `QueueItemModel`, `EpisodeAIAnalysis`, `EpisodeQuickTagsModel`

**Runtime structs:** `PodcastInfo`, `PodcastEpisodeInfo`, `PlaybackEpisode`, `LibraryEpisode`

**Episode composite key:** `"\(podcastTitle)\u{1F}\(episodeTitle)"` — used as the upsert key in `EpisodeDownloadModel`.

## Critical Rules

- **Audio:** Never create multiple `AVPlayer` instances — always use `AudioManager.shared`.
- **Now Playing:** NowPlaying framework only (`AudioManager+NowPlaying`, `WatchAudioPlayer`). Never `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`: Apple calls mixing them undefined behavior, and SwiftLint `media_player_now_playing` errors on them.
- **Downloads:** Keyed by `audioURL`. States: `notDownloaded → downloading(%) → downloaded(path) | failed(error)`.
- **System callbacks:** The app target's default isolation is `MainActor`, so a closure handed to a system API is inferred `@MainActor`. If the API calls it on its own queue (`queue: nil` / `using: nil`, TCC, BGTaskScheduler, audio taps), Swift's runtime check traps with SIGTRAP. Pass `.main`, or build the closure inside a `nonisolated` func. SwiftLint `callback_queue_nil` flags the nil-queue form.
- **Schema migrations:** Not implemented — schema changes reset data. Break old formats freely.
- **No backward compatibility**: Break old formats freely.

## File naming

- Audio: `{podcast_title}_{episode_title}.mp3` (spaces/special chars → `_`)
- Captions: `{episode_id}.srt`

## Git

- **Commit messages:** No `Claude-Session:` trailer or other AI attribution lines.
