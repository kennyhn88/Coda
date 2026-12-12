#if os(iOS)
import CoreImage
import SwiftUI
import UIKit

/// 羽白 (Yubai) player skin — port of Android MeiloX
/// `PlayerYubaiTurntableOverlay.kt` (QQ Music "简约羽白·幻彩" scene):
/// BG.png studio base tinted by the cover-derived 幻彩 palette, cover
/// (motion artwork when available) perspective-mapped onto the tilted
/// sleeve, elliptical platter vinyl rotating at 24°/s with a cover
/// label, and the 28-frame tonearm dropping/lifting over 750 ms.
///
/// Geometry is ported in the Android reference space (750×1624):
/// `scale = max(w/750, h/1624)`, scene top-anchored (`oy = 0`,
/// digitalAlbum "cut": "down"), horizontally centred (`ox` may be
/// negative). All slot coordinates below are the exact Kotlin
/// fractions; nothing is eyeballed.
///
/// Perspective: Android uses `Matrix.setPolyToPoly` (a true
/// homography) for the static cover and a 3-point affine + quad clip
/// for the motion cover. Here both go through the exact 4-point
/// homography (Heckbert closed form for a unit square) converted to a
/// `CATransform3D` on the content layer (anchor/position at origin,
/// 720×720 source bounds matching Android's 720px cover load), so the
/// motion cover lands corner-exact instead of affine-approximate and
/// needs no clip. The static cover sits under the motion layer, which
/// is transparent until its first frame, so the sleeve is never blank
/// while HLS buffers (Android hides the static cover when a motion
/// URL exists; visually equivalent once video starts, better before).
///
/// Title/controls are drawn by the parent above this view. Only the
/// two Android touch regions (sleeve / turntable) hit-test here; all
/// scene layers have hit testing disabled, so the lower area never
/// blocks the parent's controls.
struct YubaiSkinView: View {
    let context: PlayerSkinContext
    let callbacks: PlayerSkinCallbacks

    /// Animated 520 ms on cover change, like Android's
    /// `animateColorAsState(tween(520))` per palette colour.
    @State private var palette: YubaiPalette = .default

