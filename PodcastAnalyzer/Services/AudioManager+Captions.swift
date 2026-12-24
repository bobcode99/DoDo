import AVFoundation
import Foundation
import OSLog

extension AudioManager {
  func loadCaptions(episode: PlaybackEpisode) {
    captionSegments = []
    currentCaption = ""
    guard let srtContent = TranscriptStore.shared.loadSRT(
      episodeTitle: episode.title, podcastTitle: episode.podcastTitle
    ) else { return }
    let segments = parseSRT(srtContent)
    captionSegments = segments
    logger.info("Loaded \(segments.count) caption segments")
  }

  private func parseSRT(_ srtContent: String) -> [CaptionSegment] {
    var segments: [CaptionSegment] = []

    let normalizedText = srtContent.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)

    guard let regex = Self.srtRegex else {
      logger.error("SRT regex not available")
      return segments
    }

    let nsText = normalizedText as NSString
    let matches = regex.matches(
      in: normalizedText, options: [], range: NSRange(location: 0, length: nsText.length))

    for (index, match) in matches.enumerated() {
      guard match.numberOfRanges >= 4 else { continue }

      let startTimeRange = match.range(at: 2)
      let endTimeRange = match.range(at: 3)

      guard startTimeRange.location != NSNotFound,
        endTimeRange.location != NSNotFound
      else { continue }

      let startTimeStr = nsText.substring(with: startTimeRange)
      let endTimeStr = nsText.substring(with: endTimeRange)

      guard let startTime = parseTimeString(startTimeStr),
        let endTime = parseTimeString(endTimeStr)
      else { continue }

      let textStart = match.range.location + match.range.length
      let textEnd: Int
      if index + 1 < matches.count {
        textEnd = matches[index + 1].range.location
      } else {
        textEnd = nsText.length
      }

      guard textStart < textEnd else { continue }

      let textRange = NSRange(location: textStart, length: textEnd - textStart)
      let text = nsText.substring(with: textRange)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\n", with: " ")

      guard !text.isEmpty else { continue }

      segments.append(
        CaptionSegment(
          startTime: startTime,
          endTime: endTime,
          text: text
        ))
    }

    return segments
  }

  private func parseTimeString(_ timeString: String) -> TimeInterval? {
    let components = timeString.replacingOccurrences(of: ",", with: ".").components(
      separatedBy: ":")
    guard components.count == 3 else { return nil }

    guard let hours = Double(components[0]),
      let minutes = Double(components[1]),
      let seconds = Double(components[2])
    else {
      return nil
    }

    return hours * 3600 + minutes * 60 + seconds
  }

  func updateCurrentCaption() {
    guard !captionSegments.isEmpty else {
      if !currentCaption.isEmpty { currentCaption = "" }
      return
    }

    let time = currentTime
    var low = 0
    var high = captionSegments.count - 1
    var foundText = ""

    while low <= high {
      let mid = (low + high) / 2
      let segment = captionSegments[mid]

      if time < segment.startTime {
        high = mid - 1
      } else if time > segment.endTime {
        low = mid + 1
      } else {
        foundText = segment.text
        break
      }
    }

    if currentCaption != foundText {
      currentCaption = foundText
    }
  }
}

struct CaptionSegment: Identifiable, Sendable {
  let id = UUID()
  let startTime: TimeInterval
  let endTime: TimeInterval
  let text: String
}
