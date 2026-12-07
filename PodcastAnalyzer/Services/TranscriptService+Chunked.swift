//
//  TranscriptService+Chunked.swift
//  PodcastAnalyzer
//
//  Parallel chunk processing for long audio (≥ 1 minute).
//

import AVFoundation
import Foundation
import OSLog

extension TranscriptService {

  // TODO: split chunk planning, the parallel transcribe and the stitch step.
  /// Transcribes audio using parallel chunks for files ≥ 1 minute.
  /// Falls back to sequential ``audioToSRTWithProgress(inputFile:maxLength:)`` for shorter audio.
  public func audioToSRTChunkedWithProgress( // swiftlint:disable:this function_body_length
    inputFile: URL,
    maxLength: Int? = nil,
    chunkDuration: TimeInterval = 300
  ) -> AsyncThrowingStream<TranscriptionProgress, Error> {
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptionProgress.self)
    let task = Task.detached(priority: .userInitiated) { [weak self] in
      guard let self else { continuation.finish(); return }
      do {
        let locale = await self.targetLocale
        let censor = await self.censor
        let isCJK = await self.isCJKLocale
        let defaultMaxLen = await self.defaultMaxLength
        let contextualStrings = self.contextualStrings
        let effectiveMaxLength = maxLength ?? defaultMaxLen

        let audioURL = try await self.resolveAudioURL(inputFile)
        let audioFile = try AVAudioFile(forReading: audioURL)
        let sampleRate = audioFile.processingFormat.sampleRate
        let audioFileDuration: TimeInterval =
          sampleRate > 0 ? Double(audioFile.length) / sampleRate : 0

        guard audioFileDuration.isFinite && audioFileDuration > 0 else {
          throw NSError(
            domain: "TranscriptService", code: 12,
            userInfo: [NSLocalizedDescriptionKey: "Invalid audio file duration"])
        }

        self.logger.notice("Audio duration: \(audioFileDuration, privacy: .public)s — evaluating chunked vs sequential")

        if audioFileDuration < 60 {
          self.logger.info("Audio < 1 min, using sequential processing")
          for try await progress in await self.audioToSRTWithProgress(
            inputFile: inputFile, maxLength: maxLength
          ) {
            continuation.yield(progress)
          }
          continuation.finish()
          return
        }

        continuation.yield(TranscriptionProgress(
          progress: 0.0, currentTimeSeconds: 0,
          totalDurationSeconds: audioFileDuration, isComplete: false, srtContent: nil,
          phase: .preparing
        ))

        // Detect music in parallel with chunk export when the global toggle
        // is on. SoundAnalysis is read-only, AVAssetExportSession writes to
        // temp files — they don't contend for the same resource. Music
        // detection typically finishes well before transcription, so the
        // overlap is essentially free.
        let musicDetectionEnabled = await SubtitleSettingsManager.shared.enableMusicDetection
        let musicDetectionConfidence = await SubtitleSettingsManager.shared
          .musicDetectionSensitivity.minimumConfidence
        async let musicRangesTask = Self.detectMusicIfEnabled(
          audioURL: audioURL,
          enabled: musicDetectionEnabled,
          minimumConfidence: musicDetectionConfidence
        )

        // Splitting: exporting the file into overlapping chunks can take a
        // third of the whole job on a long episode, so it's its own step and
        // fills the first part of the bar. Left at 0% it looked stuck, and the
        // system ended the background task.
        let splittingShare = 0.25
        continuation.yield(TranscriptionProgress(
          progress: 0.0, currentTimeSeconds: 0,
          totalDurationSeconds: audioFileDuration, isComplete: false, srtContent: nil,
          phase: .splitting
        ))

        self.logger.info("Exporting audio chunks (chunkDuration: \(chunkDuration, privacy: .public)s)")
        let overlap: TimeInterval = 2.0
        let chunks = try await ChunkedTranscriptionService.exportAudioChunks(
          from: audioURL, totalDuration: audioFileDuration,
          chunkDuration: chunkDuration, overlap: overlap,
          onProgress: { exported in
            continuation.yield(TranscriptionProgress(
              progress: exported * splittingShare, currentTimeSeconds: 0,
              totalDurationSeconds: audioFileDuration, isComplete: false, srtContent: nil,
              phase: .splitting
            ))
          }
        )
        self.logger.notice("Exported \(chunks.count, privacy: .public) chunks")
        defer { ChunkedTranscriptionService.cleanupTempFiles(chunks) }

        // Announce the part count as soon as it's known so the UI can show
        // "split into N parts" before per-chunk progress starts arriving.
        continuation.yield(TranscriptionProgress(
          progress: splittingShare, currentTimeSeconds: 0,
          totalDurationSeconds: audioFileDuration, isComplete: false, srtContent: nil,
          totalParts: chunks.count, completedParts: 0, phase: .transcribing
        ))

        // Apple Speech allows ~2 running recognizers per process, so this job
        // takes both; TranscriptManager.laneWidth runs one on-device job at a time.
        let maxConcurrent = 2
        let progressTracker = ChunkProgressTracker(totalChunks: chunks.count)

        let allChunkResults: [[ChunkedTranscriptionService.ChunkSegment]] =
          try await withThrowingTaskGroup(
            of: (Int, [ChunkedTranscriptionService.ChunkSegment]).self
          ) { group in
            var results = [[ChunkedTranscriptionService.ChunkSegment]](
              repeating: [], count: chunks.count)
            var launched = 0

            // Shared launcher for the initial batch and the refill loop below.
            func launch(
              _ chunk: ChunkedTranscriptionService.AudioChunk,
              in group: inout ThrowingTaskGroup<
                (Int, [ChunkedTranscriptionService.ChunkSegment]), Error
              >
            ) {
              let chunkIndex = chunk.index
              group.addTask {
                let segments = try await ChunkedTranscriptionService.transcribeChunkParallel(
                  chunk: chunk, locale: locale, censor: censor, isCJK: isCJK,
                  maxSegmentLength: effectiveMaxLength,
                  contextualStrings: contextualStrings,
                  onProgress: { chunkProgress in
                    let (overall, completed) = progressTracker.updateProgress(
                      chunkIndex: chunkIndex, progress: chunkProgress)
                    continuation.yield(TranscriptionProgress(
                      progress: min(splittingShare + (1 - splittingShare) * overall, 0.99),
                      currentTimeSeconds: overall * audioFileDuration,
                      totalDurationSeconds: audioFileDuration,
                      isComplete: false, srtContent: nil,
                      totalParts: chunks.count, completedParts: completed
                    ))
                  }
                )
                return (chunkIndex, segments)
              }
              launched += 1
            }

            for i in 0..<min(maxConcurrent, chunks.count) {
              launch(chunks[i], in: &group)
            }

            for try await (chunkIndex, segments) in group {
              results[chunkIndex] = segments
              if launched < chunks.count {
                launch(chunks[launched], in: &group)
              }
            }
            return results
          }

        // Merging: stitch overlapping chunk results, splice music markers,
        // and format — the last real step before the transcript is ready.
        continuation.yield(TranscriptionProgress(
          progress: 0.99, currentTimeSeconds: audioFileDuration,
          totalDurationSeconds: audioFileDuration, isComplete: false, srtContent: nil,
          totalParts: chunks.count, completedParts: chunks.count, phase: .merging
        ))

        let mergedSegments = ChunkedTranscriptionService.mergeChunkSegments(
          allChunkResults, chunks: chunks)

        // Await the music-detection result (started in parallel above) and
        // mark the transcribed segments that fall inside detected music.
        let musicRanges = await musicRangesTask
        if !musicRanges.isEmpty {
          self.logger.info("Detected \(musicRanges.count, privacy: .public) music range(s); annotating SRT")
        }
        let annotatedSegments = ChunkedTranscriptionService.annotateMusicSegments(
          speechSegments: mergedSegments,
          musicRanges: musicRanges
        )

        guard !annotatedSegments.isEmpty else {
          throw NSError(
            domain: "TranscriptService", code: 3,
            userInfo: [NSLocalizedDescriptionKey:
              "Transcription produced no content. The audio may be silent or in an unsupported format."])
        }

        let srtContent = SRTFormatter.format(chunkSegments: annotatedSegments)

        continuation.yield(TranscriptionProgress(
          progress: 1.0, currentTimeSeconds: audioFileDuration,
          totalDurationSeconds: audioFileDuration, isComplete: true, srtContent: srtContent,
          totalParts: chunks.count, completedParts: chunks.count
        ))
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  /// Runs `MusicDetectionService.detectMusicRanges` only when the global
  /// setting is enabled. Lets the caller use a single `async let` regardless
  /// of the toggle state.
  private static func detectMusicIfEnabled(
    audioURL: URL,
    enabled: Bool,
    minimumConfidence: Double
  ) async -> [MusicDetectionService.TimeRange] {
    guard enabled else { return [] }
    return await MusicDetectionService.detectMusicRanges(
      in: audioURL,
      minimumConfidence: minimumConfidence
    )
  }
}
