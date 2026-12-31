import AVFoundation
import Foundation
import Testing
@testable import Buzz

struct DeviceTranscriptionStorageTests {
  @Test(arguments: [8000.0, 16000.0, 24000.0, 48000.0])
  func lowRateRecording(sampleRate: Double) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
    let file = try dictationAudioFile(url: url, format: format)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
    buffer.frameLength = 4096
    try file.write(from: buffer)
    #expect(file.length > 0)
  }

  @Test
  func configurationChangeRequiresRecoveryEvenAfterRestart() {
    let engine = AVAudioEngine()
    let continuity = DictationContinuity(engine: engine)
    #expect(!continuity.isPartial(running: true))
    #expect(continuity.isPartial(running: false))
    NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    #expect(continuity.isPartial(running: true))
  }

  @Test @MainActor
  func `Existing recordings survive backup exclusion`() throws {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: support) }
    let drafts = support.appendingPathComponent("bestie-transcripts", isDirectory: true)
    try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
    let audio = drafts.appendingPathComponent("saved.wav")
    let bytes = Data([1, 2, 3])
    try bytes.write(to: audio)
    let blocker = support.appendingPathComponent("composer-transcripts")
    try Data().write(to: blocker)
    try DeviceTranscriptionPlugin.excludeDraftsFromBackup(in: support, directory: "bestie-transcripts")
    #expect(try drafts.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    #expect(try Data(contentsOf: audio) == bytes)
    #expect(throws: (any Error).self) {
      try DeviceTranscriptionPlugin.excludeDraftsFromBackup(in: support, directory: "composer-transcripts")
    }
    try FileManager.default.removeItem(at: blocker)
    try DeviceTranscriptionPlugin.excludeDraftsFromBackup(in: support, directory: "composer-transcripts")
    let composer = support.appendingPathComponent("composer-transcripts", isDirectory: true)
    #expect(try composer.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
  }
}
