import SwiftUI

struct ContentView: View {
  @ObservedObject var assistant: Assistant
  @ObservedObject var camera: GlassesCamera

  private var isIdle: Bool { !assistant.isBusy && !assistant.isHandsFree }

  private static let version =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

  var body: some View {
    NavigationStack {
      Form {
        Section("Assistant") {
          Text(assistant.status).font(.headline)
          if !assistant.answer.isEmpty { Text(assistant.answer) }
          if let photo = assistant.photo {
            Image(uiImage: photo).resizable().scaledToFit().frame(maxHeight: 240)
          }
          Button("Ask") { assistant.askOnce() }
            .disabled(!isIdle || !camera.isRegistered)
          Toggle(
            "Hands-free",
            isOn: Binding(
              get: { assistant.isHandsFree },
              set: { assistant.setHandsFree($0) })
          )
          .disabled(assistant.isBusy || !camera.isRegistered)
          if !isIdle { Button("Stop", role: .destructive) { assistant.stop() } }
        }

        Section("1. Your PC") {
          TextField("Tailscale address, like 100.x.y.z", text: $assistant.pcAddress)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          TextField("Model", text: $assistant.model)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Button("Test PC") { assistant.testPC() }.disabled(!isIdle)
        }

        Section("2. Your glasses") {
          if camera.isRegistered {
            Label(
              camera.glassesAvailable ? "Glasses connected" : "Put your glasses on",
              systemImage: camera.glassesAvailable ? "checkmark.circle" : "eyeglasses")
            Button("Test camera") { assistant.testCamera() }.disabled(!isIdle)
          } else {
            Button("Connect glasses") { camera.connect() }
          }
          if camera.needsGlassesUpdate {
            Button("Update the glasses") { camera.openGlassesUpdate() }
          }
        }

        Section("3. Hands-free word") {
          TextField("Wake word", text: $assistant.wakeWord).autocorrectionDisabled()
        }

        Section {
          Text("Version \(Self.version)").foregroundStyle(.secondary)
        }
      }
      .navigationTitle("Glasses AI")
      .overlay(alignment: .bottomTrailing) { CornerVideo() }
      .scrollDismissesKeyboard(.interactively)
      .alert(
        "Something went wrong",
        isPresented: Binding(
          get: { camera.errorMessage != nil },
          set: { if !$0 { camera.errorMessage = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(camera.errorMessage ?? "")
      }
    }
  }
}
