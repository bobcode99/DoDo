//
//  PodcastServiceError.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2025/12/17.
//

import Foundation

public enum PodcastServiceError: Error, LocalizedError {
  case invalidURL
  case notRSS
  case parsingFailed(Error)
  /// The server answered with a failure status instead of the feed.
  case httpStatus(Int)

  public var errorDescription: String? {
    switch self {
    case .invalidURL: return "The URL is malformed."
    case .notRSS: return "The feed is not an RSS feed."
    case .parsingFailed(let e): return "Parsing failed: \(e.localizedDescription)"
    case .httpStatus(let code): return "The server answered with HTTP \(code)."
    }
  }
}
