import SwiftUI

#if os(iOS)
/// 全屏 skin (Android PlayerRechordDefaultOverlay): edge-to-edge cover
/// extending under the status bar, zero corner radius, lower edge
/// dissolving into the fluid background via a smootherStep mask
/// (fade fraction 0.42, banner bottom = max(width*1.05, height*0.58)
/// clamped to 35%…78% of height), 1.06x overscan biased upward, top
/// scrim 88pt black 0.28 → clear. Motion artwork keeps playing.
struct FullscreenSkinView: View {
    let context: PlayerSkinContext
    let callbacks: PlayerSkinCallbacks

    var body: some View {
        GeometryReader { geo in
            let bannerBottom = min(max(max(geo.size.width * 1.05, geo.size.height * 0.58),
                                       geo.size.height * 0.35),
                                   geo.size.height * 0.78)
            ZStack(alignment: .top) {
                ZStack {
                    if let image = context.image {
                        Image(platformImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.white.opacity(0.06))
                    }
                    if let motionURL = context.motionURL {
                        MotionArtworkView(url: motionURL, isActive: context.motionActive)
                    }
                }
                .frame(width: geo.size.width, height: bannerBottom)
                .clipped()
                .scaleEffect(1.06, anchor: UnitPoint(x: 0.5, y: 0.75))
                .mask {
                    LinearGradient(stops: Self.fadeStops,
                                   startPoint: UnitPoint(x: 0.5, y: 1 - 0.42),
                                   endPoint: .bottom)
                }

                LinearGradient(colors: [.black.opacity(0.28), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 88)
                    .allowsHitTesting(false)

                // Touch target covers the banner only; title/controls below
                // stay reachable (Android hitBottom = banner bottom).
                Color.clear
                    .frame(width: geo.size.width, height: bannerBottom)
                    .skinGestures(callbacks: callbacks) { callbacks.onTapLyrics() }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .ignoresSafeArea()
    }

    /// 17-stop smootherStep alpha ramp, as Android's fadeStops.
    private static let fadeStops: [Gradient.Stop] = (0...16).map { i in
        let t = Double(i) / 16
        return Gradient.Stop(color: .black.opacity(1 - smootherStep(t)), location: t)
    }

    static func smootherStep(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * x * (x * (x * 6 - 15) + 10)
    }
}
#endif
