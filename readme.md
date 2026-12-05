<div align="center">

<img src="dodo.icon/Assets/dodogood.png" alt="DoDo" width="160" />

# DoDo

**Podcasts you can read, search, and analyze — on device.**

A podcast player for iPhone, iPad and Apple Watch with on-device transcription and AI-assisted insights, built in SwiftUI.

<p>
  <a href="https://apps.apple.com/us/app/dodo-podcast-analyzer/id6757319021"><img alt="Download on the App Store" src="https://img.shields.io/badge/App_Store-Download-0D96F6?logo=appstore&logoColor=white"></a>
</p>

<p>
  <img alt="iOS 26+" src="https://img.shields.io/badge/iOS-26%2B-000000?logo=apple&logoColor=white">
  <img alt="watchOS 26+" src="https://img.shields.io/badge/watchOS-26%2B-000000?logo=apple&logoColor=white">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
  <img alt="SwiftUI + SwiftData" src="https://img.shields.io/badge/SwiftUI-SwiftData-0A84FF?logo=swift&logoColor=white">
  <img alt="On-device AI" src="https://img.shields.io/badge/AI-on--device-34C759">
</p>

</div>

> The Xcode project and repository are named `PodcastAnalyzer`; the app ships to the App Store as **[DoDo](https://apps.apple.com/us/app/dodo-podcast-analyzer/id6757319021)**.

### Features

- **Library**: Subscribe to shows via RSS, browse and manage saved episodes.
- **Player**: Background audio, lock-screen controls, SRT captions synced to playback.
- **Downloads**: Background episode downloads for offline listening.
- **Transcripts**: Uses the publisher's transcript when the feed has one. Otherwise generate one on device with Apple SpeechAnalyzer or WhisperKit, with optional long-audio splitting and per-podcast context bias, or send it to your own yap server.
- **AI analysis**: Per-episode insights and transcript-driven features, using Apple Intelligence via Shortcuts or your own API key (OpenAI, Anthropic, Google Gemini, Groq, xAI).
- **Search**: Find shows and episodes by title or metadata.
- **Apple Watch**: Control playback on the iPhone, or download episodes and play them on the watch, with the system Now Playing screen and hand-off back to the iPhone.
- **Open in DoDo**: Share an Apple Podcasts episode link from Safari or another app to open it in DoDo.
- **iCloud sync**: Subscriptions, progress and queue sync through your private iCloud account. No DoDo account needed.

### Architecture

`View → ViewModel → Service → SwiftData Model` (MVVM). Built with SwiftUI and SwiftData, Swift 6 concurrency. See `CLAUDE.md` for service responsibilities and conventions.

### Requirements

- **Xcode**: 26 or later.
- **Platforms**: iOS / iPadOS 26+ and watchOS 26+.

> **macOS**: The project also builds a Mac app (with an embedded [MCP server](mcp-docs.md) for local LLM clients), but it isn't stable yet and isn't shipped.

### Getting started

1. Clone the repository:

```bash
git clone https://github.com/bobcode99/PodcastAnalyzer.git
cd PodcastAnalyzer/PodcastAnalyzer
```

2. Open the Xcode project:

```bash
open PodcastAnalyzer.xcodeproj
```

3. Select the `PodcastAnalyzer` scheme and an iOS Simulator (or device).

4. Build and run (`⌘R`).

### Building from the command line

```bash
# iOS Simulator
xcodebuild -project PodcastAnalyzer.xcodeproj -scheme PodcastAnalyzer \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

# macOS (experimental)
xcodebuild -project PodcastAnalyzer.xcodeproj -scheme PodcastAnalyzer \
  -destination 'platform=macOS' build
```

### Running tests

```bash
xcodebuild test \
  -scheme PodcastAnalyzer \
  -project PodcastAnalyzer.xcodeproj \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:PodcastAnalyzerTests
```

GitHub Actions runs the `PodcastAnalyzerTests` unit tests by default.

### Credits

DoDo is built on these open-source projects. Thank you to their authors and contributors.

| Project | Used for | License |
|---|---|---|
| [FeedKit](https://github.com/nmdias/FeedKit) by Nuno Dias | RSS/Atom parsing | MIT |
| [WhisperKit](https://github.com/argmaxinc/WhisperKit) by Argmax | On-device speech-to-text | MIT |
| [Nuke](https://github.com/kean/Nuke) by Alexander Grebenyuk | Image loading and caching | MIT |
| [ZMarkupParser](https://github.com/ZhgChgLi/ZMarkupParser) and [ZNSTextAttachment](https://github.com/ZhgChgLi/ZNSTextAttachment) by ZhgChgLi | Rendering HTML show notes | MIT |
| [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) | The Mac app's MCP server | Apache-2.0 (older contributions MIT) |
| [Hummingbird](https://github.com/hummingbird-project/hummingbird) | HTTP server for the MCP server | Apache-2.0 |
| [yap](https://github.com/finnvoor/yap) by Finn Voorhees | Transcribing on your own Mac. DoDo sends audio to a yap server from [our fork](https://github.com/bobcode99/yap) ([setup guide](https://github.com/bobcode99/yap/wiki)) | CC0-1.0 |

Special thanks to [yap](https://github.com/finnvoor/yap). Seeing it transcribe audio entirely on device is what started DoDo: the first idea was to pair local transcription with a podcast player.

These projects in turn build on Apple's swift-nio, swift-crypto and swift-collections, and Hugging Face's [swift-transformers](https://github.com/huggingface/swift-transformers).

Also used:

- **Transcription models**: [OpenAI Whisper](https://github.com/openai/whisper) (MIT), run on device through WhisperKit, and Apple's Speech framework.
- **Podcast search and charts**: Apple's iTunes Search API and Apple Podcasts charts.
- **Show content**: artwork, audio, show notes and feed transcripts belong to their publishers.

### Contributing

Improvements and bug fixes welcome. Open an issue or pull request with a clear description and, where possible, tests covering your changes.

Useful link: https://castos.com/tools/find-podcast-rss-feed/
