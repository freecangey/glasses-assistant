import SwiftUI
import UIKit

/// Question -> photo -> AI on your PC -> spoken answer.
@MainActor
final class Assistant: ObservableObject {
  @Published private(set) var status = "Ready"
  @Published private(set) var answer = ""
  @Published private(set) var photo: UIImage?
  @Published private(set) var isBusy = false
  @Published private(set) var isHandsFree = false

  @AppStorage("pcAddress") var pcAddress = ""
  @AppStorage("model") var model = "qwen3.5:9b"
  @AppStorage("wakeWord") var wakeWord = "Jarvis"

  let camera = GlassesCamera()
  private let input = VoiceInput()
  private let output = VoiceOutput()
  private var job: Task<Void, Never>?

  func testPC() {
    run {
      self.status = "Checking your PC..."
      try await OllamaClient(address: self.pcAddress, model: self.model).check()
      self.status = "Your PC is ready"
    }
  }

  func testCamera() {
    run {
      self.status = "Taking a photo..."
      self.photo = try await self.camera.takePhoto()
      self.status = "The glasses camera works"
    }
  }

  func askOnce() {
    run {
      try await self.input.requestAccess()
      self.status = "Listening..."
      guard let question = try await self.input.listen(wakeWord: nil) else {
        self.status = "Didn't catch that"
        return
      }
      try await self.reply(to: question)
    }
  }

  func setHandsFree(_ on: Bool) {
    stop()
    guard on else { return }
    let word = wakeWord.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty else {
      status = "Enter a wake word first"
      return
    }
    isHandsFree = true
    UIApplication.shared.isIdleTimerDisabled = true
    job = Task {
      do {
        try await input.requestAccess()
        while !Task.isCancelled {
          status = "Say \"\(word), ...\""
          guard let heard = try await input.listen(wakeWord: word) else { continue }
          do {
            var question = heard
            if question.isEmpty {
              // Only the wake word was heard, so ask for the question.
              await output.speak("Yeah?")
              try Task.checkCancellation()
              status = "Listening..."
              guard let next = try await input.listen(wakeWord: nil) else { continue }
              question = next
            }
            try await reply(to: question)
          } catch is CancellationError {
            return
          } catch {
            // One failed question shouldn't end hands-free mode.
            await report(error)
          }
        }
      } catch is CancellationError {
        return
      } catch {
        await report(error)
        isHandsFree = false
        UIApplication.shared.isIdleTimerDisabled = false
      }
    }
  }

  func stop() {
    job?.cancel()
    job = nil
    output.stop()
    isBusy = false
    isHandsFree = false
    UIApplication.shared.isIdleTimerDisabled = false
    status = "Ready"
  }

  private func reply(to question: String) async throws {
    let ollama = try OllamaClient(address: pcAddress, model: model)
    var picture: UIImage?
    if Self.needsPhoto(question) {
      status = "Looking: \(question)"
      picture = try await camera.takePhoto()
    }
    photo = picture
    status = "Thinking..."
    let text = try await ollama.ask(question, about: picture)
    try Task.checkCancellation()
    answer = text
    status = "Answering"
    await output.speak(text)
    try Task.checkCancellation()
    status = "Ready"
  }

  /// The camera is used only when the question sounds like it's about what you can see.
  private static let lookWords: Set<String> = [
    "look", "looking", "see", "seeing", "this", "these", "read", "photo", "picture",
    "holding", "wearing", "front",
  ]

  private static func needsPhoto(_ question: String) -> Bool {
    question.lowercased()
      .split(whereSeparator: { !$0.isLetter })
      .contains { lookWords.contains(String($0)) }
  }

  private func run(_ work: @escaping @MainActor () async throws -> Void) {
    guard !isBusy, !isHandsFree else { return }
    isBusy = true
    job = Task {
      do {
        try await work()
      } catch is CancellationError {
        return
      } catch {
        await report(error)
      }
      if !Task.isCancelled { isBusy = false }
    }
  }

  private func report(_ error: Error) async {
    guard !Task.isCancelled else { return }
    status = error.localizedDescription
    await output.speak("Sorry, that didn't work.")
  }
}