    private static let armFramePaths: [String] = (0...27).map {
        String(format: "yubai/arm/arm%03d.png", $0)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            // Android reference-space mapping (refW 750, refH 1624).
            let scale = max(w / 750, h / 1624)
            let drawW = 750 * scale
            let drawH = 1624 * scale
            let ox = (w - drawW) * 0.5
            // oy = 0: top-anchored.
            // ViewBuilder closures reject nested function declarations;
            // closures assigned to lets are equivalent here.
            let mapX: (CGFloat) -> CGFloat = { ox + $0 * drawW }
            let mapY: (CGFloat) -> CGFloat = { $0 * drawH }

            // Tilted sleeve quadrilateral (p0 top-left, p1 top-right,
            // p2 bottom-right, p3 bottom-left).
            let sleeveQuad = [
                CGPoint(x: mapX(0.032), y: mapY(0.089)),
                CGPoint(x: mapX(0.515), y: mapY(0.032)),
                CGPoint(x: mapX(0.576), y: mapY(0.242)),
                CGPoint(x: mapX(0.104), y: mapY(0.304)),
            ]

            // Platter disc slot.
            let discLeft = mapX(0.24533333)
            let discTop = mapY(0.27032020)
            let discW = 0.60 * drawW
            let discH = 0.19704433 * drawH
            let discCx = discLeft + discW * 0.5
            let discCy = discTop + discH * 0.5
            // Fit inside BG.png's silver platter lip & white halo.
            let discRadius = discW * 0.5 * 0.935
            let squashY = min(max(discH / discW, 0.4), 1.0)

            // Tonearm slot (268×346 in reference px = arm frame size).
            let armX = mapX(0.64266667)
            let armY = mapY(0.20135468)
            let armW = 0.35733333 * drawW
            let armH = 0.21305419 * drawH

            // Android touch regions: sleeve above 0.22·drawH,
            // turntable 0.22·drawH … 0.525·drawH.
            let turntableTop = min(max(0.22 * drawH, 0), h)
            let turntableBottom = min(max(0.525 * drawH, turntableTop + 1), h)

            ZStack(alignment: .topLeading) {
                backgroundScene(width: w, height: h, drawW: drawW, drawH: drawH, ox: ox)
                    .allowsHitTesting(false)

                // Sleeve cover (static + motion), perspective-mapped.
                YubaiSleeveQuadView(
                    image: context.image,
                    motionURL: context.motionURL,
                    motionActive: context.motionActive,
                    quad: sleeveQuad
                )
                .frame(width: w, height: h)
                .allowsHitTesting(false)

                // Spinning vinyl: rotate inside the vertical squash,
                // matching Android's translate → scale(1, squash) →
                // rotate(spinAngle) transform order.
                SkinRotatingDisc(isPlaying: context.isPlaying, degreesPerSecond: 24) {
                    discContent(radius: discRadius)
                }
                .scaleEffect(x: 1, y: squashY)
                .position(x: discCx, y: discCy)
                .allowsHitTesting(false)

                // 28-frame tonearm, 750 ms drop/lift.
                SkinSequenceArmView(
                    framePaths: Self.armFramePaths,
                    isPlaying: context.isPlaying,
                    duration: 0.75
                )
                .frame(width: armW, height: armH)
                .position(x: armX + armW * 0.5, y: armY + armH * 0.5)
                .allowsHitTesting(false)

                // Sleeve region: tap → lyrics, long-press → next skin,
                // no swipe (Android cover region has no drag handler).
                if turntableTop > 1 {
                    Color.clear
                        .frame(width: w, height: turntableTop)
                        .skinGestures(callbacks: callbacks, swipeEnabled: false) {
                            callbacks.onTapLyrics()
                        }
                        .position(x: w * 0.5, y: turntableTop * 0.5)
                }

                // Turntable region: tap → play/pause, swipe → skip
                // (left = next, right = previous), long-press → skin.
                Color.clear
                    .frame(width: w, height: turntableBottom - turntableTop)
                    .skinGestures(callbacks: callbacks, swipeEnabled: true) {
                        callbacks.onTogglePlay()
                    }
                    .position(x: w * 0.5, y: (turntableTop + turntableBottom) * 0.5)
            }
            .frame(width: w, height: h, alignment: .topLeading)
            // Compose tween(520) default easing is FastOutSlowIn
            // (cubic-bezier 0.4, 0, 0.2, 1).
            .animation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.52), value: palette)
        }
        .ignoresSafeArea()
        .onAppear { updatePalette() }
        .onChange(of: imageIdentity) { _ in updatePalette() }
    }

    private var imageIdentity: ObjectIdentifier? {
        context.image.map { ObjectIdentifier($0) }
    }

    private func updatePalette() {
        palette = YubaiPaletteExtractor.extract(image: context.image)
    }

    // MARK: - Background scene (BG.png + 幻彩 tint + highlight restore)

    @ViewBuilder
    private func backgroundScene(width w: CGFloat, height h: CGFloat,
                                 drawW: CGFloat, drawH: CGFloat, ox: CGFloat) -> some View {
        // Blending is confined to this group so the tint/highlight
        // passes composite only over BG.png, as in the Android Canvas,
        // and never over the sleeve/disc/arm drawn above it.
        ZStack(alignment: .topLeading) {
            if let bg = SkinAssets.image("yubai/BG.png") {
                Image(platformImage: bg)
                    .resizable()
                    .frame(width: drawW, height: drawH)
                    .position(x: ox + drawW * 0.5, y: drawH * 0.5)

                if !palette.isAchromatic {
                    // Multiply with soft MagicColor keeps the frosted
                    // plinth luminous while tinting wall & desk.
                    Rectangle()
                        .fill(YubaiRGB.white.lerp(to: palette.magicColor, fraction: 0.70).color)
                        .frame(width: w, height: h)
                        .blendMode(.multiply)
                    // Hue pass harmonises BG.png's warm beige undertone.
                    Rectangle()
                        .fill(palette.magicColor.color.opacity(0.24))
                        .frame(width: w, height: h)
                        .blendMode(.color)
                    // Bottom legibility scrim.
                    LinearGradient(
                        stops: [
                            Gradient.Stop(color: .clear, location: 0),
                            Gradient.Stop(color: .clear, location: 0.52),
                            Gradient.Stop(
                                color: palette.armMagicColor
                                    .lerp(to: palette.magicColor, fraction: 0.35)
                                    .color.opacity(0.50),
                                location: 1
                            ),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: w, height: h)
                } else {
                    LinearGradient(
                        stops: [
                            Gradient.Stop(color: .clear, location: 0),
                            Gradient.Stop(color: .clear, location: 0.50),
                            Gradient.Stop(color: YubaiRGB(hex: 0x4E4B45).color.opacity(0.42),
                                          location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: w, height: h)
                }

                // Restore pure white glow on plinth bevels & platter
                // halo: BG.png through the Android threshold colour
                // matrix (5.5·c − 4.5, threshold ≈ 0.82), screened at
                // alpha 0.92. Precomputed once with CIColorMatrix.
                if let highlight = YubaiHighlightImage.image {
                    Image(platformImage: highlight)
                        .resizable()
                        .frame(width: drawW, height: drawH)
                        .opacity(0.92)
                        .blendMode(.screen)
                        .position(x: ox + drawW * 0.5, y: drawH * 0.5)
                }
            } else {
                Rectangle()
                    .fill(palette.backgroundColor.color)
                    .frame(width: w, height: h)
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .compositingGroup()
    }

    // MARK: - Vinyl disc

    @ViewBuilder
    private func discContent(radius: CGFloat) -> some View {
        let diameter = radius * 2
        let labelRadius = radius * 0.42
        ZStack {
            // Radial disc body (gradient stops are fractions of the
            // disc radius, as in Android's Brush.radialGradient).
            RadialGradient(
                gradient: Gradient(stops: discGradientStops),
                center: .center,
                startRadius: 0,
                endRadius: radius
            )
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())

            // Specular groove highlights. Android tints the texture
            // white at alpha 0.30 (BlendMode.SrcIn) and draws it at
            // 0.38 (achromatic) / 0.50 (chromatic); a template image
            // in white 0.30 at the same opacity is the same math.
            if let groove = SkinAssets.image("yubai/recordLightingTexture.png") {
                Image(platformImage: groove)
                    .renderingMode(.template)
                    .resizable()
                    .foregroundColor(.white.opacity(0.30))
                    .frame(width: diameter, height: diameter)
                    .opacity(palette.isAchromatic ? 0.38 : 0.50)
            }

            // Centre cover label + dark ring (stroke centred at
            // labelRadius + 3, width 3).
            if let cover = context.image {
                Image(platformImage: cover)
                    .resizable()
                    .scaledToFill()
                    .frame(width: labelRadius * 2, height: labelRadius * 2)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(YubaiRGB(hex: 0x1F2024).color)
                    .frame(width: labelRadius * 2, height: labelRadius * 2)
            }
            Circle()
                .stroke(Color.black.opacity(0.28), lineWidth: 3)
                .frame(width: (labelRadius + 3) * 2, height: (labelRadius + 3) * 2)
        }
        .frame(width: diameter, height: diameter)
    }

    private var discGradientStops: [Gradient.Stop] {
        if palette.isAchromatic {
            // Glossy black vinyl.
            return [
                Gradient.Stop(color: YubaiRGB(hex: 0x202226).color, location: 0),
                Gradient.Stop(color: YubaiRGB(hex: 0x0D0E10).color, location: 0.55),
                Gradient.Stop(color: YubaiRGB(hex: 0x070809).color, location: 0.93),
                Gradient.Stop(color: YubaiRGB(hex: 0x3E4148).color, location: 0.985),
                Gradient.Stop(color: .clear, location: 1),
            ]
        }
        let disc = palette.discMagicColor
        let brightCore = disc.lerp(to: .white, fraction: 0.40)
        let outerGlow = disc.lerp(to: .white, fraction: 0.50)
        let rimEdge = disc.lerp(to: palette.armMagicColor, fraction: 0.55)
        return [
            Gradient.Stop(color: brightCore.color, location: 0),
            Gradient.Stop(color: disc.color, location: 0.46),
            Gradient.Stop(color: disc.lerp(to: outerGlow, fraction: 0.40).color, location: 0.82),
            Gradient.Stop(color: outerGlow.color, location: 0.94),
            Gradient.Stop(color: rimEdge.color, location: 0.99),
            Gradient.Stop(color: .clear, location: 1),
        ]
    }
}

// MARK: - Palette (幻彩 colour map)

/// sRGB colour with Compose `Color.lerp` semantics (per-component).
private struct YubaiRGB: Equatable {
    var r: Double
    var g: Double
    var b: Double

    static let white = YubaiRGB(r: 1, g: 1, b: 1)

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(hex: UInt32) {
        self.init(
            r: Double((hex >> 16) & 0xFF) / 255,
            g: Double((hex >> 8) & 0xFF) / 255,
            b: Double(hex & 0xFF) / 255
        )
    }

    var color: Color { Color(red: r, green: g, blue: b) }

    func lerp(to other: YubaiRGB, fraction: Double) -> YubaiRGB {
        YubaiRGB(
            r: r + (other.r - r) * fraction,
            g: g + (other.g - g) * fraction,
            b: b + (other.b - b) * fraction
        )
    }
}

private struct YubaiPalette: Equatable {
    var foregroundColor: YubaiRGB
    var backgroundColor: YubaiRGB
    var discMagicColor: YubaiRGB
    var armMagicColor: YubaiRGB
    var magicColor: YubaiRGB
    var magicColor1: YubaiRGB
    var isAchromatic: Bool

    static let `default` = YubaiPalette(
        foregroundColor: YubaiRGB(hex: 0x050505),
        backgroundColor: YubaiRGB(hex: 0xDBDDE0),
        discMagicColor: YubaiRGB(hex: 0x737475),
        armMagicColor: YubaiRGB(hex: 0x262626),
        magicColor: YubaiRGB(hex: 0xAFAFB2),
        magicColor1: YubaiRGB(hex: 0xC8C8CC),
        isAchromatic: true
    )
}

/// Port of Android `YubaiThemeAssets.extractPalette`: sample the cover
/// at 40×40, histogram vivid pixels into 72 hue bins (5° each) weighted
/// by √s·(0.45 + 0.55·v), then look the dominant hue up in the bundled
/// `iridescentRecordLight_colorMap.csv`. `context.accent` is not used;
/// the palette is derived from the cover exactly as on Android.
private enum YubaiPaletteExtractor {
    private struct Row {
        var isAchromatic: Bool
        var hueMin: Int
        var hueMax: Int
        var foregroundColor: YubaiRGB
        var backgroundColor: YubaiRGB
        var discMagicColor: YubaiRGB
        var armMagicColor: YubaiRGB
        var magicColor: YubaiRGB
        var magicColor1: YubaiRGB

        var palette: YubaiPalette {
            YubaiPalette(
                foregroundColor: foregroundColor,
                backgroundColor: backgroundColor,
                discMagicColor: discMagicColor,
                armMagicColor: armMagicColor,
                magicColor: magicColor,
                magicColor1: magicColor1,
                isAchromatic: isAchromatic
            )
        }
    }

    private static let rows: [Row] = loadColorMap()

    static func extract(image: PlatformImage?) -> YubaiPalette {
        guard let image, !rows.isEmpty, let pixels = samplePixels(image) else {
            return .default
        }

        var hueBins = [Double](repeating: 0, count: 72)
        var vividCount = 0
        var totalWeight = 0.0
        var satSum = 0.0
        var valSum = 0.0

        for (r, g, b) in pixels {
            let (h, s, v) = hsv(r: r, g: g, b: b)
            let sat = s * 100
            let val = v * 100
            satSum += sat
            valSum += val
            if sat >= 6, val >= 16, !(sat < 10 && val > 94) {
                // √s so large pastel covers aren't overwhelmed by
                // small dark accents.
                let weight = (sat / 100).squareRoot() * (0.45 + 0.55 * (val / 100))
                let bin = min(max(Int(h / 5), 0), 71)
                hueBins[bin] += weight
                totalWeight += weight
                vividCount += 1
            }
        }

        let count = Double(pixels.count)
        let avgSat = satSum / count
        let avgVal = valSum / count
        let vividRatio = Double(vividCount) / count

        if avgSat < 10 || avgVal < 12 || vividRatio < 0.08 || totalWeight <= 0.01 {
            return rows.first(where: { $0.isAchromatic })?.palette ?? .default
        }

        var bestBin = 0
        var bestWeight = -1.0
        for i in hueBins.indices where hueBins[i] > bestWeight {
            bestWeight = hueBins[i]
            bestBin = i
        }
        let dominantHue = min(max(bestBin * 5 + 2, 0), 360)

        let matched = rows.first(where: {
                !$0.isAchromatic && dominantHue >= $0.hueMin && dominantHue <= $0.hueMax
            })
            ?? rows.first(where: { !$0.isAchromatic && $0.hueMin == 0 && $0.hueMax == 0 })
            ?? rows.first(where: {
                !$0.isAchromatic && abs(dominantHue - ($0.hueMin + $0.hueMax) / 2) <= 20
            })
        return matched?.palette ?? .default
    }

    /// 40×40 stretch sample, like Android's `createScaledBitmap`.
    /// Alpha is ignored (Android `colorToHSV` ignores it too); the
    /// premultiplied context only matters for translucent covers.
    private static func samplePixels(_ image: PlatformImage) -> [(Double, Double, Double)]? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40), format: format)
        let scaled = renderer.image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        guard let cgImage = scaled.cgImage,
              let context = CGContext(
                data: nil,
                width: 40,
                height: 40,
                bitsPerComponent: 8,
                bytesPerRow: 40 * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let data = context.data
        else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 40, height: 40))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<(40 * 40)).map { i in
            (Double(bytes[i * 4]) / 255,
             Double(bytes[i * 4 + 1]) / 255,
             Double(bytes[i * 4 + 2]) / 255)
        }
    }

    /// Android `Color.colorToHSV`: h in 0…360, s/v in 0…1.
    private static func hsv(r: Double, g: Double, b: Double) -> (Double, Double, Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        var h = 0.0
        if delta > 0 {
            if maxC == r {
                h = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                h = 60 * ((b - r) / delta + 2)
            } else {
                h = 60 * ((r - g) / delta + 4)
            }
            if h < 0 { h += 360 }
        }
        let s = maxC == 0 ? 0 : delta / maxC
        return (h, s, maxC)
    }

    private static func loadColorMap() -> [Row] {
        guard let url = SkinAssets.url(for: "yubai/iridescentRecordLight_colorMap.csv"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        // Column indices match Android: 1 condition, 2/3 hue range,
        // 4 foreground, 5 background, 6 discMagic (style1),
        // 11 armMagic, 13 MagicColor, 14 MagicColor1.
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst()
            .compactMap { line -> Row? in
                let cols = line.split(separator: ",", omittingEmptySubsequences: false)
                guard cols.count >= 12 else { return nil }
                let foreground = parseHex(cols[4], orFallback: 0x050505)
                let background = parseHex(cols[5], orFallback: 0xDBDDE0)
                return Row(
                    isAchromatic: cols[1].trimmingCharacters(in: .whitespaces) == "achromatic",
                    hueMin: Int(cols[2].trimmingCharacters(in: .whitespaces)) ?? 0,
                    hueMax: Int(cols[3].trimmingCharacters(in: .whitespaces)) ?? 0,
                    foregroundColor: foreground,
                    backgroundColor: background,
                    discMagicColor: parseHex(cols[6], orFallback: 0x737475),
                    armMagicColor: parseHex(cols[11], orFallback: 0x262626),
                    magicColor: cols.count > 13 ? parseHex(cols[13], fallback: nil) ?? foreground : foreground,
                    magicColor1: cols.count > 14 ? parseHex(cols[14], fallback: nil) ?? background : background
                )
            }
    }

    private static func parseHex(_ raw: Substring, fallback: UInt32?) -> YubaiRGB? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        if let value = UInt32(trimmed, radix: 16) {
            return YubaiRGB(hex: value)
        }
        return fallback.map { YubaiRGB(hex: $0) }
    }

    private static func parseHex(_ raw: Substring, orFallback fallback: UInt32) -> YubaiRGB {
        parseHex(raw, fallback: fallback) ?? YubaiRGB(hex: fallback)
    }
}

