//
//  TranscriptService.swift
//  PodcastAnalyzer
//
//  Core actor: initialization, model installation, lifecycle.
//  Transcription methods are in TranscriptService+Audio.swift,
//  TranscriptService+Progress.swift, and TranscriptService+Chunked.swift.
//

import Foundation
import OSLog
import Speech
import AVFoundation

@available(iOS 26.0, *)
public actor TranscriptService {

  // MARK: - Properties

  nonisolated let logger = Logger(subsystem: "com.podcast.analyzer", category: "TranscriptService")

  var censor: Bool
  var needsAudioTimeRange: Bool
  var targetLocale: Locale

  /// Per-podcast bias phrases (proper nouns / jargon) attached to the analyzer
  /// via `AnalysisContext` so on-device recognition spells host/guest names and
  /// recurring terms correctly. Sourced from the show's Transcription Context
  /// vocabulary — separate from the AI "Show Format" hint.
  let contextualStrings: [String]

  var transcriber: SpeechTranscriber?
  var analyzer: SpeechAnalyzer?
  var assetSetupError: Error?

  // MARK: - Locale helpers

  /// Whether the target locale is CJK (Chinese, Japanese, Korean).
  var isCJKLocale: Bool {
    let lang = targetLocale.language.languageCode?.identifier ?? ""
    return ["zh", "ja", "ko"].contains(lang)
  }

  /// Max characters per subtitle segment.
  /// CJK: 14 chars, Latin: 40 chars.
  var defaultMaxLength: Int {
    isCJKLocale ? 14 : 40
  }

  // MARK: - Init

  /// Creates a TranscriptService for the given podcast language code (e.g. "zh-tw", "en-us").
  public init(
    language: String,
    censor: Bool = false,
    needsAudioTimeRange: Bool = true,
    contextualStrings: [String] = []
  ) {
    self.censor = censor
    self.needsAudioTimeRange = needsAudioTimeRange
    self.targetLocale = TranscriptLocaleResolver.locale(fromPodcastLanguage: language)
    self.contextualStrings = contextualStrings
  }

  /// Convenience passthrough kept for callers that already resolved the locale.
  public static func locale(fromPodcastLanguage languageCode: String) -> Locale {
    TranscriptLocaleResolver.locale(fromPodcastLanguage: languageCode)
  }

  // MARK: - Asset setup

  /// Starts asset installation and streams progress (0.0 – 1.0).
  public func setupAndInstallAssets() -> AsyncStream<Double> {
    let (stream, continuation) = AsyncStream.makeStream(of: Double.self)
    let setupTask = Task { await self.setupAndInstallAssetsInternal(continuation: continuation) }
    continuation.onTermination = { _ in setupTask.cancel() }
    return stream
  }

  private func setupAndInstallAssetsInternal(continuation: AsyncStream<Double>.Continuation) async {
    // Resolve to the Speech framework's actual supported locale rather than
    // trusting our own guess. This corrects mismatched region defaults
    // (e.g. a bare "zh" tag) and script-subtag locales the resolver can't
    // reliably map itself — Apple's own equivalence table is authoritative.
    if let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: targetLocale) {
      if resolved.identifier(.bcp47) != targetLocale.identifier(.bcp47) {
        logger.notice(
          "Resolved locale \(self.targetLocale.identifier(.bcp47), privacy: .public) -> \(resolved.identifier(.bcp47), privacy: .public)"
        )
      }
      targetLocale = resolved
    } else {
      logger.error(
        "No supported Speech locale equivalent to \(self.targetLocale.identifier(.bcp47), privacy: .public); proceeding unresolved"
      )
    }

    var attributeOptions: Set<SpeechTranscriber.ResultAttributeOption> = [.transcriptionConfidence]
    if needsAudioTimeRange { attributeOptions.insert(.audioTimeRange) }

    let newTranscriber = SpeechTranscriber(
      locale: targetLocale,
      transcriptionOptions: censor ? [.etiquetteReplacements] : [],
      reportingOptions: [],
      attributeOptions: attributeOptions
    )
    self.transcriber = newTranscriber

    do {
      try await reserveTargetLocale()
    } catch {
      logger.error("Failed to reserve locale: \(error.localizedDescription, privacy: .public)")
      self.assetSetupError = error
    }

    let modules: [any SpeechModule] = [newTranscriber]
    let installed = await Set(SpeechTranscriber.installedLocales)
    logger.notice("Installed locales: \(installed.map { $0.identifier }.joined(separator: ", "), privacy: .public)")

    if installed.map({ $0.identifier(.bcp47) }).contains(targetLocale.identifier(.bcp47)) {
      self.analyzer = await makeConfiguredAnalyzer(modules: modules)
      assert(self.analyzer != nil, "Analyzer should be set before finishing")
      continuation.yield(1.0)
      continuation.finish()
      return
    }

    do {
      if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
        let pollingTask = Task {
          while !request.progress.isFinished && !Task.isCancelled {
            continuation.yield(request.progress.fractionCompleted)
            try? await Task.sleep(for: .milliseconds(100))
          }
        }
        continuation.onTermination = { _ in pollingTask.cancel() }
        try await request.downloadAndInstall()
        continuation.yield(1.0)
      }
    } catch {
      logger.error("Asset setup failed: \(error.localizedDescription, privacy: .public)")
      self.assetSetupError = error
    }

    self.analyzer = await makeConfiguredAnalyzer(modules: modules)
    assert(self.analyzer != nil, "Analyzer should be set before finishing")
    continuation.finish()
  }

  // MARK: - Lifecycle queries

  /// Returns `true` if the Speech model for the target locale is installed.
  public func isModelReady() async -> Bool {
    let installed = await Set(SpeechTranscriber.installedLocales)
    return installed.map({ $0.identifier(.bcp47) }).contains(targetLocale.identifier(.bcp47))
  }

  /// Returns `true` if both transcriber and analyzer are initialized.
  public func isInitialized() async -> Bool {
    transcriber != nil && analyzer != nil
  }

  /// Returns any error that occurred during asset setup.
  public func getSetupError() -> Error? {
    assetSetupError
  }

  // MARK: - Internal helpers

  /// Reserves the target locale, leaving other reservations alone: another job
  /// or the Settings model download may be using them.
  func reserveTargetLocale() async throws {
    let reserved = await AssetInventory.reservedLocales
    let target = targetLocale.identifier(.bcp47)
    guard !reserved.contains(where: { $0.identifier(.bcp47) == target }) else { return }
    // ponytail: frees an arbitrary locale at the cap; safe while the on-device
    // lane runs one job. Track in-use locales if that lane ever widens.
    if reserved.count >= AssetInventory.maximumReservedLocales, let evicted = reserved.first {
      await AssetInventory.release(reservedLocale: evicted)
    }
    do {
      try await AssetInventory.reserve(locale: targetLocale)
    } catch {
      logger.error("Failed to reserve locale: \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }

  // MARK: - Analyzer configuration

  /// Creates the analyzer and, when contextual strings are present, attaches an
  /// `AnalysisContext` so recognition is biased toward this show's proper nouns
  /// and jargon. Called wherever the analyzer is (re)created during setup.
  private func makeConfiguredAnalyzer(modules: [any SpeechModule]) async -> SpeechAnalyzer {
    let analyzer = SpeechAnalyzer(modules: modules)
    if !contextualStrings.isEmpty {
      let context = AnalysisContext()
      context.contextualStrings = [.general: contextualStrings]
      do {
        try await analyzer.setContext(context)
        logger.info("Applied \(self.contextualStrings.count, privacy: .public) contextual strings to analyzer")
      } catch {
        logger.error("Failed to apply contextual strings: \(error.localizedDescription, privacy: .public)")
      }
    }
    return analyzer
  }

  /// Builds the bias-phrase list for a podcast from the show title plus its
  /// user-curated Transcription Context vocabulary (proper nouns / jargon).
  /// Trims, drops sentence-length fragments, dedupes, and caps the list so the
  /// bias stays focused.
  public static func buildContextualStrings(
    podcastTitle: String,
    terms: [String],
    hostNames: [String] = []
  ) -> [String] {
    var phrases: [String] = []
    let title = podcastTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty { phrases.append(title) }
    // Hosts first: they are said in every episode, so they are the names the
    // recognizer has the most chances to get wrong.
    phrases.append(contentsOf: hostNames
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && $0.count <= 60 })
    phrases.append(contentsOf: terms
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && $0.count <= 60 })
    var seen = Set<String>()
    return Array(phrases.filter { seen.insert($0.lowercased()).inserted }.prefix(100))
  }

  /// Downloads remote URLs to a temp file; returns local URLs unchanged.
  func resolveAudioURL(_ url: URL) async throws -> URL {
    if url.isFileURL { return url }
    let (tempFileURL, _) = try await URLSession.shared.download(from: url)
    return tempFileURL
  }
}
