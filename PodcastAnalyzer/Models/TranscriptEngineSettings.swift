//
//  TranscriptEngineSettings.swift
//  PodcastAnalyzer
//
//  Models and manager for transcript engine selection (Apple Speech vs Whisper).
//

import Foundation
import OSLog

// MARK: - TranscriptEngine

/// Which engine to use for on-device transcription.
enum TranscriptEngine: String, CaseIterable, Identifiable {
    case appleSpeech = "apple_speech"
    case whisper = "whisper"
    case yapServer = "yap_server"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleSpeech: "Apple Speech"
        case .whisper: "Whisper (OpenAI)"
        case .yapServer: "Yap Server"
        }
    }

    var description: LocalizedStringResource {
        switch self {
        case .appleSpeech:
            "Built-in on-device speech recognition. Fast setup, no extra download required."
        case .whisper:
            "OpenAI Whisper via WhisperKit. Higher accuracy, especially for technical content and accents. Requires model download."
        case .yapServer:
            "Remote Apple Speech transcription via a local yap HTTP server. No model download required."
        }
    }

    var systemImage: String {
        switch self {
        case .appleSpeech: "waveform"
        case .whisper: "cpu"
        case .yapServer: "server.rack"
        }
    }

    enum Lane: Hashable { case onDevice, remote }

    var lane: Lane { self == .yapServer ? .remote : .onDevice }
}

// MARK: - WhisperModelVariant

/// Available Whisper model sizes with their tradeoffs.
enum WhisperModelVariant: String, CaseIterable, Identifiable {
    case tiny = "openai_whisper-tiny"
    case base = "openai_whisper-base"
    case small = "openai_whisper-small"
    case medium = "openai_whisper-medium"
    case largeV3Turbo = "openai_whisper-large-v3-turbo"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tiny: "Tiny"
        case .base: "Base"
        case .small: "Small"
        case .medium: "Medium"
        case .largeV3Turbo: "Large v3 Turbo"
        }
    }

    var approximateSize: String {
        switch self {
        case .tiny: "~75 MB"
        case .base: "~142 MB"
        case .small: "~466 MB"
        case .medium: "~1.5 GB"
        case .largeV3Turbo: "~1.6 GB"
        }
    }

    var accuracyNote: LocalizedStringResource {
        switch self {
        case .tiny: "Fastest, lowest accuracy"
        case .base: "Good balance for older devices"
        case .small: "Recommended — best accuracy/speed ratio"
        case .medium: "High accuracy, macOS recommended"
        case .largeV3Turbo: "Highest accuracy, Apple Silicon recommended"
        }
    }

    /// Whether this variant is suitable for the current platform.
    var isSuitableForCurrentPlatform: Bool {
        #if os(macOS)
        return true  // All models usable on macOS; large ones may be slow on Intel
        #else
        // On iOS, medium and large are impractical for most devices
        switch self {
        case .tiny, .base, .small: return true
        case .medium, .largeV3Turbo: return false
        }
        #endif
    }

    /// Default recommended model per platform.
    static var platformDefault: WhisperModelVariant {
        #if os(macOS)
        return .medium
        #else
        return .small
        #endif
    }
}

// MARK: - WhisperModelStatus

