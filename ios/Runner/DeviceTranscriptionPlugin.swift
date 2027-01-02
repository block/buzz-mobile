import AVFoundation
import Flutter
import Speech

/// Use finalized live speech when complete, keeping file recognition for recovery.
@MainActor
final class DeviceTranscriptionPlugin {
  private var capture: LiveCapture?
  private var configuringAudio = false
  private let channel: FlutterMethodChannel
  private var operation: Task<Void, Never>?
  private var owner: String?
  private var cancelAnalysis: (() -> Void)?

  /// Applies to new and existing durable drafts before Flutter opens their journal.
  static func excludeDraftsFromBackup(in support: URL, directory name: String) throws {
    var drafts = support.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try drafts.setResourceValues(values)
  }

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "buzz/transcription", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      if call.method == "isAvailable" {
        guard #available(iOS 26.0, *) else { reply(false); return }
        Task { reply(await Self.supportedLocale() != nil) }
        return
      }
      guard let self, let args = call.arguments as? [String: Any],
        let id = args["id"] as? String else {
        reply(FlutterError(code: "arguments", message: "Invalid transcription request.", details: nil))
        return
      }
      if call.method == "beginLive" {
        guard #available(iOS 26, *), capture == nil, !configuringAudio,
          let path = args["path"] as? String else {
          reply(FlutterError(code: "busy", message: "Recording unavailable", details: nil))
          return
        }
        // Activating the audio session and starting the engine can block the
        // platform thread for the entire keyboard dismissal.
        configuringAudio = true
        let emit: @MainActor @Sendable (Any) -> Void = { [weak self] value in
          guard let self, self.capture?.id == id else { return }
          self.channel.invokeMethod("preview", arguments: ["id": id, "value": value])
        }
        Task { [self] in
          defer { self.configuringAudio = false }
          do {
            self.capture = try await Task.detached(priority: .userInitiated) {
              let live = LiveCapture(id: id, url: URL(fileURLWithPath: path))
              do {
                try live.start(emit: emit)
                return live
              } catch {
                live.end(discard: true)
                throw error
              }
            }.value
            reply(nil)
            // A stopped engine produces no more audio callbacks. Check outside
            // the tap, including when a route change leaves the engine silent.
            Task { [weak self] in
              while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
                guard let self, let live = self.capture, live.id == id else { return }
                if live.detectInterruption() {
                  self.channel.invokeMethod("interrupted", arguments: ["id": id])
                  return
                }
              }
            }
          } catch {
            reply(FlutterError(code: "capture", message: error.localizedDescription, details: nil))
          }
        }
        return
      }
      if call.method == "endLive" {
        guard let live = capture, live.id == id else {
          reply(FlutterError(code: "inactive", message: "Recording ended", details: nil))
          return
        }
        capture = nil
        live.end(discard: args["discard"] as? Bool == true)
        if args["discard"] as? Bool == true {
          reply(nil)
        } else if live.failed {
          // Hand the readable prefix to the recovery journal, never to direct Send.
          reply(["path": live.url.path, "partial": true])
        } else {
          Task {
            var result = ["path": live.url.path]
            result["text"] = await live.finalText()
            reply(result)
          }
        }
        return
      }
      if call.method == "cancel" {
        if owner == id {
          let task = operation
          let cancel = cancelAnalysis
          owner = nil
          operation = nil
          cancelAnalysis = nil
          task?.cancel()
          cancel?()
        }
        reply(nil)
        return
      }
      if call.method == "storageDirectory" {
        guard let name = args["directory"] as? String,
          name == "bestie-transcripts" || name == "composer-transcripts" else {
          reply(FlutterError(code: "arguments", message: "Invalid transcription request.", details: nil))
          return
        }
        do {
          let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
          try Self.excludeDraftsFromBackup(in: support, directory: name)
          reply(support.path)
        } catch {
          reply(FlutterError(code: "storage_failed", message: error.localizedDescription, details: nil))
        }
        return
      }
      guard call.method == "prepare" || call.method == "transcribe" else {
        reply(FlutterMethodNotImplemented); return
      }
      guard #available(iOS 26.0, *) else {
        reply(FlutterError(code: "unavailable", message: "On-device transcription requires iOS 26.", details: nil)); return
      }
      guard owner == nil || owner == id else {
        reply(FlutterError(code: "busy", message: "Another transcription is active.", details: nil)); return
      }
      owner = id
      operation = Task { [weak self] in
        guard let self else { return }
        defer {
          if owner == id { owner = nil; cancelAnalysis = nil; operation = nil }
        }
        do {
          guard let locale = await Self.supportedLocale() else {
            throw TranscriptionFailure.unavailable
          }
          try Task.checkCancellation()
          let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
          if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
          }
          try Task.checkCancellation()
          if call.method == "prepare" {
            reply(nil)
            return
          }
          guard let path = args["path"] as? String else { throw TranscriptionFailure.invalidFile }
          let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
          let analyzer = SpeechAnalyzer(modules: [transcriber])
          cancelAnalysis = { Task { await analyzer.cancelAndFinishNow() } }
          let results = Task {
            var text = ""
            for try await result in transcriber.results {
              if result.isFinal { text += String(result.text.characters) }
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
          }
          do {
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
            let text = try await results.value
            try Task.checkCancellation()
            reply(text)
          } catch {
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
          }
        } catch {
          reply(FlutterError(code: "transcription_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }
  @available(iOS 26.0, *)
  private static func supportedLocale() async -> Locale? {
    guard SpeechTranscriber.isAvailable else { return nil }
    return await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
  }
}

private enum TranscriptionFailure: LocalizedError {
  case unavailable, invalidFile
  var errorDescription: String? {
    switch self {
    case .unavailable: return "On-device transcription is unavailable for this device or language."
    case .invalidFile: return "The saved recording could not be opened."
    }
  }
}

// Let the AAC encoder choose a bitrate supported by the current input route.
func dictationAudioFile(url: URL, format: AVAudioFormat) throws -> AVAudioFile {
  try AVAudioFile(forWriting: url, settings: [
    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
    AVNumberOfChannelsKey: format.channelCount,
  ])
}

/// Configuration notifications can arrive on the audio engine's own thread.
final class DictationContinuity: @unchecked Sendable {
  private let lock = NSLock()
  private var changed = false
  private var observer: NSObjectProtocol?

  init(engine: AVAudioEngine) {
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self] _ in
      guard let self else { return }
      self.lock.lock()
      self.changed = true
      self.lock.unlock()
    }
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func isPartial(running: Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return changed || !running
  }
}

/// One microphone tap feeds both the recoverable file and the live recognizer.
private final class LiveCapture: @unchecked Sendable {
  let id: String
  let url: URL
  private let engine = AVAudioEngine()
  private let lock = NSLock()
  private var file: AVAudioFile?
  private var continuity: DictationContinuity?
  private var tapped = false
  private var preview: Task<Void, Never>?
  private var finishAudio: (() -> Void)?
  private var incomplete = false
  private let result = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
  private(set) var failed = false

  init(id: String, url: URL) {
    self.id = id
    self.url = url
  }

  @available(iOS 26, *)
  func start(emit: @escaping @MainActor @Sendable (Any) -> Void) throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
    try session.setActive(true)
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0 else { throw TranscriptionFailure.unavailable }
    continuity = DictationContinuity(engine: engine)
    file = try dictationAudioFile(url: url, format: format)
    let (stream, sink) = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingNewest(80))
    finishAudio = { sink.finish() }
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
      guard let self, let samples = buffer.floatChannelData else { return }
      self.lock.lock()
      defer { self.lock.unlock() }
      guard let file = self.file else { return }
      do { try file.write(from: buffer) } catch { self.failed = true }
      let count = Int(buffer.frameLength)
      var peak: Float = 0
      for i in 0..<count { peak = max(peak, abs(samples[0][i])) }
      let level = 20 * log10(max(0.00001, Double(peak)))
      Task { @MainActor in emit(level) }
      guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
        let target = copy.floatChannelData else { self.incomplete = true; return }
      copy.frameLength = buffer.frameLength
      for c in 0..<Int(format.channelCount) { target[c].update(from: samples[c], count: count) }
      if case .dropped = sink.yield(copy) { self.incomplete = true }
    }
    tapped = true
    try engine.start()
    let outputText = result.continuation
    preview = Task {
      defer { outputText.finish() }
      do {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else { return }
        let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        // Preview is optional. Only file recognition may install speech assets.
        guard await AssetInventory.status(forModules: [module]) == .installed else { return }
        try Task.checkCancellation()
        guard let output = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
          let converter = AVAudioConverter(from: format, to: output) else { throw TranscriptionFailure.unavailable }
        let analyzer = SpeechAnalyzer(modules: [module])
        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(80))
        let results = Task {
          var confirmed = ""
          var pending = false
          for try await result in module.results {
            pending = !result.isFinal
            let text = confirmed + String(result.text.characters)
            if result.isFinal { confirmed = text }
            await emit(text)
          }
          return pending ? "" : confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer {
          continuation.finish()
          results.cancel()
          Task { await analyzer.cancelAndFinishNow() }
        }
        try await analyzer.start(inputSequence: inputs)
        for await buffer in stream {
          let frames = ceil(Double(buffer.frameLength) * output.sampleRate / format.sampleRate)
          guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: UInt32(frames) + 32) else { throw TranscriptionFailure.unavailable }
          var supplied = false
          var error: NSError?
          converter.convert(to: converted, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
          }
          if let error { throw error }
          guard converted.frameLength > 0,
            case .enqueued = continuation.yield(AnalyzerInput(buffer: converted))
          else { throw TranscriptionFailure.unavailable }
        }
        continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let text = try await results.value
        if !text.isEmpty { outputText.yield(text) }
      } catch {
        if !Task.isCancelled { await emit("Live preview unavailable. Stop to transcribe.") }
      }
    }
  }

  func finalText() async -> String? {
    guard !incomplete else { return nil }
    let output = result.continuation
    let timeout = Task {
      do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
      output.finish()
    }
    defer {
      timeout.cancel()
      preview?.cancel()
    }
    var iterator = result.stream.makeAsyncIterator()
    return await iterator.next()
  }

  // Latch the failure before notifying Flutter, even if audio later resumes.
  func detectInterruption() -> Bool {
    let interrupted = continuity?.isPartial(running: engine.isRunning) == true
    // Never wait for file I/O on the platform thread.
    guard lock.try() else { return false }
    defer { lock.unlock() }
    if interrupted { failed = true }
    return failed
  }

  func end(discard: Bool) {
    // Snapshot before our own stop. A route change may stop the engine
    // without a write error, leaving valid but incomplete audio.
    let interrupted = continuity?.isPartial(running: engine.isRunning) == true
    continuity = nil
    if tapped { engine.inputNode.removeTap(onBus: 0) }
    engine.stop()
    lock.lock()
    file = nil
    if interrupted { failed = true }
    lock.unlock()
    finishAudio?()
    finishAudio = nil
    if discard || failed || incomplete { preview?.cancel() }
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    if discard { try? FileManager.default.removeItem(at: url) }
  }
}
