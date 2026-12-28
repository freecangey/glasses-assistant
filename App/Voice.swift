import AVFoundation
import Speech

/// Listens with the iPhone's microphone. Using the glasses' microphone would drop their
/// sound to phone-call quality and compete with the camera for Bluetooth.
@MainActor
final class VoiceInput {
  private let engine = AVAudioEngine()
  private let recognizer = SFSpeechRecognizer()

  func requestAccess() async throws {
    guard await Self.requestSpeechAccess() else {
      throw AppError("Allow Speech Recognition for this app in iPhone Settings.")
    }
    guard await AVAudioApplication.requestRecordPermission() else {
      throw AppError("Allow the Microphone for this app in iPhone Settings.")
    }
  }

  /// Without a wake word: returns what was said, or nil if nothing was.
  /// With one: returns the words after it, or nil if it wasn't heard. Call again to keep listening.
  func listen(wakeWord: String?) async throws -> String? {
    guard let recognizer, recognizer.isAvailable else {
      throw AppError("Speech recognition isn't available right now.")
    }
    try useBluetoothSpeakersWithPhoneMic()

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    // Keeps audio on the phone when the language supports it.
    request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
    if let wakeWord { request.contextualStrings = [wakeWord] }

    let transcript = Transcript()
    let format = engine.inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0 else { throw AppError("The microphone isn't available.") }
    Self.installTap(on: engine.inputNode, format: format, request: request)
    let task = Self.startRecognition(recognizer, request: request, transcript: transcript)
    defer {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      request.endAudio()
      task.cancel()
    }
    engine.prepare()
    try engine.start()

    let started = Date()
    while true {
      try await Task.sleep(nanoseconds: 100_000_000)
      let now = transcript.snapshot
      let quietFor = Date().timeIntervalSince(now.updated)

      if !now.text.isEmpty, quietFor > 1.5 || now.finished {
        guard let wakeWord else { return now.text }
        return Self.words(after: wakeWord, in: now.text)
      }
      if now.finished { return nil }
      if now.text.isEmpty, Date().timeIntervalSince(started) > (wakeWord == nil ? 8 : 45) {
        return nil
      }
    }
  }

  private func useBluetoothSpeakersWithPhoneMic() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(
      .playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker])
    try session.setActive(true)
    if let phoneMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
      try session.setPreferredInput(phoneMic)
    }
  }

  private static func words(after wakeWord: String, in text: String) -> String? {
    guard let match = text.range(of: wakeWord, options: [.caseInsensitive, .backwards]) else {
      return nil
    }
    return text[match.upperBound...]
      .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
  }

  // `nonisolated` because iOS calls these back on its own threads.

  nonisolated private static func requestSpeechAccess() async -> Bool {
    await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
    }
  }

  nonisolated private static func installTap(
    on node: AVAudioInputNode, format: AVAudioFormat, request: SFSpeechAudioBufferRecognitionRequest
  ) {
    node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      request.append(buffer)
    }
  }

  nonisolated private static func startRecognition(
    _ recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest,
    transcript: Transcript
  ) -> SFSpeechRecognitionTask {
    recognizer.recognitionTask(with: request) { result, error in
      if let result { transcript.update(result.bestTranscription.formattedString) }
      if error != nil || result?.isFinal == true { transcript.finish() }
    }
  }
}

private final class Transcript: @unchecked Sendable {
  private let lock = NSLock()
  private var text = ""
  private var updated = Date()
  private var finished = false

  var snapshot: (text: String, updated: Date, finished: Bool) {
    lock.withLock { (text, updated, finished) }
  }

  func update(_ newText: String) {
    lock.withLock {
      // An empty final result must not erase what was already heard.
      guard !newText.isEmpty, newText != text else { return }
      text = newText
      updated = Date()
    }
  }

  func finish() { lock.withLock { finished = true } }
}

/// Speaks through the current audio output: the glasses, when they are connected.
@MainActor
final class VoiceOutput: NSObject, AVSpeechSynthesizerDelegate {
  private let synthesizer = AVSpeechSynthesizer()
  private var continuation: CheckedContinuation<Void, Never>?

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func speak(_ text: String) async {
    guard !text.isEmpty, !Task.isCancelled else { return }
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        self.continuation = continuation
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-CA")
        utterance.rate = 0.5
        synthesizer.speak(utterance)
      }
    } onCancel: {
      Task { @MainActor in self.stop() }
    }
  }

  func stop() {
    synthesizer.stopSpeaking(at: .immediate)
    finish()
  }

  private func finish() {
    continuation?.resume()
    continuation = nil
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    Task { @MainActor in self.finish() }
  }
}