// MARK: - BG highlight threshold image

/// BG.png through Android's highlight colour matrix
/// (diag 5.5, offset −4.5·255), computed once. The CIContext working
/// space is pinned to sRGB so the matrix runs in gamma space like
/// Android's, not linear.
private enum YubaiHighlightImage {
    static let image: PlatformImage? = make()

    private static func make() -> PlatformImage? {
        guard let bg = SkinAssets.image("yubai/BG.png"),
              let input = CIImage(image: bg),
              let filter = CIFilter(name: "CIColorMatrix")
        else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: 5.5, y: 0, z: 0, w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: 0, y: 5.5, z: 0, w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 5.5, w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        filter.setValue(CIVector(x: -4.5, y: -4.5, z: -4.5, w: 0), forKey: "inputBiasVector")
        guard let output = filter.outputImage else { return nil }
        var options: [CIContextOption: Any] = [:]
        if let srgb = CGColorSpace(name: CGColorSpace.sRGB) {
            options[.workingColorSpace] = srgb
        }
        let context = CIContext(options: options)
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return PlatformImage(cgImage: cgImage, scale: bg.scale, orientation: bg.imageOrientation)
    }
}

// MARK: - Sleeve quad (perspective-mapped cover / motion artwork)

/// Hosts the static cover (UIImageView, stretched to the quad exactly
/// like Android's `drawBitmap` under `setPolyToPoly`) and, when a
/// motion URL exists, `MotionArtworkView` in a hosting controller
/// above it. Both content views share 720×720 bounds with anchor and
/// position at the origin, so the layer transform is precisely the
/// homography from source square to sleeve quad. A non-square motion
/// video is centre-cropped by MotionArtworkView's aspect-fill, which
/// matches Android's crop-to-square before mapping.
private struct YubaiSleeveQuadView: UIViewRepresentable {
    let image: PlatformImage?
    let motionURL: URL?
    let motionActive: Bool
    /// Sleeve corners in container coordinates: TL, TR, BR, BL.
    let quad: [CGPoint]

