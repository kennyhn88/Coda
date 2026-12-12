import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Player artwork skins, ported from the Android MeiloX player
/// (artworkMode 0/1/2/4/5; the 黑胶 vinyl skin is intentionally not
/// ported). Long-pressing the cover in portrait artwork mode cycles
/// 默认 → 3D唱片 → 羽白 → Linn LP12 → 全屏 → 默认， matching Android's
/// order minus the skipped vinyl skin. Skins are portrait-only, as on
/// Android; split/Mac layouts always use the default cover.
enum PlayerSkin: String, CaseIterable, Identifiable {
    case `default`
    case disc3d
    case yubai
    case linnLP12
    case fullscreen

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .default: return "默认"
        case .disc3d: return "3D唱片"
        case .yubai: return "羽白"
        case .linnLP12: return "Linn LP12"
        case .fullscreen: return "全屏"
        }
    }

    /// Next skin in the long-press cycle.
    var next: PlayerSkin {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + 1) % all.count]
    }

    /// UserDefaults key shared by the long-press cycle and the
    /// settings picker (Android: `player.artworkMode`).
    static let storageKey = "player.skin"

    static func stored(in defaults: UserDefaults = .standard) -> PlayerSkin {
        defaults.string(forKey: storageKey).flatMap(PlayerSkin.init(rawValue:)) ?? .default
    }
}

/// Everything a skin needs to render the artwork area. Skins replace
/// only the artwork (+ scene background); title, progress, controls,
/// toolbar, lyrics and queue stay with NowPlayingView.
struct PlayerSkinContext {
    let image: PlatformImage?
    let motionURL: URL?
    let motionActive: Bool
    let isPlaying: Bool
    let title: String
    let artist: String
    let album: String
    /// Cover-derived accent (fluid background primary) for scene tinting.
    let accent: Color
    let queue: [Track]
    let currentTrackID: Int?
    let favoriteIDs: Set<Int>
}

struct PlayerSkinCallbacks {
    var onTapLyrics: () -> Void
    var onTogglePlay: () -> Void
    var onLongPress: () -> Void
    var onSkipNext: () -> Void
    var onSkipPrevious: () -> Void
    var onPlayTrack: (Track) -> Void
}

/// Bundled skin artwork copied from the Android assets
/// (disc / yubai / linn_lp12). Loaded from the SwiftPM resource bundle
/// with the same Bundle.main → Bundle.module fallback used elsewhere.
enum SkinAssets {
    private static var cache: [String: PlatformImage] = [:]

    /// - Parameter relativePath: e.g. "yubai/BG.png", "linn_lp12/arm/arm_000.png".
    static func image(_ relativePath: String) -> PlatformImage? {
        if let cached = cache[relativePath] { return cached }
        guard let url = url(for: relativePath),
              let image = PlatformImage(contentsOfFile: url.path) else { return nil }
        cache[relativePath] = image
        return image
    }

    static func url(for relativePath: String) -> URL? {
        let subdirectory = "SkinAssets/" + (relativePath as NSString).deletingLastPathComponent
        let file = (relativePath as NSString).lastPathComponent
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        if let bundleURL = Bundle.main.url(forResource: "Coda_CodaCore", withExtension: "bundle"),
           let bundle = Bundle(url: bundleURL),
           let url = bundle.url(forResource: name, withExtension: ext, subdirectory: subdirectory) {
            return url
        }
        return Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
    }
}

#if os(iOS)
/// Shared skin gestures, mirroring Android: tap (skin-specific action),
/// long-press cycles to the next skin with a haptic, horizontal swipe
/// skips tracks. Tap is suppressed after a long-press or swipe so the
/// gestures never double-fire.
struct SkinGestureModifier: ViewModifier {
    let callbacks: PlayerSkinCallbacks
    let tapAction: () -> Void
    var swipeEnabled: Bool = true

    @State private var lastLongPressAt: Date?
    @State private var lastSwipeAt: Date?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture {
                let now = Date()
                if let lastLongPressAt, now.timeIntervalSince(lastLongPressAt) < 0.6 { return }
                if let lastSwipeAt, now.timeIntervalSince(lastSwipeAt) < 0.4 { return }
                tapAction()
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45)
                    .onEnded { _ in
                        lastLongPressAt = Date()
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        callbacks.onLongPress()
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 40)
                    .onEnded { value in
                        guard swipeEnabled else { return }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > 60, abs(dx) > abs(dy) * 1.5 else { return }
                        lastSwipeAt = Date()
                        if dx < 0 { callbacks.onSkipNext() } else { callbacks.onSkipPrevious() }
                    }
            )
    }
}

extension View {
    func skinGestures(callbacks: PlayerSkinCallbacks, swipeEnabled: Bool = true,
                      tap: @escaping () -> Void) -> some View {
        modifier(SkinGestureModifier(callbacks: callbacks, tapAction: tap, swipeEnabled: swipeEnabled))
    }
}

/// Sequence-frame tonearm (羽白 28 frames / Linn 69 frames): animates
/// frame index toward the playing/paused end over `duration`, like the
/// Android arm drop/lift.
struct SkinSequenceArmView: View {
    /// Frame image paths in order, parked → playing (or as supplied).
    let framePaths: [String]
    let isPlaying: Bool
    var duration: Double = 0.75

    @State private var progress: Double = 0

    var body: some View {
        let index = framePaths.isEmpty ? 0
            : min(framePaths.count - 1, max(0, Int((progress * Double(framePaths.count - 1)).rounded())))
        Group {
            if framePaths.indices.contains(index), let image = SkinAssets.image(framePaths[index]) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .onAppear { progress = isPlaying ? 1 : 0 }
        .onChange(of: isPlaying) { playing in
            withAnimation(.easeInOut(duration: duration)) {
                progress = playing ? 1 : 0
            }
        }
        .allowsHitTesting(false)
    }
}

/// Continuously rotating disc (vinyl/platter) that spins only while
/// playing, keeping its angle across pause/resume.
struct SkinRotatingDisc<Content: View>: View {
    let isPlaying: Bool
    /// Degrees per second (Android 羽白 platter: 24°/s).
    var degreesPerSecond: Double = 24
    @ViewBuilder let content: () -> Content

    @State private var angle: Double = 0
    @State private var lastTick: Date?

    var body: some View {
        content()
            .rotationEffect(.degrees(angle))
            .task(id: isPlaying) {
                guard isPlaying else { lastTick = nil; return }
                lastTick = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(33))
                    guard !Task.isCancelled, let last = lastTick else { break }
                    let now = Date()
                    angle = (angle + now.timeIntervalSince(last) * degreesPerSecond)
                        .truncatingRemainder(dividingBy: 360)
                    lastTick = now
                }
            }
    }
}
#endif
