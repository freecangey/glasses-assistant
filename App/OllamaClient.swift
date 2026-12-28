import Foundation
import UIKit

/// Talks to Ollama on your PC.
struct OllamaClient {
  let baseURL: URL
  let model: String

  private static let systemPrompt = """
    You are a friend from Toronto speaking through the user's smart glasses. If there is an image, it is what they see right now. \
    Talk in heavy Toronto slang, like "wagwan crodie", "two twos", "my word", "fam", "ahlie", "styll" and "bare". \
    Be cheeky but give a correct answer. Use one to three short spoken sentences. Do not use markdown, emoji \
    or slurs. If you cannot tell, say so.
    """

  /// Accepts "100.1.2.3", "100.1.2.3:11434" or a full http address.
  init(address: String, model: String) throws {
    var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw AppError("Enter your PC's address first.") }
    if !text.contains("://") { text = "http://" + text }
    guard var parts = URLComponents(string: text), parts.host?.isEmpty == false else {
      throw AppError("That PC address doesn't look right.")
    }
    if parts.port == nil, parts.scheme == "http" { parts.port = 11434 }
    parts.path = ""
    guard let url = parts.url else { throw AppError("That PC address doesn't look right.") }
    baseURL = url
    self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Checks that the PC answers and has the model.
  func check() async throws {
    var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
    request.timeoutInterval = 10
    let json = try await send(request)
    let names = (json["models"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
    guard names.contains(where: { $0 == model || $0 == model + ":latest" }) else {
      throw AppError("Your PC answered, but it doesn't have \(model).")
    }
  }

  func ask(_ question: String, about photo: UIImage?) async throws -> String {
    var userMessage: [String: Any] = ["role": "user", "content": question]
    if let photo {
      guard let jpeg = Self.shrunkJPEG(photo) else { throw AppError("The photo couldn't be read.") }
      userMessage["images"] = [jpeg.base64EncodedString()]
    }
    let body: [String: Any] = [
      "model": model,
      "stream": false,
      "think": false,
      "keep_alive": "30m",
      "messages": [
        ["role": "system", "content": Self.systemPrompt],
        userMessage,
      ],
    ]
    var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
    request.httpMethod = "POST"
    request.timeoutInterval = 120  // the first question also loads the model
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)

    let json = try await send(request)
    guard
      let message = json["message"] as? [String: Any],
      let text = (message["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !text.isEmpty
    else { throw AppError("The AI sent an empty answer.") }
    return text
  }

  private func send(_ request: URLRequest) async throws -> [String: Any] {
    let (data, response) = try await URLSession.shared.data(for: request)
    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200 else {
      throw AppError("Your PC returned an error (\(code)). \(json["error"] as? String ?? "")")
    }
    return json
  }

  private static func shrunkJPEG(_ image: UIImage) -> Data? {
    let scale = min(1, 1024 / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format)
      .image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
      .jpegData(compressionQuality: 0.85)
  }
}