    /// Android loads the cover at 720px; the motion source is mapped
    /// from the same square.
    private static let sourceSide: CGFloat = 720

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = false
        context.coordinator.attach(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.configure(
            image: image,
            motionURL: motionURL,
            motionActive: motionActive,
            transform: Self.homographyTransform(quad: quad, sourceSide: Self.sourceSide)
        )
    }

    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    /// Homography mapping (0,0), (S,0), (S,S), (0,S) onto `quad`,
    /// as a CATransform3D. Closed form for a unit square (Heckbert),
    /// then scaled by 1/S. CATransform3D point mapping is
    /// x' = m11·x + m21·y + m41, y' = m12·x + m22·y + m42,
    /// w' = m14·x + m24·y + m44, with a perspective divide by w'.
    static func homographyTransform(quad: [CGPoint], sourceSide s: CGFloat) -> CATransform3D {
        guard quad.count == 4, s > 0 else { return CATransform3DIdentity }
        let (x0, y0) = (quad[0].x, quad[0].y)
        let (x1, y1) = (quad[1].x, quad[1].y)
        let (x2, y2) = (quad[2].x, quad[2].y)
        let (x3, y3) = (quad[3].x, quad[3].y)
        let dx1 = x1 - x2
        let dx2 = x3 - x2
        let dx3 = x0 - x1 + x2 - x3
        let dy1 = y1 - y2
        let dy2 = y3 - y2
        let dy3 = y0 - y1 + y2 - y3
        let denom = dx1 * dy2 - dx2 * dy1
        var g: CGFloat = 0
        var h: CGFloat = 0
        if abs(denom) > 0.000001 {
            g = (dx3 * dy2 - dx2 * dy3) / denom
            h = (dx1 * dy3 - dx3 * dy1) / denom
        }
        let a = x1 - x0 + g * x1
        let b = x3 - x0 + h * x3
        let c = x0
        let d = y1 - y0 + g * y1
        let e = y3 - y0 + h * y3
        let f = y0
        var t = CATransform3DIdentity
        t.m11 = a / s
        t.m21 = b / s
        t.m41 = c
        t.m12 = d / s
        t.m22 = e / s
        t.m42 = f
        t.m14 = g / s
        t.m24 = h / s
        t.m44 = 1
        return t
    }

