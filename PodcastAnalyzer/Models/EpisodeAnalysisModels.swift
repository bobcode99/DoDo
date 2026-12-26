//
//  EpisodeAnalysisModels.swift
//  PodcastAnalyzer
//
//  Models for AI-powered episode analysis. Cloud (BYOK) only: full transcript
//  analysis via the user's own API key.
//

import Foundation

// MARK: - Analysis State

/// Represents the state of AI analysis (works for both on-device and cloud)
enum AnalysisState: Equatable {
    case idle
    case analyzing(progress: Double, message: String)
    case completed
    case error(String)

    /// Convenience initializer
    static func analyzing(progress: Double) -> AnalysisState {
        .analyzing(progress: progress, message: "Analyzing...")
    }

    /// Get the progress value if in analyzing state
    var progress: Double? {
        if case .analyzing(let progress, _) = self {
            return progress
        }
        return nil
    }

    /// Get the message if in analyzing state
    var analysisMessage: String? {
        if case .analyzing(_, let message) = self {
            return message
        }
        return nil
    }

    /// Check if currently analyzing
    var isAnalyzing: Bool {
        if case .analyzing = self {
            return true
        }
        return false
    }
}

// MARK: - Cloud Analysis Tab Selection

/// Tabs available for cloud-based transcript analysis
enum CloudAnalysisTab: String, CaseIterable, Identifiable {
    case analysis = "Analysis"
    case askQuestion = "Ask"

    var id: String { rawValue }

    var displayName: LocalizedStringResource {
        switch self {
        case .analysis: return "Analysis"
        case .askQuestion: return "Ask"
        }
    }
}

/// The high, medium or low a model answers with, which is stored in English.
nonisolated enum ModelRating {
    static func title(_ raw: String) -> String {
        switch raw.lowercased() {
        case "high": .appLocalizedNonisolated("High")
        case "medium": .appLocalizedNonisolated("Medium")
        case "low": .appLocalizedNonisolated("Low")
        default: raw.capitalized
        }
    }
}

// MARK: - Cached Analysis Results

/// Container for cached cloud analysis results
struct CachedCloudAnalysis {
    var analysis: CloudAnalysisResult?
    var questionAnswers: [CloudQAResult] = []
}
