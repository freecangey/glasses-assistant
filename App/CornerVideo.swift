import AVKit
import SwiftUI

/// A small video in the corner. Tap to play or pause.
/// It shows only if the app contains a file named corner.mp4.
struct CornerVideo: View {
  @State private var player = Bundle.main.url(forResource: "corner", withExtension: "mp4")
    .map { AVPlayer(url: $0) }
  @State private var isPlaying = false

  var body: some View {
    if let player {
      VideoPlayer(player: player)
        .disabled(true)
        .frame(width: 99, height: 176)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
          Button {
            toggle(player)
          } label: {
            ZStack {
              Color.clear
              if !isPlaying {
                Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white)
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(isPlaying ? "Pause video" : "Play video")
        }
        .shadow(radius: 4)
        .padding(12)
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { _ in
          isPlaying = false
          player.seek(to: .zero)
        }
    }
  }

  private func toggle(_ player: AVPlayer) {
    if isPlaying { player.pause() } else { player.play() }
    isPlaying.toggle()
  }
}
