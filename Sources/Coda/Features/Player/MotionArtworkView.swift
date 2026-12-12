import AVFoundation
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Muted, looping Apple Music motion artwork over the still cover. The
/// layer stays transparent until the first frame is ready, so the still
/// underneath shows through while HLS buffers; any playback failure
/// leaves the still in place. Playback only runs while `isActive`
/// (player visible, song playing, scene in foreground), mirroring the
/// Android player's lifecycle policy and its 480p / 1.5 Mbps cap.
struct MotionArtworkView: View {
    let url: URL
    let isActive: Bool

    var body: some View {
        MotionArtworkLayerView(url: url, isActive: isActive)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#if os(iOS)
private typealias MotionPlatformView = UIView
private typealias MotionRepresentable = UIViewRepresentable
#else
private typealias MotionPlatformView = NSView
private typealias MotionRepresentable = NSViewRepresentable
#endif

private struct MotionArtworkLayerView: MotionRepresentable {
    let url: URL
    let isActive: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    #if os(iOS)
    func makeUIView(context: Context) -> MotionHostView {
        let view = MotionHostView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: MotionHostView, context: Context) {
        context.coordinator.update(url: url, isActive: isActive)
    }

    static func dismantleUIView(_ view: MotionHostView, coordinator: Coordinator) {
        coordinator.teardown()
    }
    #else
    func makeNSView(context: Context) -> MotionHostView {
        let view = MotionHostView()
        view.wantsLayer = true
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: MotionHostView, context: Context) {
        context.coordinator.update(url: url, isActive: isActive)
    }

    static func dismantleNSView(_ view: MotionHostView, coordinator: Coordinator) {
        coordinator.teardown()
    }
    #endif

    final class Coordinator {
        private weak var host: MotionHostView?
        private var player: AVPlayer?
        private var playerLayer: AVPlayerLayer?
        private var currentURL: URL?
        private var isActive = false
        private var readyObservation: NSKeyValueObservation?
        private var endObserver: NSObjectProtocol?
        private var failureObserver: NSObjectProtocol?

        func attach(to host: MotionHostView) {
            self.host = host
            host.onLayout = { [weak self] bounds in
                self?.playerLayer?.frame = bounds
            }
        }

        func update(url: URL, isActive: Bool) {
            self.isActive = isActive
            if url != currentURL {
                start(url: url)
            }
            applyPlaybackState()
        }

        func teardown() {
            readyObservation?.invalidate()
            readyObservation = nil
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
            endObserver = nil
            failureObserver = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            playerLayer?.removeFromSuperlayer()
            player = nil
            playerLayer = nil
            currentURL = nil
        }

        private func start(url: URL) {
            teardown()
            currentURL = url
            let item = AVPlayerItem(url: url)
            item.preferredPeakBitRate = 1_500_000
            item.preferredMaximumResolution = CGSize(width: 480, height: 480)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.actionAtItemEnd = .none
            // A cover loop must never steal the audio session or stall
            // waiting for a perfect buffer.
            player.automaticallyWaitsToMinimizeStalling = false
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            #if os(macOS)
            // CALayer.autoresizingMask is AppKit-only; on iOS the host
            // view's layoutSubviews keeps the layer sized via onLayout.
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            #endif
            layer.opacity = 0
            if let host {
                layer.frame = host.bounds
                #if os(iOS)
                host.layer.addSublayer(layer)
                #else
                host.layer?.addSublayer(layer)
                #endif
            }
            self.player = player
            playerLayer = layer

            readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) {
                [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    guard let self, self.playerLayer === layer else { return }
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.35)
                    layer.opacity = 1
                    CATransaction.commit()
                }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isActive else { return }
                    self.player?.seek(to: .zero)
                    self.player?.play()
                }
            }
            failureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    // Keep the still cover; do not retry a broken asset.
                    self?.playerLayer?.opacity = 0
                    self?.player?.pause()
                }
            }
        }

        private func applyPlaybackState() {
            guard let player else { return }
            if isActive {
                if player.timeControlStatus != .playing { player.play() }
            } else {
                player.pause()
            }
        }
    }
}

/// Host view that keeps the player layer sized to its bounds.
private final class MotionHostView: MotionPlatformView {
    var onLayout: ((CGRect) -> Void)?

    #if os(iOS)
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(bounds)
    }
    #else
    override func layout() {
        super.layout()
        onLayout?(bounds)
    }
    #endif
}
