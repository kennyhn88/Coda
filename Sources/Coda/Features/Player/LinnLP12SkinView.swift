#if os(iOS)
import libpag
import SwiftUI

/// Linn LP12 skin (QQ Music ID 5867668), ported from Android MeiloX
/// `PlayerLinnLp12Overlay.kt` (`PlayerLinnLp12Background` +
/// `PlayerLinnLp12Artwork`). Fills the whole portrait screen; the parent
/// draws title/progress/controls above the lower area, so the gesture
/// layers here stop at the Android turntable-region bottom.
///
/// Geometry is ported exactly, in the Android 750×1624 reference space:
/// `scale = max(w/750, h/1624)`, `drawW/drawH = 750/1624 × scale`,
/// `ox = (w - drawW)/2`, `oy = 0` (top-anchored, horizontally centred,
/// overflow cropped — Android `BoxWithConstraints` + `Canvas` draws).
/// Reference-pixel rects (x, y, w, h) at scale 1:
/// - background: (0, 0, 750, 1624) — `background.png` (only 150×325,
///   upscaled full-screen exactly as on Android, so it stays soft)
/// - album/platter: (60, 455, 500, 300)
///   = 0.08·drawW, 0.28017241·drawH, 0.66666667·drawW, 0.18472906·drawH
/// - tonearm: (375, 430, 375, 410)
///   = 0.5·drawW, 0.26477833·drawH, 0.5·drawW, 0.25246305·drawH
/// - maskUp: (0, 0, 750, 240) = 0.14778325·drawH tall
/// - maskDown: (0, 979, 750, 645)
///   = 0.60283251·drawH, 0.39716749·drawH tall
/// - touch regions: upper 0…0.24·drawH, turntable 0.24·drawH…0.55·drawH
///   (Android additionally caps the bottom at a caller-supplied
///   `maxBottomPx`; the framework has no such input, so 0.55·drawH,
///   clamped to the screen, is the bottom here)
///
/// PAG playback is native via Tencent libpag (see PAGArtworkView):
/// `player.pag` full-scene Zoom, repeat-forever, playing whenever the
/// skin is visible; `album.pag` in the platter rect, Stretch,
/// repeat-forever, playing only while playing, static cover injected
/// via replaceImage(0) (motion artwork not used, as Android).
/// Android's `actuallyPlaying` gating
/// (DLNA/STATE_READY) has no counterpart input; `context.isPlaying`
/// is used.
/// - Tonearm: the same 69 frames (`arm/arm_000…068.png`, parked →
///   playing) in the same rect. Android animates the frame index
///   linearly, 2760 ms full drop / 1794 ms full lift, duration scaled
///   by distance travelled, and on a track switch while playing dips
///   back to frame 25 and returns (1720 ms each way) when past frame
///   25. `SkinSequenceArmView` takes a single duration and eases
///   in/out, so this passes 2.76 s / 1.794 s by direction; the linear
///   easing, distance-proportional partial travel and the track-switch
///   dip are LOST.
/// - Gestures keep the Android regions/actions (upper tap → lyrics,
///   turntable tap → play/pause, swipe → skip, long-press → next
///   skin), but thresholds are the framework's (60 pt swipe with a
///   direction-ratio check) rather than Android's 42 dp horizontal
///   drag, and the upper region has swipe disabled as on Android.
struct LinnLP12SkinView: View {
    let context: PlayerSkinContext
    let callbacks: PlayerSkinCallbacks

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)
            // Android cover-fit of the 750×1624 reference scene.
            let scale = max(w / 750, h / 1624)
            let drawW = 750 * scale
            let drawH = 1624 * scale
            let ox = (w - drawW) * 0.5
            let oy: CGFloat = 0

            let albumX = ox + 0.08 * drawW
            let albumY = oy + 0.28017241 * drawH
            let albumW = 0.66666667 * drawW
            let albumH = 0.18472906 * drawH

            let armX = ox + 0.5 * drawW
            let armY = oy + 0.26477833 * drawH
            let armW = 0.5 * drawW
            let armH = 0.25246305 * drawH

            let maskUpH = 0.14778325 * drawH
            let maskDownY = oy + 0.60283251 * drawH
            let maskDownH = 0.39716749 * drawH

            // Android touch regions (PlayerLinnLp12Artwork), clamped
            // to the screen the same way (coerceIn).
            let turntableTop = min(max(0.24 * drawH, 0), h)
            let turntableBottom = min(max(0.55 * drawH, turntableTop + 1), h)

            ZStack(alignment: .topLeading) {
                // Layer 0: static turntable & golden glitter desk.
                backgroundLayer
                    .frame(width: drawW, height: drawH)
                    .position(x: ox + drawW / 2, y: oy + drawH / 2)

                // Layer 1: player.pag — glitter + desktop light/shadow,
                // full scene, always playing while visible (Android).
                PAGArtworkView(relativePath: "linn_lp12/player.pag",
                               scaleMode: PAGScaleModeZoom, isPlaying: true)
                    .frame(width: drawW, height: drawH)
                    .position(x: ox + drawW / 2, y: oy + drawH / 2)
                    .allowsHitTesting(false)

                // Layer 2: album.pag — spinning platter with the static
                // cover injected, playing only while playing (Android).
                PAGArtworkView(relativePath: "linn_lp12/album.pag",
                               scaleMode: PAGScaleModeStretch, isPlaying: context.isPlaying,
                               coverImage: context.image)
                    .frame(width: albumW, height: albumH)
                    .position(x: albumX + albumW / 2, y: albumY + albumH / 2)
                    .allowsHitTesting(false)

                // Layer 3: 69-frame tonearm. Rect ratio 375:410 matches
                // the frame images, so the view's aspect-fit is exact.
                SkinSequenceArmView(framePaths: Self.armFramePaths,
                                    isPlaying: context.isPlaying,
                                    duration: context.isPlaying ? 2.76 : 1.794)
                    .frame(width: armW, height: armH)
                    .position(x: armX + armW / 2, y: armY + armH / 2)

                // Layer 4: top/bottom legibility scrims.
                maskLayer(path: "linn_lp12/maskUp.png", top: true)
                    .frame(width: drawW, height: maskUpH)
                    .position(x: ox + drawW / 2, y: oy + maskUpH / 2)
                maskLayer(path: "linn_lp12/maskDown.png", top: false)
                    .frame(width: drawW, height: maskDownH)
                    .position(x: ox + drawW / 2, y: maskDownY + maskDownH / 2)

                // Touch targets, scene region only; below
                // turntableBottom touches pass to the parent's
                // title/controls. Upper: tap → lyrics, no swipe.
                // Turntable: tap → play/pause, swipe → skip.
                // Both: long-press cycles the skin (framework).
                if turntableTop > 1 {
                    Color.clear
                        .frame(width: w, height: turntableTop)
                        .skinGestures(callbacks: callbacks, swipeEnabled: false) {
                            callbacks.onTapLyrics()
                        }
                        .position(x: w / 2, y: turntableTop / 2)
                }
                Color.clear
                    .frame(width: w, height: max(turntableBottom - turntableTop, 1))
                    .skinGestures(callbacks: callbacks) {
                        callbacks.onTogglePlay()
                    }
                    .position(x: w / 2, y: (turntableTop + turntableBottom) / 2)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
    }

    // MARK: - Layers

    @ViewBuilder
    private var backgroundLayer: some View {
        if let image = SkinAssets.image("linn_lp12/background.png") {
            Image(platformImage: image)
                .resizable()
                .allowsHitTesting(false)
        } else {
            // Warm dark stand-in for the golden glitter desk.
            Rectangle()
                .fill(Color(red: 0.16, green: 0.10, blue: 0.04))
                .allowsHitTesting(false)
        }
    }

    /// Scrim image stretched to its Android rect; gradient fallback
    /// matches the masks' peak alpha (122–124/255 ≈ 0.48) if an asset
    /// is missing.
    @ViewBuilder
    private func maskLayer(path: String, top: Bool) -> some View {
        if let image = SkinAssets.image(path) {
            Image(platformImage: image)
                .resizable()
                .allowsHitTesting(false)
        } else {
            LinearGradient(colors: top ? [.black.opacity(0.48), .clear]
                                       : [.clear, .black.opacity(0.48)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
    }

    private static let armFramePaths: [String] = (0...68).map {
        String(format: "linn_lp12/arm/arm_%03d.png", $0)
    }
}
#endif
