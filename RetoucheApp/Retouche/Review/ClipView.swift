import AVKit
import RetoucheCore
import SwiftUI

/// What happened before a capture, in the review window: the clip, and the steps, which jump to their moment.
struct ClipView: View {
    let capture: Capture
    @State private var player: AVPlayer?

    static func exists(for capture: Capture) -> Bool {
        capture.steps != nil || FileManager.default.fileExists(atPath: url(for: capture).path)
    }

    private static func url(for capture: Capture) -> URL {
        RetoucheStore.defaultDirectory().appendingPathComponent(CaptureFiles.clip(captureId: capture.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What Happened Before").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                if let player {
                    PlayerView(player: player)
                        .aspectRatio(capture.windowWidth / max(capture.windowHeight, 1), contentMode: .fit)
                        .frame(maxWidth: 420, maxHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if let steps = capture.steps {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                            Button {
                                seek(to: step.at)
                            } label: {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(step.at.formatted(.number.precision(.fractionLength(1))) + " s")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 48, alignment: .trailing)
                                    Text(step.text).multilineTextAlignment(.leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(player == nil)
                        }
                    }
                }
            }
        }
        .task(id: capture.id) {
            let url = Self.url(for: capture)
            player = FileManager.default.fileExists(atPath: url.path) ? AVPlayer(url: url) : nil
        }
        .onDisappear { player?.pause() }
    }

    /// Steps are dated from the capture, which is the end of the clip.
    private func seek(to at: Double) {
        guard let player, let item = player.currentItem, item.duration.isNumeric else { return }
        let time = max(item.duration.seconds + at - 0.3, 0)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }
}
