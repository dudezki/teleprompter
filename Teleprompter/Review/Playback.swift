import AVFoundation
import Observation
import SwiftUI

@MainActor
@Observable
final class Playback {
    @ObservationIgnored let player: AVPlayer
    private(set) var duration = 0.0
    private(set) var isPlaying = false
    private(set) var failed = false
    private(set) var size = CGSize.zero
    var time = 0.0
    @ObservationIgnored private var observer: Any?

    init(url: URL) {
        player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
    }

    func load() async {
        // Recording leaves sound routed to the earpiece; playback should use the speaker.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        do {
            guard let asset = player.currentItem?.asset else { return }
            duration = try await asset.load(.duration).seconds
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
                let turned = natural.applying(transform)
                size = CGSize(width: abs(turned.width), height: abs(turned.height))
            }
        } catch {
            failed = true
            return
        }
        guard observer == nil else { return }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPlaying = self.player.rate != 0
                if self.isPlaying { self.time = min(time.seconds, self.duration) }
                if time.seconds >= self.duration - 0.05 { self.isPlaying = false }
            }
        }
    }

    func toggle() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if time >= duration - 0.1 { seek(to: 0) }
            player.play()
            isPlaying = true
        }
    }

    func seek(to seconds: Double) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }
}

struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    let fillsScreen: Bool

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        (view.layer as! AVPlayerLayer).player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        (view.layer as! AVPlayerLayer).videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect
    }

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
    }
}