enum WhisperModelStatus: Equatable {
    case notDownloaded
    case downloading(progress: Double)
    case ready
    case error(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

// MARK: - WhisperModelManager

/// Manages WhisperKit model download, storage, and selection across the app.
@MainActor
@Observable
final class WhisperModelManager {
    static let shared = WhisperModelManager()

    var selectedModel: WhisperModelVariant = .platformDefault
    /// Per-variant download/readiness status.
    var modelStatuses: [WhisperModelVariant: WhisperModelStatus] = {
        var dict: [WhisperModelVariant: WhisperModelStatus] = [:]
        for variant in WhisperModelVariant.allCases { dict[variant] = .notDownloaded }
        return dict
    }()

    private var downloadTasks: [WhisperModelVariant: Task<Void, Never>] = [:]
    private let logger = Logger(subsystem: "com.podcast.analyzer", category: "WhisperModelManager")

    private enum Keys {
        static let selectedModel = "whisper_selected_model"
    }

    private init() {
        loadSelectedModel()
    }

    // MARK: - Persistence

    private func loadSelectedModel() {
        if let raw = UserDefaults.standard.string(forKey: Keys.selectedModel),
           let variant = WhisperModelVariant(rawValue: raw) {
            selectedModel = variant
        } else {
            selectedModel = .platformDefault
        }
    }

    func setSelectedModel(_ variant: WhisperModelVariant) {
        selectedModel = variant
        UserDefaults.standard.set(variant.rawValue, forKey: Keys.selectedModel)
        logger.info("Whisper selected model set to \(variant.rawValue)")
    }

    // MARK: - Model Status

    /// Checks which models are already downloaded on disk and updates statuses.
    func checkAllModelStatuses() {
        for variant in WhisperModelVariant.allCases where !status(for: variant).isDownloading {
            let exists = WhisperModelManager.modelExistsOnDisk(variant)
            modelStatuses[variant] = exists ? .ready : .notDownloaded
        }
    }

    func status(for variant: WhisperModelVariant) -> WhisperModelStatus {
        modelStatuses[variant] ?? .notDownloaded
    }

    // MARK: - Download

    func downloadModel(_ variant: WhisperModelVariant) {
        guard !(modelStatuses[variant]?.isDownloading ?? false) else { return }
        guard modelStatuses[variant] != .ready else { return }

        let previous = downloadTasks[variant]
        modelStatuses[variant] = .downloading(progress: 0)

        downloadTasks[variant] = Task { [weak self] in
            // A cancelled download deletes its folder as it unwinds; let it
            // finish before writing there again.
            await previous?.value
            guard let self else { return }
            do {
                try Task.checkCancellation()
                try await WhisperTranscriptService.downloadModel(
                    variant: variant,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard self?.status(for: variant).isDownloading == true else { return }
                            self?.modelStatuses[variant] = .downloading(progress: progress)
                        }
                    }
                )
                modelStatuses[variant] = .ready
                logger.info("Whisper model downloaded: \(variant.rawValue)")
            } catch {
                WhisperModelManager.deleteModelFromDisk(variant)
                // cancelDownload has already set the status.
                guard !Task.isCancelled else { return }
                modelStatuses[variant] = .error(error.localizedDescription)
                logger.error("Whisper model download failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancelDownload(_ variant: WhisperModelVariant) {
        downloadTasks[variant]?.cancel()
        if modelStatuses[variant]?.isDownloading ?? false {
            modelStatuses[variant] = .notDownloaded
        }
        logger.info("Cancelled Whisper model download: \(variant.rawValue)")
    }

    func deleteModel(_ variant: WhisperModelVariant) {
        WhisperModelManager.deleteModelFromDisk(variant)
        modelStatuses[variant] = .notDownloaded
        logger.info("Deleted Whisper model: \(variant.rawValue)")
    }

    // MARK: - Disk Helpers

    /// WhisperKit's HubApi stores models in `~/Documents/huggingface/models/argmaxinc/whisperkit-coreml/`.
    nonisolated static func modelDirectory(for variant: WhisperModelVariant) -> URL {
        let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsDir
            .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
            .appendingPathComponent(variant.rawValue)
    }

    /// Present while a download is under way, so a quit mid-way doesn't leave
    /// a partial folder that reads as a model. Marking the unfinished rather than
    /// the finished keeps models downloaded before the marker existed.
    nonisolated static func incompleteMarker(for directory: URL) -> URL {
        directory.appendingPathExtension("incomplete")
    }

    static func isModelComplete(at directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.path)
            && !FileManager.default.fileExists(atPath: incompleteMarker(for: directory).path)
    }

    static func modelExistsOnDisk(_ variant: WhisperModelVariant) -> Bool {
        isModelComplete(at: modelDirectory(for: variant))
    }

    static func deleteModelFromDisk(_ variant: WhisperModelVariant) {
        let directory = modelDirectory(for: variant)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: incompleteMarker(for: directory))
    }

    static func modelSizeOnDisk(_ variant: WhisperModelVariant) -> Int64 {
        let modelDir = modelDirectory(for: variant)
        guard let enumerator = FileManager.default.enumerator(
            at: modelDir,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}

// MARK: - YapServerSettings

/// Persists connection settings for the local yap transcription server.
@MainActor
@Observable
final class YapServerSettings {
    static let shared = YapServerSettings()

    var serverURL: String = "http://127.0.0.1:8080"
    var apiKey: String = ""

    private enum Keys {
        static let serverURL = "yap_server_url"
        static let apiKey = "yap_server_api_key"
    }

    private init() {
        if let saved = UserDefaults.standard.string(forKey: Keys.serverURL), !saved.isEmpty {
            serverURL = saved
        }
        apiKey = UserDefaults.standard.string(forKey: Keys.apiKey) ?? ""
    }

    func save() {
        UserDefaults.standard.set(serverURL, forKey: Keys.serverURL)
        UserDefaults.standard.set(apiKey, forKey: Keys.apiKey)
    }

}
