//
//  SettingsDetailScreens.swift
//  PodcastAnalyzer
//
//  The screens behind the Settings category list. Splitting one 13-section
//  scroll into short, single-topic screens is the point: each one fits without
//  scrolling, so a setting is found by picking a category rather than by
//  reading every row.
//
//  Per-row caption text was dropped in favour of section footers — a caption
//  under every control is noise when the whole screen is one topic.
//

import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - Sync & Notifications

struct SyncSettingsScreen: View {
  @Bindable private var syncManager = BackgroundSyncManager.shared
  @State private var cloud = CloudSyncStatus.shared

  // The three models in the CloudKit-mirrored configuration
  // (PodcastAnalyzerApp.swift). Counted so "is it actually syncing?" has an
  // answer that does not depend on opening another device.
  @Query private var progressRows: [PlaybackProgressModel]
  @Query private var subscriptionRows: [SubscribedPodcastModel]
  @Query private var queueRows: [QueueItemModel]

  var body: some View {
    List {
      Section {
        Toggle(isOn: $syncManager.isBackgroundSyncEnabled) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Background Sync")
            if let lastSync = syncManager.lastSyncDate {
              Text("Last checked \(Formatters.formatDate(lastSync, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }

        Toggle(isOn: $syncManager.isNotificationsEnabled) {
          VStack(alignment: .leading, spacing: 2) {
            Text("New Episode Notifications")
            notificationStatusText
          }
        }
        .disabled(!syncManager.isBackgroundSyncEnabled)

        if syncManager.isNotificationsEnabled {
          NavigationLink("Choose Shows", value: SettingsRoute.notifyShows)
        }
      } footer: {
        if let error = syncManager.lastSyncError {
          Text("Last sync failed: \(error)")
            .foregroundStyle(.red)
        } else {
          Text("Checks your subscriptions for new episodes every 4 hours.")
        }
      }

      if syncManager.isBackgroundSyncEnabled {
        Section {
          Button {
            Task { await syncManager.syncNow() }
          } label: {
            HStack {
              Text("Check for New Episodes")
              Spacer()
              if syncManager.isSyncing {
                if syncManager.syncProgressTotal > 0 {
                  Text("\(syncManager.syncProgressCurrent) of \(syncManager.syncProgressTotal)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                ProgressView().scaleEffect(0.8)
              }
            }
          }
          .disabled(syncManager.isSyncing)
        }
      }
      FailingFeedsSection()
      iCloudSection
    }
    .navigationTitle("Sync & Notifications")
    .platformToolbarTitleDisplayMode()
    .task { await cloud.refreshAccountStatus() }
  }

  // MARK: - iCloud

  /// Separate from background sync above: that one polls RSS feeds, this one
  /// mirrors playback progress, subscriptions and Up Next between devices —
  /// including the watch, which has no other source of data.
  @ViewBuilder
  private var iCloudSection: some View {
    Section("iCloud") {
      LabeledContent("Account") {
        accountText.foregroundStyle(accountColor)
      }

      activityRow("Last Download", cloud.lastImport)
      activityRow("Last Upload", cloud.lastExport)

      LabeledContent("Synced Items") {
        Text("\(progressRows.count + subscriptionRows.count + queueRows.count)")
          .foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder
  private func activityRow(
    _ title: LocalizedStringKey, _ activity: CloudSyncStatus.Activity?
  ) -> some View {
    LabeledContent(title) {
      if let activity {
        if activity.isRunning {
          Text("In progress…").foregroundStyle(.secondary)
        } else if activity.succeeded {
          Text(Formatters.formatDate(activity.ended ?? activity.started, time: .shortened))
            .foregroundStyle(.secondary)
        } else if let errorDescription = activity.errorDescription {
          Text(verbatim: errorDescription)
            .foregroundStyle(.red)
            .multilineTextAlignment(.trailing)
        } else {
          Text("Failed").foregroundStyle(.red)
        }
      } else {
        Text("—").foregroundStyle(.secondary)
      }
    }
  }

  /// `Text` rather than `String`: a String handed to `Text` is shown verbatim,
  /// so these would stay English in a localized build. The one genuinely
  /// dynamic case is explicitly verbatim.
  private var accountText: Text {
    switch cloud.account {
    case .available: Text("Signed in")
    case .noAccount: Text("Not signed in")
    case .restricted: Text("Restricted")
    case .temporarilyUnavailable: Text("Temporarily unavailable")
    case .couldNotDetermine(let reason): Text(verbatim: reason)
    case .unknown: Text("Checking…")
    }
  }

  private var accountColor: Color {
    switch cloud.account {
    case .available: .green
    case .unknown: .secondary
    default: .red
    }
  }

  @ViewBuilder
  private var notificationStatusText: some View {
    switch syncManager.notificationPermissionStatus {
    case .authorized:
      Text("Enabled").font(.caption).foregroundStyle(.green)
    case .denied:
      Text("Denied — enable in system Settings").font(.caption).foregroundStyle(.red)
    case .notDetermined:
      Text("Permission required").font(.caption).foregroundStyle(.orange)
    default:
      Text("Unknown").font(.caption).foregroundStyle(.secondary)
    }
  }
}

// MARK: - Downloads

struct DownloadSettingsScreen: View {
  private var syncManager: BackgroundSyncManager { .shared }

  @AppStorage(AutoDownloadPolicy.globalKey) private var autoDownloadPolicy = AutoDownloadPolicy.off.rawValue
  @AppStorage("allowCellularAutoDownload") private var allowCellularAutoDownload = false
  @AppStorage("allowAutoDownloadOnBattery") private var allowAutoDownloadOnBattery = false
  @AppStorage("episodeCacheLimit") private var episodeCacheLimit = 0
  @AppStorage("autoDeletePlayedEnabled") private var autoDeletePlayedEnabled = false

  private let cacheLimitOptions = [0, 5, 10, 25, 50]

  var body: some View {
    List {
      Section {
        AutoDownloadPolicyPicker(raw: $autoDownloadPolicy)
          .disabled(!syncManager.isBackgroundSyncEnabled)

        NavigationLink("Per Show", value: SettingsRoute.autoDownloadShows)
      } footer: {
        if syncManager.isBackgroundSyncEnabled {
          Text("Older auto-downloads are removed to keep only what you choose. Starred and manually downloaded episodes are never removed. Shows can choose their own under Per Show.")
        } else {
          Text("Turn on Background Sync to download new episodes automatically.")
        }
      }

      Section {
        Toggle("Use Cellular Data", isOn: $allowCellularAutoDownload)
        Toggle("Download on Battery", isOn: $allowAutoDownloadOnBattery)
      } header: {
        Text("When to Download")
      } footer: {
        Text("Off means auto-downloads wait for Wi-Fi and for a charger.")
      }

      Section {
        Picker("Keep at Most", selection: $episodeCacheLimit) {
          ForEach(cacheLimitOptions, id: \.self) { limit in
            if limit == 0 {
              Text("Unlimited").tag(limit)
            } else {
              Text("\(limit) episodes").tag(limit)
            }
          }
        }

        Toggle("Delete After Playing", isOn: $autoDeletePlayedEnabled)
      } header: {
        Text("Storage")
      } footer: {
        Text("Played episodes are removed a day after you finish them. Starred episodes are always kept.")
      }
    }
    .navigationTitle("Downloads")
    .platformToolbarTitleDisplayMode()
  }
}

/// The global auto-download policy, shared by the iOS and Mac settings.
/// Changing it removes auto-downloads the new window no longer covers.
struct AutoDownloadPolicyPicker: View {
  @Binding var raw: String

  var body: some View {
    Picker("Auto Download", selection: Binding(
      get: { AutoDownloadPolicy(rawValue: raw) },
      set: {
        raw = $0.rawValue
        DownloadManager.shared.pruneAutoDownloads()
        Task { await AutoDownloadCoordinator.shared.backfillAll() }
      }
    )) {
      ForEach(AutoDownloadPolicy.choices, id: \.self) { policy in
        Text(policy.displayName).tag(policy)
      }
    }
    #if os(iOS)
    .pickerStyle(.navigationLink)
    #endif
  }
}

// MARK: - Playback

struct PlaybackSettingsScreen: View {
  @Bindable var viewModel: SettingsViewModel

  private let playbackSpeeds: [Float] = Formatters.playbackSpeeds
  private let skipIntervalOptions: [Int] = [5, 10, 15, 20, 30, 45, 60]

  var body: some View {
    List {
      Section {
        Picker("Default Speed", selection: $viewModel.defaultPlaybackSpeed) {
          ForEach(playbackSpeeds, id: \.self) { speed in
            Text(Formatters.formatSpeed(speed)).tag(speed)
          }
        }
        .onChange(of: viewModel.defaultPlaybackSpeed) { _, newValue in
          viewModel.setDefaultPlaybackSpeed(newValue)
        }

        Toggle(isOn: Binding(
          get: { viewModel.autoPlayNextEpisode },
          set: { viewModel.setAutoPlayNextEpisode($0) }
        )) {
          Text("Play Next Automatically")
        }
      } footer: {
        Text("Playback continues from Up Next instead of stopping at the end of an episode.")
      }

      #if os(iOS)
      MusicSettingsSection()
      #endif

      Section {
        Picker("Skip Back", selection: Binding(
          get: { viewModel.skipBackwardInterval },
          set: { viewModel.setSkipBackwardInterval($0) }
        )) {
          ForEach(skipIntervalOptions, id: \.self) { seconds in
            Text("\(seconds)s").tag(seconds)
          }
        }

        Picker("Skip Forward", selection: Binding(
          get: { viewModel.skipForwardInterval },
          set: { viewModel.setSkipForwardInterval($0) }
        )) {
          ForEach(skipIntervalOptions, id: \.self) { seconds in
            Text("\(seconds)s").tag(seconds)
          }
        }
      } header: {
        Text("Skip Controls")
      } footer: {
        Text("Also applies to the Lock Screen and headphone controls.")
      }
    }
    .navigationTitle("Playback")
    .platformToolbarTitleDisplayMode()
  }
}

// MARK: - Transcripts

struct TranscriptSettingsScreen: View {
  @Bindable var viewModel: SettingsViewModel
  @Bindable private var subtitleSettings = SubtitleSettingsManager.shared

  var body: some View {
    List {
      Section {
        Picker("Engine", selection: Binding(
          get: { viewModel.selectedTranscriptEngine },
          set: { viewModel.setTranscriptEngine($0) }
        )) {
          ForEach(TranscriptEngine.allCases) { engine in
            Text(engine.displayName).tag(engine)
          }
        }

        Picker("Language", selection: $viewModel.selectedTranscriptLocale) {
          ForEach(SettingsViewModel.locales(for: viewModel.selectedTranscriptEngine)) { locale in
            Text(locale.displayName).tag(locale.id)
          }
        }
        .onChange(of: viewModel.selectedTranscriptLocale) { _, newValue in
          viewModel.setSelectedTranscriptLocale(newValue)
        }

        if viewModel.selectedTranscriptEngine == .appleSpeech {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text("Speech Model")
              transcriptStatusText
            }
            Spacer()
            transcriptActionButton
          }
        }
      } footer: {
        switch viewModel.selectedTranscriptEngine {
        case .whisper:
          Text("Whisper models download once and stay on device. Larger models are more accurate and slower.")
        case .yapServer:
          Text("Yap Server is a local HTTP service wrapping Apple Speech. No model download required.")
        case .appleSpeech:
          Text("Each podcast uses the language from its RSS feed; download the model for the languages you listen to.")
        }
      }

      if viewModel.selectedTranscriptEngine == .whisper {
        WhisperModelsSection()
      }

      if viewModel.selectedTranscriptEngine == .yapServer {
        YapServerSection()
      }

      Section {
        NavigationLink("Automatic Transcription", value: SettingsRoute.autoTranscription)

        NavigationLink("Names & Jargon", value: SettingsRoute.transcriptContext)
      } footer: {
        Text("Names & jargon per podcast bias recognition toward each show's vocabulary, and feed the same terms to AI analysis.")
      }

      Section {
        Toggle("Detect Music", isOn: $subtitleSettings.enableMusicDetection)

        if subtitleSettings.enableMusicDetection {
          Picker("Music Sensitivity", selection: $subtitleSettings.musicDetectionSensitivity) {
            ForEach(MusicDetectionSensitivity.allCases, id: \.self) { level in
              Text(level.displayName).tag(level)
            }
          }
        }

        Toggle("Split Long Audio", isOn: $subtitleSettings.splitLongAudio)
      } header: {
        Text("Advanced")
      } footer: {
        Text("Lines inside music are kept and marked ♪; hide them in a transcript's subtitle settings. Lower sensitivity catches fainter music. Splitting transcribes in parallel parts, which is faster than a single pass.")
      }
    }
    .navigationTitle("Transcripts")
    .platformToolbarTitleDisplayMode()
  }

  @ViewBuilder
  private var transcriptStatusText: some View {
    switch viewModel.transcriptModelStatus {
    case .checking:
      Text("Checking…").font(.caption).foregroundStyle(.secondary)
    case .notDownloaded:
      Text("Not installed").font(.caption).foregroundStyle(.orange)
    case .downloading(let progress):
      Text("Downloading \(Int(progress * 100))%").font(.caption).foregroundStyle(.tint)
    case .ready:
      Text("Ready").font(.caption).foregroundStyle(.green)
    case .error(let message):
      Text(message).font(.caption).foregroundStyle(.red).lineLimit(1)
    case .simulatorNotSupported:
      Text("Requires a physical device").font(.caption).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private var transcriptActionButton: some View {
    switch viewModel.transcriptModelStatus {
    case .checking:
      ProgressView().scaleEffect(0.8)
    case .notDownloaded, .error:
      Button("Download") { viewModel.downloadTranscriptModel() }
        .buttonStyle(.accentProminent)
        .controlSize(.small)
    case .downloading(let progress):
      HStack(spacing: 8) {
        ProgressView(value: progress).frame(width: 60)
        Button {
          viewModel.cancelTranscriptDownload()
        } label: {
          Label("Cancel Download", systemImage: "xmark.circle.fill")
            .labelStyle(.iconOnly)
            .foregroundStyle(.secondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
      }
    case .ready:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        .accessibilityHidden(true)
    case .simulatorNotSupported:
      Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
  }
}

// MARK: - Translation

struct TranslationSettingsScreen: View {
  @Bindable private var subtitleSettings = SubtitleSettingsManager.shared

  var body: some View {
    List {
      Section {
        Picker("Language", selection: $subtitleSettings.targetLanguage) {
          ForEach(TranslationTargetLanguage.allCases, id: \.self) { language in
            Text(language.displayName).tag(language)
          }
        }

        Toggle("Translate Automatically", isOn: $subtitleSettings.autoTranslateOnLoad)
      } footer: {
        Text("Target language for transcripts and episode descriptions. Translating automatically runs as soon as a transcript loads.")
      }

      Section {
        Picker("Quality", selection: $subtitleSettings.translationQuality) {
          Text("Fast").tag(TranslationQuality.fast)
          Text("Natural").tag(TranslationQuality.natural)
        }
      } footer: {
        Text("Fast translates long transcripts quickly with on-device models. Natural reads more fluently using Apple Intelligence, but takes much longer.")
      }
    }
    .navigationTitle("Translation")
    .platformToolbarTitleDisplayMode()
  }
}

// MARK: - Subscriptions

struct SubscriptionsSettingsScreen: View {
  let viewModel: SettingsViewModel
  @Environment(\.modelContext) private var modelContext

  @State private var showAddFeedSheet = false
  @State private var showOPMLImporter = false
  @State private var showImportInstructions = false
  @State private var opmlImportMessage: Text?

  var body: some View {
    List {
      Section {
        Button("Add RSS Feed") { showAddFeedSheet = true }
      }

      Section {
        Button("Import from Apple Podcasts") { showImportInstructions = true }

        Button {
          showOPMLImporter = true
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text("Import OPML File")
            if let opmlImportMessage {
              opmlImportMessage
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      } header: {
        Text("Import")
      } footer: {
        Text("Importing from Apple Podcasts uses a Shortcut. OPML import accepts a subscription export from any other podcast app.")
      }
    }
    .navigationTitle("Subscriptions")
    .platformToolbarTitleDisplayMode()
    .sheet(isPresented: $showAddFeedSheet) {
      AddFeedView(viewModel: viewModel, modelContext: modelContext) {
        showAddFeedSheet = false
      }
    }
    .sheet(isPresented: $showImportInstructions) {
      NavigationStack {
        ScrollView {
          ImportShortcutInstructionsView().padding()
        }
        // An inline title shares the bar with Done and truncates:
        // "Import from Apple Podcasts" became "Import from App…". The button
        // that opens this sheet already says what the import is, so the title
        // only has to name the source.
        .navigationTitle("Apple Podcasts")
        .platformToolbarTitleDisplayMode()
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { showImportInstructions = false }
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
    .fileImporter(
      isPresented: $showOPMLImporter,
      allowedContentTypes: [.xml, UTType(filenameExtension: "opml") ?? .xml],
      allowsMultipleSelection: false
    ) { result in
      handleOPMLImport(result)
    }
  }

  private func handleOPMLImport(_ result: Result<[URL], Error>) {
    switch result {
    case .failure(let error):
      opmlImportMessage = (error as NSError).code == NSUserCancelledError
        ? Text("Import cancelled")
        : Text(verbatim: error.localizedDescription)
    case .success(let urls):
      guard let fileURL = urls.first else { return }
      let accessing = fileURL.startAccessingSecurityScopedResource()
      defer { if accessing { fileURL.stopAccessingSecurityScopedResource() } }
      let data: Data
      do {
        data = try Data(contentsOf: fileURL)
      } catch {
        opmlImportMessage = Text(verbatim: error.localizedDescription)
        return
      }
      let feedURLs = OPMLParser.parse(data: data)
      guard !feedURLs.isEmpty else {
        opmlImportMessage = Text("No feeds found in file")
        return
      }
      opmlImportMessage = Text("Importing ^[\(feedURLs.count) podcast](inflect: true)…")
      let manager = PodcastImportManager.shared
      manager.setModelContext(modelContext)
      Task {
        await manager.importPodcasts(from: feedURLs)
        guard let results = manager.importResults else { return }
        opmlImportMessage = Text(
          "\(results.successful) added · \(results.skipped) already subscribed · \(results.failed) failed")
      }
    }
  }
}

// MARK: - Appearance

struct AppearanceSettingsScreen: View {
  let viewModel: SettingsViewModel

  @AppStorage(EpisodeRowAppearanceDefaults.edgeKey)
  private var playButtonEdge = EpisodeRowPlayButtonEdge.leading.rawValue
  @AppStorage(EpisodeRowAppearanceDefaults.sizeKey)
  private var playButtonSize = EpisodeRowPlayButtonSize.medium.rawValue

  @AppStorage(LibraryGridAppearanceDefaults.columnsKey)
  private var libraryGridColumns = LibraryGridColumns.two.rawValue

  @AppStorage(UpNextCardSize.storageKey)
  private var upNextCardSize = UpNextCardSize.standard.rawValue

  @AppStorage(JumpToPlayingCorner.storageKey)
  private var jumpToPlayingCorner = JumpToPlayingCorner.bottomTrailing.rawValue

  /// Empty = System Default. Stored here rather than read through the
  /// environment because this screen is the one place that writes it.
  @AppStorage(AppAccentColorDefaults.key) private var accentRaw = ""
  @AppStorage(AppThemeDefaults.key) private var themeRaw = AppTheme.system.rawValue

  #if os(iOS)
  /// nil is the primary icon. Other names are the Icon Composer files in the
  /// app target's Alternate App Icon Sets build setting.
  @State private var appIcon = UIApplication.shared.alternateIconName
  #endif

  private var accentColor: Color {
    AppAccentColorDefaults.decode(accentRaw) ?? .accentColor
  }

  // MARK: - Theme

  private var themeSection: some View {
    Section {
      Picker("Appearance", selection: $themeRaw) {
        ForEach(AppTheme.allCases) { theme in
          Label(theme.titleKey, systemImage: theme.systemImage).tag(theme.rawValue)
        }
      }
      #if os(iOS)
      .pickerStyle(.segmented)
      .labelsHidden()
      #endif
    } header: {
      Text("Appearance")
    } footer: {
      Text("System follows your device's Light/Dark setting.")
    }
  }

  // MARK: - App icon

  #if os(iOS)
  private var appIconSection: some View {
    Section("App Icon") {
      HStack(spacing: 28) {
        appIconOption("Illustration", preview: "IconIllustration", name: nil)
        appIconOption("Photo", preview: "IconPhoto", name: "dodo-real")
      }
      .padding(.vertical, 6)
    }
  }

  /// `preview` is an image exported from the icon's Icon Composer file: the
  /// system doesn't hand out the icon it renders.
  private func appIconOption(_ title: LocalizedStringKey, preview: String, name: String?) -> some View {
    let isSelected = appIcon == name
    return Button {
      selectAppIcon(name)
    } label: {
      VStack(spacing: 8) {
        Image(preview)
          .resizable()
          .scaledToFit()
          .frame(width: 64, height: 64)
          .padding(4)
          .overlay {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
              .strokeBorder(isSelected ? accentColor : .clear, lineWidth: 3)
          }
        Text(title)
          .font(.footnote)
          .fontWeight(isSelected ? .semibold : .regular)
          .foregroundStyle(isSelected ? .primary : .secondary)
      }
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func selectAppIcon(_ name: String?) {
    guard name != UIApplication.shared.alternateIconName else { return }
    appIcon = name
    Task {
      do {
        try await UIApplication.shared.setAlternateIconName(name)
      } catch {
        appIcon = UIApplication.shared.alternateIconName
      }
    }
  }
  #endif

  // MARK: - Accent

  private var accentSection: some View {
    Section {
      // Swatches first: one tap covers almost everyone, and the full picker
      // stays available underneath for anything else.
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 44, maximum: 44), spacing: 0)],
        alignment: .leading,
        spacing: 0
      ) {
        ForEach(AccentPreset.allCases) { preset in
          let isSelected = accentRaw == AppAccentColorDefaults.encode(preset.color)
          Button {
            accentRaw = AppAccentColorDefaults.encode(preset.color)
          } label: {
            Circle()
              .fill(preset.color)
              .frame(width: 28, height: 28)
              .overlay {
                if isSelected {
                  Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                }
              }
              .frame(width: 44, height: 44)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(preset.titleKey)
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
      }

      ColorPicker("Custom Colour", selection: Binding(
        get: { accentColor },
        set: { accentRaw = AppAccentColorDefaults.encode($0) }
      ), supportsOpacity: false)

      if !accentRaw.isEmpty {
        Button("Use System Default") { accentRaw = "" }
      }
    } header: {
      Text("Accent Colour")
    } footer: {
      Text("Tints buttons and controls throughout the app. System Default is monochrome — white on dark backgrounds, black on light.")
    }
  }

  var body: some View {
    List {
      themeSection
      accentSection
      #if os(iOS)
      appIconSection
      #endif

      Section {
        Toggle(isOn: Binding(
          get: { viewModel.showEpisodeArtwork },
          set: { viewModel.setShowEpisodeArtwork($0) }
        )) {
          Text("Episode Artwork")
        }
      } footer: {
        Text("Hiding artwork in episode lists reduces memory use.")
      }

      Section {
        Picker("Play Button", selection: $playButtonEdge) {
          ForEach(EpisodeRowPlayButtonEdge.allCases) { edge in
            Text(edge.titleKey).tag(edge.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif

        Picker("Play Button Size", selection: $playButtonSize) {
          ForEach(EpisodeRowPlayButtonSize.allCases) { size in
            Text(size.titleKey).tag(size.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif
      } header: {
        Text("Episode Rows")
      } footer: {
        Text("The ••• menu takes the opposite side. A larger play button is easier to hit while walking.")
      }

      Section {
        Picker("Card Size", selection: $upNextCardSize) {
          ForEach(UpNextCardSize.allCases) { size in
            Text(size.titleKey).tag(size.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.segmented)
        .labelsHidden()
        #endif
      } header: {
        Text("Card Size")
      } footer: {
        Text("For Up Next and the category rows on Home. Larger cards have bigger artwork and are easier to tap.")
      }

      Section {
        Picker("Jump to Playing Button", selection: $jumpToPlayingCorner) {
          ForEach(JumpToPlayingCorner.allCases) { corner in
            Text(corner.titleKey).tag(corner.rawValue)
          }
        }
      } header: {
        Text("Transcript")
      } footer: {
        Text("Where the button that scrolls back to the playing line sits.")
      }

      Section {
        Picker("Grid Columns", selection: $libraryGridColumns) {
          ForEach(LibraryGridColumns.allCases) { columns in
            Text(columns.titleKey).tag(columns.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.segmented)
        #endif
      } header: {
        Text("Library")
      } footer: {
        Text("More columns fit more shows on screen at once, at a smaller artwork size. Wide screens add extra columns.")
      }

      Section {
        Toggle(isOn: Binding(
          get: { viewModel.showTrendingEpisodes },
          set: { viewModel.setShowTrendingEpisodes($0) }
        )) {
          Text("Show Top Episodes")
        }
        HomeLengthPickers()
        NavigationLink {
          CategoryVisibilityScreen()
        } label: {
          LabeledContent("Categories") { CategoryShownCount() }
        }
      } header: {
        Text("Home Screen")
      } footer: {
        Text("Top Episodes and Popular Shows come from Apple's charts for your region. Longer charts take a moment more to load.")
      }
    }
    .navigationTitle("Appearance")
    .platformToolbarTitleDisplayMode()
  }
}

// MARK: - General

struct GeneralSettingsScreen: View {
  @Bindable var viewModel: SettingsViewModel
  @State private var showingRegions = false
  @State private var regions = DiscoveryRegions.shared
  @Bindable private var languageManager = LanguageManager.shared

  /// Flags of the ticked regions, or a count once there are too many to read
  /// at a glance in a settings row.
  private var regionSummary: Text {
    let flags = regions.enabledStorefronts.map(\.flag)
    return flags.count <= 4
      ? Text(verbatim: flags.joined())
      : Text("^[\(flags.count) region](inflect: true)")
  }

  var body: some View {
    List {
      Section {
        Picker("App Language", selection: $languageManager.appLanguage) {
          ForEach(LanguageManager.availableLanguages) { language in
            Text(language.title).tag(language.id)
          }
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif

        // A flat Picker over 174 storefronts was unusable, and most people
        // want two of them — the editor handles ticking, ordering and adding
        // by code.
        Button {
          showingRegions = true
        } label: {
          HStack {
            Text("Discovery Regions")
              .foregroundStyle(.primary)
            Spacer()
            regionSummary
              .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.tertiary)
              .accessibilityHidden(true)
          }
        }
      } footer: {
        Text("“System Default” follows your device language. Discovery Regions decides which countries' top podcasts Home offers.")
      }

      Section {
        LabeledContent(
          "Version",
          value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        )
      }

      #if DEBUG
      Section {
        NavigationLink("Shortcuts Debug", value: SettingsRoute.shortcutsDebug)
      } header: {
        Text("Debug")
      } footer: {
        Text("Validate the SaveAnalysisResultIntent App Intent and observe the notification flow.")
      }
      #endif
    }
    .navigationTitle("General")
    .sheet(isPresented: $showingRegions) {
      DiscoveryRegionsView()
    }
    .platformToolbarTitleDisplayMode()
  }
}
