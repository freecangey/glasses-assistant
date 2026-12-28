import MWDATCore
import SwiftUI

@main
struct GlassesAssistantApp: App {
  @StateObject private var assistant: Assistant

  init() {
    do {
      try Wearables.configure()
    } catch {
      NSLog("Meta toolkit setup failed: \(error)")
    }
    _assistant = StateObject(wrappedValue: Assistant())
  }

  var body: some Scene {
    WindowGroup {
      ContentView(assistant: assistant, camera: assistant.camera)
        // Meta AI comes back here after you approve the app or the camera.
        .onOpenURL { assistant.camera.handle(url: $0) }
    }
  }
}

struct AppError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
