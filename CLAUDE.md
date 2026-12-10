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