    final class Coordinator {
        private weak var container: UIView?
        private let imageView = UIImageView()
        private var hostingController: UIHostingController<AnyView>?
        private var lastMotionURL: URL?
        private var lastMotionActive: Bool?

        func attach(to container: UIView) {
            self.container = container
            imageView.contentMode = .scaleToFill
            imageView.backgroundColor = .clear
            imageView.isUserInteractionEnabled = false
            imageView.autoresizingMask = []
            container.addSubview(imageView)
        }

        func configure(image: PlatformImage?, motionURL: URL?,
                       motionActive: Bool, transform: CATransform3D) {
            guard let container else { return }
            imageView.image = image
            imageView.isHidden = image == nil
            applyGeometry(to: imageView, transform: transform)

            if let motionURL {
                let hosting: UIHostingController<AnyView>
                if let existing = hostingController {
                    hosting = existing
                } else {
                    hosting = UIHostingController(rootView: AnyView(EmptyView()))
                    hosting.view.backgroundColor = .clear
                    hosting.view.isUserInteractionEnabled = false
                    hosting.view.autoresizingMask = []
                    hostingController = hosting
                    container.addSubview(hosting.view)
                }
                // Only touch rootView when its inputs change, so
                // unrelated SwiftUI updates don't churn the player.
                if lastMotionURL != motionURL || lastMotionActive != motionActive {
                    lastMotionURL = motionURL
                    lastMotionActive = motionActive
                    hosting.rootView = AnyView(
                        MotionArtworkView(url: motionURL, isActive: motionActive)
                            .ignoresSafeArea()
                    )
                }
                hosting.view.isHidden = false
                applyGeometry(to: hosting.view, transform: transform)
                container.bringSubviewToFront(hosting.view)
            } else {
                lastMotionURL = nil
                lastMotionActive = nil
                hostingController?.view.isHidden = true
                hostingController?.rootView = AnyView(EmptyView())
            }
        }

        func teardown() {
            hostingController?.rootView = AnyView(EmptyView())
            hostingController?.view.removeFromSuperview()
            hostingController = nil
        }

        /// Bounds/anchor/position are set directly (never `frame`,
        /// which is undefined under a non-identity transform): with
        /// anchor and position at the origin, layer points map as
        /// `transform · p` into container coordinates.
        private func applyGeometry(to view: UIView, transform: CATransform3D) {
            view.bounds = CGRect(x: 0, y: 0,
                                 width: YubaiSleeveQuadView.sourceSide,
                                 height: YubaiSleeveQuadView.sourceSide)
            view.layer.anchorPoint = .zero
            view.layer.position = .zero
            view.layer.minificationFilter = .trilinear
            view.layer.transform = transform
        }
    }
}
#endif
