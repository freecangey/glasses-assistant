import Foundation
import MWDATCamera
import MWDATCore
import UIKit

/// Connects to the glasses and takes one photo at a time.
/// The camera only runs while a photo is being taken.
@MainActor
final class GlassesCamera: ObservableObject {
  @Published private(set) var registrationState: RegistrationState
  @Published private(set) var glassesAvailable = false
  @Published private(set) var needsGlassesUpdate = false
  @Published var errorMessage: String?

  private let wearables: WearablesInterface
  private let selector: AutoDeviceSelector
  private let sessionTokens = ListenerTokenBag()
  private var session: DeviceSession?
  private var sessionError: String?
  private var tasks: [Task<Void, Never>] = []

  var isRegistered: Bool { registrationState == .registered }

  init() {
    let wearables = Wearables.shared
    let selector = AutoDeviceSelector(wearables: wearables)
    self.wearables = wearables
    self.selector = selector
    registrationState = wearables.registrationState

    tasks.append(
      Task { [weak self] in
        for await state in wearables.registrationStateStream() {
          self?.registrationState = state
        }
      })
    tasks.append(
      Task { [weak self] in
        for await device in selector.activeDeviceStream() {
          self?.glassesAvailable = device != nil
        }
      })
  }

  // MARK: - Connecting the app to Meta AI

  func connect() {
    guard registrationState != .registering else { return }
    Task {
      do {
        try await wearables.startRegistration()
      } catch let error as RegistrationError {
        errorMessage = error.description
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  func handle(url: URL) {
    guard
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true
    else { return }
    Task {
      do {
        _ = try await wearables.handleUrl(url)
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  func openGlassesUpdate() {
    Task {
      do {
        try await wearables.openDATGlassesAppUpdate()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  // MARK: - Taking a photo

  func takePhoto() async throws -> UIImage {
    guard isRegistered else { throw AppError("Connect your glasses first.") }
    let session = try await startedSession()

    if try await wearables.checkPermissionStatus(.camera) != .granted {
      guard try await wearables.requestPermission(.camera) == .granted else {
        throw AppError("Camera access was not allowed in Meta AI.")
      }
    }

    let config = StreamConfiguration(videoCodec: .raw, resolution: .medium, frameRate: 15)
    guard let camera = try session.addCamera(config: config) else {
      throw AppError("The glasses camera isn't available. Try again.")
    }
    let shots = ShotStore()
    let tokens = ListenerTokenBag()
    defer {
      tokens.clear()
      camera.stop()
    }
    Self.listen(to: camera.stream, shots: shots, tokens: tokens)
    camera.stream.start()

    try await wait(seconds: 30) { shots.frame != nil || shots.failure != nil }
    guard shots.frame != nil else {
      throw AppError(shots.failure ?? "No picture arrived from the glasses.")
    }
    // The first frames can be dark while the camera adjusts.
    try await Task.sleep(nanoseconds: 700_000_000)

    // Prefer a proper photo; fall back to the newest video frame.
    if camera.stream.capturePhoto(format: .jpeg) {
      try await wait(seconds: 10) { shots.photo != nil || shots.failure != nil }
    }
    guard let data = shots.photo ?? shots.frame, let image = UIImage(data: data) else {
      throw AppError("The photo couldn't be read.")
    }
    return image
  }

  func disconnectSession() {
    session?.stop()
  }

  private func startedSession() async throws -> DeviceSession {
    if let session {
      if session.state == .started { return session }
      if session.state != .stopped {
        session.stop()
        try await wait(seconds: 5) { session.state == .stopped }
      }
    }
    sessionTokens.clear()
    session = nil
    sessionError = nil
    needsGlassesUpdate = false

    let newSession = try wearables.createSession(deviceSelector: selector)
    newSession.errorPublisher.listen { [weak self] error in
      Task { @MainActor in
        self?.sessionError = error.localizedDescription
        if error == .datAppOnTheGlassesUpdateRequired { self?.needsGlassesUpdate = true }
      }
    }.store(in: sessionTokens)
    session = newSession
    do throws(DeviceSessionError) {
      try newSession.start()
    } catch {
      if error == .datAppOnTheGlassesUpdateRequired { needsGlassesUpdate = true }
      throw error
    }

    try await wait(seconds: 20) {
      newSession.state == .started || newSession.state == .stopped || self.sessionError != nil
    }
    guard newSession.state == .started else {
      throw AppError(sessionError ?? "The glasses didn't respond. Put them on and try again.")
    }
    return newSession
  }

  /// Returns when the condition is true or the time runs out.
  private func wait(seconds: TimeInterval, until condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline {
      try await Task.sleep(nanoseconds: 100_000_000)
    }
  }

  /// `nonisolated` because the toolkit calls these back on its own threads.
  nonisolated private static func listen(
    to stream: MWDATCamera.Stream, shots: ShotStore, tokens: ListenerTokenBag
  ) {
    stream.videoFramePublisher.listen { frame in
      guard shots.shouldKeepFrame() else { return }
      if let data = frame.makeUIImage()?.jpegData(compressionQuality: 0.8) {
        shots.set(frame: data)
      }
    }.store(in: tokens)

    stream.photoDataPublisher.listen { photo in
      shots.set(photo: photo.data)
    }.store(in: tokens)

    stream.errorPublisher.listen { error in
      shots.set(failure: error.localizedDescription)
    }.store(in: tokens)
  }
}

/// Holds the pictures from one capture. Written from the toolkit's threads.
private final class ShotStore: @unchecked Sendable {
  private let lock = NSLock()
  private var latestFrame: Data?
  private var latestPhoto: Data?
  private var latestFailure: String?
  private var lastKept = Date.distantPast

  var frame: Data? { lock.withLock { latestFrame } }
  var photo: Data? { lock.withLock { latestPhoto } }
  var failure: String? { lock.withLock { latestFailure } }

  /// About three frames a second is plenty, and keeps the stream from backing up.
  func shouldKeepFrame() -> Bool {
    lock.withLock {
      guard Date().timeIntervalSince(lastKept) > 0.3 else { return false }
      lastKept = Date()
      return true
    }
  }

  func set(frame: Data) { lock.withLock { latestFrame = frame } }
  func set(photo: Data) { lock.withLock { latestPhoto = photo } }
  func set(failure: String) { lock.withLock { latestFailure = failure } }
}
