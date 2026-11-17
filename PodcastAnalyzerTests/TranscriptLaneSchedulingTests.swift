//
//  TranscriptLaneSchedulingTests.swift
//  PodcastAnalyzerTests
//
//  On-device jobs share the process-wide recognizer cap, so only one runs at a
//  time; remote (Yap) jobs run beside it in their own lane.
//

import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Transcript lane scheduling")
struct TranscriptLaneSchedulingTests {

    @Test("A second on-device job waits for the first")
    func onDeviceRunsOneAtATime() {
        #expect(TranscriptManager.nextRunnable(pending: [.onDevice, .onDevice], running: []) == 0)
        #expect(TranscriptManager.nextRunnable(pending: [.onDevice], running: [.onDevice]) == nil)
    }

    @Test("A remote job skips past a waiting on-device job")
    func remoteSkipsBlockedOnDevice() {
        #expect(TranscriptManager.nextRunnable(pending: [.onDevice, .remote], running: [.onDevice]) == 1)
    }

    @Test("Remote jobs run two at a time")
    func remoteRunsTwo() {
        #expect(TranscriptManager.nextRunnable(pending: [.remote], running: [.remote]) == 0)
        #expect(TranscriptManager.nextRunnable(pending: [.remote], running: [.remote, .remote]) == nil)
    }

    @Test("Engines map to the lane of the resource they use")
    func engineLanes() {
        #expect(TranscriptEngine.appleSpeech.lane == .onDevice)
        #expect(TranscriptEngine.whisper.lane == .onDevice)
        #expect(TranscriptEngine.yapServer.lane == .remote)
    }
}
