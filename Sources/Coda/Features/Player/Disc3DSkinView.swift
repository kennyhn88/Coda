import SwiftUI

#if os(iOS)
import UIKit

/// 3D唱片 skin (Android Player3dDiscOverlay, OpenGL jewel case),
/// approximated with SwiftUI `rotation3DEffect`: a transparent jewel
/// case in the upper ~62% of the portrait artwork area, printed CD
/// spinning in the tray under a glass lid, printed spine on the left,
/// drag horizontally to rotate; past ~90° it flips to the back cover
/// (two-column tracklist, 14 per page, pager, fake UPC barcode).
/// Releasing springs to the front (18°) or back (162°) detent.
/// Static cover only, like Android (no motion artwork).
///
/// Geometry follows the Android renderer: case 2.08 x 1.80, depth
/// 0.172, disc diameter 1.58 offset +0.12 right of centre, initial
/// rotY 18° / rotX -6°, drag 0.45°/px horizontal, 0.35°/px vertical,
/// disc spin 52°/s while playing. Android itself free-spins with
/// inertia; the detent spring is the requested SwiftUI behaviour.
struct Disc3DSkinView: View {
    let context: PlayerSkinContext
    let callbacks: PlayerSkinCallbacks

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Android renderer state: rotY 18, rotX -6 at rest.
    @State private var rotY: Double = 18 // frontDetent
    @State private var rotX: Double = -6 // restRotX
    @State private var dragStartRotY: Double?
    @State private var dragStartRotX: Double?
    @State private var dragMode: DragMode = .undecided
    @State private var isDragging = false
    @State private var lastDragEndedAt: Date?
    @State private var lastDragDistance: CGFloat = 0
    @State private var page = 0
    @State private var pageDragOffset: CGFloat = 0

    private enum DragMode { case undecided, rotate, page }

    private static let frontDetent: Double = 18
    private static let backDetent: Double = 162
    private static let restRotX: Double = -6
    private static let caseAspect: CGFloat = 2.08 / 1.80
    private static let depthRatio: CGFloat = 0.172 / 2.08 // of case width
    private static let perPage = 14

    private var rotYRad: Double { rotY * .pi / 180 }
    private var isFrontFacing: Bool { cos(rotYRad) > 0 }
    private var totalPages: Int {
        max(1, (context.queue.count + Self.perPage - 1) / Self.perPage)
    }
    private var safePage: Int { min(max(page, 0), totalPages - 1) }

    var body: some View {
        GeometryReader { geo in
            // Case lives in the upper ~62%; title/controls are drawn by
            // the parent over the lower area.
            let caseW = min(geo.size.width * 0.90,
                            geo.size.height * 0.56 * Self.caseAspect)
            let caseSize = CGSize(width: caseW, height: caseW / Self.caseAspect)
            let centerY = geo.size.height * 0.34

            ZStack {
                // Empty-area touch layer (upper area only, so the
                // parent's lower controls stay reachable; Android
                // passthroughBelowRatio). The case sits above it and
                // carries the same gestures.
                Color.clear
                    .frame(width: geo.size.width, height: geo.size.height * 0.68)
                    .contentShape(Rectangle())
                    .skinGestures(callbacks: callbacks, swipeEnabled: false) { handleTap() }
                    .simultaneousGesture(rotationDrag)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                glowAndShadow(caseSize: caseSize, centerY: centerY, width: geo.size.width)

                caseAssembly(caseSize: caseSize)
                    .position(x: geo.size.width / 2, y: centerY)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear { syncPageToCurrentTrack() }
        .onChange(of: context.currentTrackID) { _ in syncPageToCurrentTrack() }
        .onChange(of: context.queue.count) { _ in
            page = min(max(page, 0), totalPages - 1)
            syncPageToCurrentTrack()
        }
    }

    // MARK: - Scene

    private func glowAndShadow(caseSize: CGSize, centerY: CGFloat, width: CGFloat) -> some View {
        let foreshorten = CGFloat(abs(cos(rotYRad)))
        return ZStack {
            Circle()
                .fill(context.accent.opacity(0.22))
                .frame(width: caseSize.width * 1.05, height: caseSize.width * 1.05)
                .blur(radius: 55)
                .position(x: width / 2, y: centerY)
            Ellipse()
                .fill(Color.black.opacity(0.38))
                .frame(width: caseSize.width * (0.45 + 0.5 * foreshorten),
                       height: caseSize.height * 0.07)
                .blur(radius: 16)
                .position(x: width / 2,
                          y: centerY + caseSize.height / 2 + caseSize.height * 0.045)
        }
        .allowsHitTesting(false)
    }

    /// Front/back face plus the projected side/top walls. The face is
    /// one flat view turned with rotation3DEffect; walls are flat
    /// strips whose projected widths are depth * sin(angle), placed at
    /// the foreshortened face edge. SwiftUI's positive Y rotation turns
    /// the right edge toward the viewer, opposite the Android GL
    /// convention (positive rotY shows the left spine), so the applied
    /// angle is negated; same for X.
    private func caseAssembly(caseSize: CGSize) -> some View {
        let sinY = sin(rotYRad)
        let cosY = cos(rotYRad)
        let wallW = caseSize.width * Self.depthRatio * CGFloat(abs(sinY))
        // Spine wall (local -x face) is visible for rotY in (0, 180);
        // it sits screen-left before 90°, screen-right after.
        let spineWallVisible = sinY > 0
        let wallOnLeft = (sinY * cosY) > 0
        let faceHalfW = caseSize.width / 2 * CGFloat(abs(cosY))
        let wallCenterX = (wallOnLeft ? -1 : 1) * (faceHalfW + wallW / 2 - 2)

        let rotXRad = rotX * .pi / 180
        let topWallH = caseSize.width * Self.depthRatio * CGFloat(abs(sin(rotXRad)))
        let wallOnTop = rotX > 0
        let faceHalfH = caseSize.height / 2 * CGFloat(abs(cos(rotXRad)))
        let topWallCenterY = (wallOnTop ? -1 : 1) * (faceHalfH + topWallH / 2 - 2)

        return ZStack {
            if topWallH > 0.5 {
                LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08),
                                        .black.opacity(0.25)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(width: faceHalfW * 2 + wallW, height: topWallH + 2)
                    .offset(x: wallOnLeft ? -wallW / 2 : wallW / 2, y: topWallCenterY)
            }

            if wallW > 0.5 {
                Group {
                    if spineWallVisible {
                        DiscSpineStrip(width: wallW, height: caseSize.height,
                                       album: spineAlbum, artist: context.artist,
                                       catalog: catalogTag, accent: context.accent,
                                       image: nil, fontScale: 0.9)
                    } else {
                        DiscClearEdge(width: wallW, height: caseSize.height)
                    }
                }
                .frame(width: wallW, height: caseSize.height * CGFloat(abs(cos(rotXRad))))
                .clipped()
                .offset(x: wallCenterX)
            }

            Group {
                if isFrontFacing {
                    DiscCaseFront(context: context, size: caseSize, rotY: rotY,
                                  album: spineAlbum, catalog: catalogTag)
                } else {
                    DiscCaseBack(context: context, size: caseSize, rotY: rotY,
                                 album: spineAlbum, catalog: catalogTag,
                                 page: safePage, totalPages: totalPages,
                                 pageDragOffset: pageDragOffset,
                                 onPlayTrack: { playTrack($0) },
                                 onChangePage: { changePage(by: $0) })
                }
            }
            .frame(width: caseSize.width, height: caseSize.height)
            .compositingGroup()
            .rotation3DEffect(.degrees(isFrontFacing ? -rotY : 180 - rotY),
                              axis: (x: 0, y: 1, z: 0), perspective: 0.35)
            .rotation3DEffect(.degrees(-rotX),
                              axis: (x: 1, y: 0, z: 0), perspective: 0.35)
        }
        .frame(width: caseSize.width, height: caseSize.height)
        .contentShape(Rectangle())
        .skinGestures(callbacks: callbacks, swipeEnabled: false) { handleTap() }
        .simultaneousGesture(rotationDrag)
    }

    private var spineAlbum: String {
        if !context.album.isEmpty { return context.album }
        return context.title.isEmpty ? "MEILOX" : context.title
    }

    private var catalogTag: String {
        context.queue.isEmpty ? "CD" : "\(context.queue.count)T·CD"
    }

    // MARK: - Gestures

    private var rotationDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in handleDragChanged(value) }
            .onEnded { value in handleDragEnded(value) }
    }

    private func handleTap() {
        // Tap on the front (case or empty area) opens lyrics; taps on
        // the back are for track rows / pager buttons.
        guard cos(rotYRad) > 0.25, !isDragging else { return }
        if let lastDragEndedAt, Date().timeIntervalSince(lastDragEndedAt) < 0.35,
           lastDragDistance > 12 { return }
        callbacks.onTapLyrics()
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        if dragStartRotY == nil {
            // Normalise so detent maths stays near 0...360.
            rotY = rotY.truncatingRemainder(dividingBy: 360)
            if rotY < 0 { rotY += 360 }
            dragStartRotY = rotY
            dragStartRotX = rotX
            dragMode = .undecided
        }
        guard let startY = dragStartRotY, let startX = dragStartRotX else { return }
        let dx = value.translation.width
        let dy = value.translation.height

        if dragMode == .undecided, max(abs(dx), abs(dy)) > 16 {
            // On the back, a mostly-vertical drag pages the tracklist
            // (Android pager chevrons are vertical); horizontal rotates.
            dragMode = (!isFrontFacing && abs(dy) > abs(dx) * 1.3) ? .page : .rotate
        }

        switch dragMode {
        case .page:
            isDragging = true
            pageDragOffset = min(max(dy * 0.25, -26), 26)
        case .rotate:
            isDragging = max(abs(dx), abs(dy)) > 12
            rotY = startY + Double(dx) * 0.45
            rotX = min(max(startX + Double(dy) * 0.35, -40), 40)
        case .undecided:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        let dx = value.translation.width
        let dy = value.translation.height
        let distance = max(abs(dx), abs(dy))
        let mode = dragMode
        let startY = dragStartRotY ?? rotY
        dragStartRotY = nil
        dragStartRotX = nil
        dragMode = .undecided
        isDragging = false
        lastDragEndedAt = Date()
        lastDragDistance = distance

        if mode == .page {
            withAnimation(.easeOut(duration: 0.25)) { pageDragOffset = 0 }
            if dy < -45 { changePage(by: 1, force: true) }
            else if dy > 45 { changePage(by: -1, force: true) }
            return
        }
        guard distance > 4 else { return }

        // Fling projection, then spring to the nearest front/back
        // detent (crossing ~90° flips the case).
        let fling = Double(value.predictedEndTranslation.width - dx) * 0.45 * 0.55
        let projected = rotY + min(max(fling, -420), 420)
        let target = Self.nearestDetent(to: projected)
        let flipped = (cos(target * .pi / 180) < 0) != (cos(startY * .pi / 180) < 0)
        if flipped {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                   : .spring(response: 0.55, dampingFraction: 0.78)) {
            rotY = target
            rotX = Self.restRotX
        }
    }

    private static func nearestDetent(to angle: Double) -> Double {
        var best = frontDetent
        var bestDistance = Double.greatestFiniteMagnitude
        for k in -2...2 {
            for detent in [frontDetent + 360 * Double(k),
                           backDetent + 360 * Double(k)] {
                let distance = abs(detent - angle)
                if distance < bestDistance {
                    bestDistance = distance
                    best = detent
                }
            }
        }
        return best
    }

    // MARK: - Back actions (suppressed right after a rotate/page drag,
    // so releasing a drag over a row never plays it)

    private var actionsSuppressed: Bool {
        if isDragging { return true }
        if let lastDragEndedAt, Date().timeIntervalSince(lastDragEndedAt) < 0.3,
           lastDragDistance > 12 { return true }
        return false
    }

    private func playTrack(_ track: Track) {
        guard !actionsSuppressed else { return }
        callbacks.onPlayTrack(track)
    }

    private func changePage(by delta: Int, force: Bool = false) {
        guard force || !actionsSuppressed else { return }
        let next = min(max(safePage + delta, 0), totalPages - 1)
        guard next != safePage else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeInOut(duration: 0.25)) { page = next }
    }

    private func syncPageToCurrentTrack() {
        guard let currentTrackID = context.currentTrackID,
              let index = context.queue.firstIndex(where: { $0.id == currentTrackID })
        else { return }
        page = min(index / Self.perPage, totalPages - 1)
    }
}

// MARK: - Front face: tray + printed disc + glass lid

private struct DiscCaseFront: View {
    let context: PlayerSkinContext
    let size: CGSize
    let rotY: Double
    let album: String
    let catalog: String

    var body: some View {
        let w = size.width
        let h = size.height
        let discD = h * (1.58 / 1.80)
        let discOffsetX = w * (0.12 / 2.08)
        let corner = h * 0.025
        let sheenShift = CGFloat(sin(rotY * .pi / 180))

        ZStack {
            // Translucent smoky tray.
            RoundedRectangle(cornerRadius: corner)
                .fill(LinearGradient(
                    colors: [.white.opacity(0.16), .white.opacity(0.05),
                             .black.opacity(0.20), .white.opacity(0.10)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: corner)
                .fill(context.accent.opacity(0.10))

            // Recessed CD well ring behind the disc.
            Circle()
                .stroke(LinearGradient(colors: [.white.opacity(0.45),
                                                .black.opacity(0.25),
                                                .white.opacity(0.35)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 3)
                .frame(width: discD * 1.045, height: discD * 1.045)
                .offset(x: discOffsetX)

            DiscFace(image: context.image, accent: context.accent,
                     isPlaying: context.isPlaying, silver: false, diameter: discD)
                .offset(x: discOffsetX)

            // Left ribbed rail + printed spine inlay + hinge ridge
            // (Android tray texture x 0...116 of 1024).
            HStack(spacing: 0) {
                DiscRibbedRail(width: w * 0.033, height: h)
                DiscSpineStrip(width: w * 0.069, height: h * 0.976,
                               album: album, artist: context.artist,
                               catalog: catalog, accent: context.accent,
                               image: context.image, fontScale: 0.78)
                LinearGradient(colors: [.black.opacity(0.35), .white.opacity(0.5),
                                        .black.opacity(0.3)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: w * 0.011, height: h)
                Spacer(minLength: 0)
            }

            // Booklet-stopper tabs + right latch notch.
            VStack {
                HStack(spacing: w * 0.42) {
                    DiscStopperTab(width: w * 0.058, height: h * 0.017)
                    DiscStopperTab(width: w * 0.058, height: h * 0.017)
                }
                Spacer()
                HStack(spacing: w * 0.42) {
                    DiscStopperTab(width: w * 0.058, height: h * 0.017)
                    DiscStopperTab(width: w * 0.058, height: h * 0.017)
                }
            }
            .padding(.vertical, h * 0.012)
            .offset(x: w * 0.06)
            RoundedRectangle(cornerRadius: 3)
                .fill(Color.black.opacity(0.30))
                .frame(width: w * 0.013, height: h * 0.07)
                .offset(x: w / 2 - w * 0.011)

            // Glass lid: FX screen texture + travelling sheen + frame.
            DiscGlassOverlay(size: size, corner: corner, sheenShift: sheenShift)
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }
}

// MARK: - Back face: silver disc under dark wash + tracklist

private struct DiscCaseBack: View {
    let context: PlayerSkinContext
    let size: CGSize
    let rotY: Double
    let album: String
    let catalog: String
    let page: Int
    let totalPages: Int
    let pageDragOffset: CGFloat
    let onPlayTrack: (Track) -> Void
    let onChangePage: (Int) -> Void

    private struct IndexedTrack: Identifiable {
        let index: Int
        let track: Track
        var id: Int { index }
    }

    var body: some View {
        let w = size.width
        let h = size.height
        let discD = h * (1.58 / 1.80)
        let corner = h * 0.025
        let sheenShift = CGFloat(sin(rotY * .pi / 180))

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: corner)
                .fill(LinearGradient(colors: [.white.opacity(0.14),
                                              .black.opacity(0.22),
                                              .white.opacity(0.08)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))

            // Silver data side of the disc, mirrored offset, under a
            // dark wash so the white tracklist stays readable.
            DiscFace(image: nil, accent: context.accent,
                     isPlaying: context.isPlaying, silver: true, diameter: discD)
                .offset(x: w / 2 - w * (0.12 / 2.08) - discD / 2,
                        y: (h - discD) / 2)
            Circle()
                .stroke(Color.white.opacity(0.28), lineWidth: 2.5)
                .frame(width: discD * 1.045, height: discD * 1.045)
                .offset(x: w / 2 - w * (0.12 / 2.08) - discD * 1.045 / 2,
                        y: (h - discD * 1.045) / 2)
            Rectangle()
                .fill(Color.black.opacity(0.34))
                .frame(width: w * 0.865, height: h)

            tracklistContent(width: w, height: h)

            if totalPages > 1 {
                pager(height: h)
                    .offset(x: w * 0.795, y: h * 0.36)
            }

            // Spine chamber on the right (Android back texture
            // x 886...1018 of 1024) + hinge ridge.
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(colors: [.black.opacity(0.35), .white.opacity(0.55),
                                        .black.opacity(0.3)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: w * 0.011, height: h)
                DiscSpineStrip(width: w * 0.122, height: h * 0.98,
                               album: album, artist: context.artist,
                               catalog: catalog, accent: context.accent,
                               image: context.image, fontScale: 0.9)
                DiscRibbedRail(width: w * 0.018, height: h)
            }
            .frame(width: w, height: h)

            DiscGlassOverlay(size: size, corner: corner, sheenShift: sheenShift)
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }

    private func tracklistContent(width w: CGFloat, height h: CGFloat) -> some View {
        let perPage = 14
        let start = page * perPage
        let visible = Array(context.queue.dropFirst(start).prefix(perPage))
        let indexed = visible.enumerated().map {
            IndexedTrack(index: start + $0.offset, track: $0.element)
        }
        // Android: two columns once there are >= 2 tracks; a full page
        // splits 7/7, a short final page splits ceil(n/2) / rest.
        let leftCount = totalPages > 1 ? 7 : (indexed.count + 1) / 2
        let left = Array(indexed.prefix(leftCount))
        let right = Array(indexed.dropFirst(leftCount))
        let contentW = w * (totalPages > 1 ? 0.735 : 0.79)

        return VStack(alignment: .leading, spacing: 0) {
            Text(album)
                .font(.system(size: h * 0.058, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .shadow(color: .black.opacity(0.65), radius: 4, y: 1)
            Text(context.artist.isEmpty ? " " : context.artist)
                .font(.system(size: h * 0.037, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                .padding(.top, h * 0.008)

            Group {
                if indexed.isEmpty {
                    Text(context.title.isEmpty ? "Now Playing" : context.title)
                        .font(.system(size: h * 0.034, weight: .medium))
                        .foregroundColor(.white.opacity(0.95))
                        .lineLimit(1)
                        .frame(height: h * 0.078, alignment: .leading)
                } else {
                    HStack(alignment: .top, spacing: w * 0.023) {
                        trackColumn(left, width: (contentW - w * 0.023) / 2, height: h)
                        trackColumn(right, width: (contentW - w * 0.023) / 2, height: h)
                    }
                }
            }
            .padding(.top, h * 0.032)
            .offset(y: pageDragOffset)

            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: w * 0.02) {
                Text(bottomInfo)
                    .font(.system(size: h * 0.025, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DiscBarcode(seedText: album + context.artist + context.title,
                            width: w * 0.20, height: h * 0.088)
            }
        }
        .frame(width: contentW, alignment: .topLeading)
        .padding(.leading, w * 0.049)
        .padding(.vertical, h * 0.042)
        .frame(height: h, alignment: .topLeading)
    }

    private var bottomInfo: String {
        var parts: [String] = []
        if !context.artist.isEmpty { parts.append(context.artist) }
        if !context.album.isEmpty { parts.append(context.album) }
        if !context.queue.isEmpty { parts.append("\(context.queue.count) 首") }
        return parts.joined(separator: " · ")
    }

    private func trackColumn(_ tracks: [IndexedTrack], width: CGFloat,
                             height h: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tracks) { item in
                trackRow(item, width: width, height: h)
            }
            if tracks.count < 7 {
                Spacer(minLength: 0)
                    .frame(height: h * 0.078 * CGFloat(7 - tracks.count))
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    private func trackRow(_ item: IndexedTrack, width: CGFloat,
                          height h: CGFloat) -> some View {
        let isCurrent = item.track.id == context.currentTrackID
        let isFavorite = context.favoriteIDs.contains(item.track.id)
        return Button {
            onPlayTrack(item.track)
        } label: {
            HStack(spacing: h * 0.012) {
                ZStack {
                    if isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: h * 0.030))
                            .foregroundColor(.red.opacity(0.9))
                            .shadow(color: .black.opacity(0.55), radius: 3)
                    }
                    if isCurrent {
                        Image(systemName: context.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: h * 0.026, weight: .bold))
                            .foregroundColor(.white)
                    } else if !isFavorite {
                        Text(String(format: "%02d", item.index + 1))
                            .font(.system(size: h * 0.026, design: .monospaced))
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
                .frame(width: h * 0.052)
                Text(item.track.name)
                    .font(.system(size: h * 0.034,
                                  weight: isCurrent ? .bold : .medium))
                    .foregroundColor(.white.opacity(isCurrent ? 1 : 0.96))
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, h * 0.010)
            .frame(width: width, height: h * 0.078, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: h * 0.012)
                    .fill(Color.white.opacity(isCurrent ? 0.30 : 0.001))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.track.name)
    }

    private func pager(height h: CGFloat) -> some View {
        VStack(spacing: h * 0.012) {
            Button { onChangePage(-1) } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: h * 0.032, weight: .semibold))
                    .foregroundColor(.white.opacity(page > 0 ? 0.95 : 0.30))
                    .frame(width: h * 0.07, height: h * 0.07)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(page <= 0)
            .accessibilityLabel("上一页")
            Text("\(page + 1)/\(totalPages)")
                .font(.system(size: h * 0.025, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
            Button { onChangePage(1) } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: h * 0.032, weight: .semibold))
                    .foregroundColor(.white.opacity(page < totalPages - 1 ? 0.95 : 0.30))
                    .frame(width: h * 0.07, height: h * 0.07)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(page >= totalPages - 1)
            .accessibilityLabel("下一页")
        }
    }
}

// MARK: - Disc (printed front / silver back) with FX layers

private struct DiscFace: View {
    let image: PlatformImage?
    let accent: Color
    let isPlaying: Bool
    let silver: Bool
    let diameter: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var baseAngle: Double = 0
    @State private var spinStart = Date()

    /// Android applyDiscFxLayers: same six textures in order, alphas
    /// differ for the printed disc vs the silver data side.
    private struct FXLayer: Identifiable {
        let file: String
        let blend: BlendMode
        let printedAlpha: Double
        let silverAlpha: Double
        var id: String { file }
    }

    private static let fxLayers: [FXLayer] = [
        FXLayer(file: "disc/DiscFX1-screen.jpg", blend: .screen,
                printedAlpha: 225.0 / 255, silverAlpha: 1),
        FXLayer(file: "disc/DiscFX2-multiply.jpg", blend: .multiply,
                printedAlpha: 210.0 / 255, silverAlpha: 65.0 / 255),
        FXLayer(file: "disc/DiscFX3-overlay.jpg", blend: .overlay,
                printedAlpha: 145.0 / 255, silverAlpha: 75.0 / 255),
        FXLayer(file: "disc/DiscFX4-overlay.jpg", blend: .overlay,
                printedAlpha: 145.0 / 255, silverAlpha: 75.0 / 255),
        FXLayer(file: "disc/DiscFX5-screen.jpg", blend: .screen,
                printedAlpha: 225.0 / 255, silverAlpha: 1),
        FXLayer(file: "disc/DiscFX6-multiply.jpg", blend: .multiply,
                printedAlpha: 210.0 / 255, silverAlpha: 65.0 / 255),
    ]

    private var spinning: Bool { isPlaying && !reduceMotion }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !spinning)) { timeline in
            discStack
                .rotationEffect(.degrees(angle(at: timeline.date)))
        }
        .frame(width: diameter, height: diameter)
        .onAppear { spinStart = Date() }
        .onChange(of: spinning) { nowSpinning in
            if nowSpinning {
                spinStart = Date()
            } else {
                baseAngle = rawAngle(at: Date())
            }
        }
    }

    /// 52°/s like Android; silver side counter-rotates.
    private func angle(at date: Date) -> Double {
        spinning ? rawAngle(at: date) : baseAngle
    }

    private func rawAngle(at date: Date) -> Double {
        let spun = date.timeIntervalSince(spinStart) * 52 * (silver ? -1 : 1)
        return (baseAngle + spun).truncatingRemainder(dividingBy: 360)
    }

    private var discStack: some View {
        ZStack {
            // Silver base (hub / clear ring show through the artwork mask).
            Circle()
                .fill(AngularGradient(
                    colors: [Color(white: 0.85), .white, Color(white: 0.76),
                             Color(white: 0.96), Color(white: 0.82), .white,
                             Color(white: 0.74), Color(white: 0.85)],
                    center: .center))
            Circle()
                .fill(RadialGradient(colors: [.white.opacity(0.10), .clear,
                                              .white.opacity(0.14)],
                                     center: .center,
                                     startRadius: diameter * 0.09,
                                     endRadius: diameter / 2))

            if silver {
                Circle()
                    .fill(Color.black.opacity(0.27))
                    .frame(width: diameter * 0.33, height: diameter * 0.33)
            } else {
                // Clear-plastic hub ring under the printed artwork.
                Circle()
                    .fill(AngularGradient(
                        colors: [Color(white: 0.86), Color(white: 0.94),
                                 Color(white: 0.78), Color(white: 0.90),
                                 Color(white: 0.86)],
                        center: .center))
                    .frame(width: diameter * 0.42, height: diameter * 0.42)
                artwork
                    .frame(width: diameter, height: diameter)
                    .mask { maskImage("disc/DiscArtworkMask.png") }
            }

            ForEach(Self.fxLayers) { layer in
                if let fx = SkinAssets.image(layer.file) {
                    Image(platformImage: fx)
                        .resizable()
                        .frame(width: diameter, height: diameter)
                        .blendMode(layer.blend)
                        .opacity(silver ? layer.silverAlpha : layer.printedAlpha)
                }
            }

            // Spindle rosette teeth + hub rings.
            Circle()
                .stroke(Color.white.opacity(0.55),
                        style: StrokeStyle(lineWidth: diameter * 0.014,
                                           dash: [diameter * 0.022, diameter * 0.016]))
                .frame(width: diameter * 0.21, height: diameter * 0.21)
            Circle()
                .stroke(Color.white.opacity(0.45), lineWidth: 1.5)
                .frame(width: diameter * 0.31, height: diameter * 0.31)
            Circle()
                .stroke(Color.black.opacity(0.30), lineWidth: 1.5)
                .frame(width: diameter * 0.376, height: diameter * 0.376)
        }
        .frame(width: diameter, height: diameter)
        .compositingGroup()
        .mask { maskImage("disc/DiscShapeMask.png") }
    }

    @ViewBuilder
    private var artwork: some View {
        if let image {
            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                LinearGradient(colors: [accent, accent.opacity(0.55), .black.opacity(0.55)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: diameter * 0.22, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
    }

    /// Masks are grayscale luminance images; luminanceToAlpha turns
    /// them into the alpha masks Android builds per-pixel.
    @ViewBuilder
    private func maskImage(_ path: String) -> some View {
        if let mask = SkinAssets.image(path) {
            Image(platformImage: mask)
                .resizable()
                .frame(width: diameter, height: diameter)
                .luminanceToAlpha()
        } else {
            Circle().frame(width: diameter, height: diameter)
        }
    }
}

// MARK: - Spine, rails, glass, barcode

/// Printed jewel-case spine: accent-tinted card, cover badge at the
/// top, album · artist reading top-to-bottom, catalog stamp at the
/// bottom (Android drawPrintedSpine, simplified to one layout).
private struct DiscSpineStrip: View {
    let width: CGFloat
    let height: CGFloat
    let album: String
    let artist: String
    let catalog: String
    let accent: Color
    let image: PlatformImage?
    let fontScale: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(colors: [accent.opacity(0.95), accent.opacity(0.70),
                                    accent.opacity(0.45)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.black.opacity(0.42), .black.opacity(0.18),
                                    .black.opacity(0.48)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.white.opacity(0.28), .clear, .black.opacity(0.28)],
                           startPoint: .leading, endPoint: .trailing)

            VStack(spacing: 0) {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width * 0.78, height: width * 0.78)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .stroke(Color.white.opacity(0.5), lineWidth: 1))
                        .padding(.top, height * 0.025)
                }
                verticalText(titleLine, size: height * 0.034 * fontScale,
                             weight: .bold, length: height * 0.60)
                    .padding(.top, height * 0.03)
                Spacer(minLength: 0)
                verticalText(catalog, size: height * 0.019 * fontScale,
                             weight: .semibold, length: height * 0.16)
                    .padding(.bottom, height * 0.03)
            }
            .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .clipped()
    }

    private var titleLine: String {
        artist.isEmpty ? album : "\(album) · \(artist)"
    }

    private func verticalText(_ text: String, size: CGFloat,
                              weight: Font.Weight, length: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .foregroundColor(.white)
            .lineLimit(1)
            .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
            .frame(width: length, height: width, alignment: .leading)
            .rotationEffect(.degrees(90))
            .frame(width: width, height: length)
    }
}

/// Clear ribbed polycarbonate rail beside the spine.
private struct DiscRibbedRail: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .color(.white.opacity(0.10)))
            let ribs = max(2, Int(size.width / 3))
            for i in 0..<ribs {
                let x = size.width * CGFloat(i) / CGFloat(ribs)
                ctx.fill(Path(CGRect(x: x, y: size.height * 0.04,
                                     width: 1, height: size.height * 0.92)),
                         with: .color(.white.opacity(0.35)))
                ctx.fill(Path(CGRect(x: x + 1, y: size.height * 0.04,
                                     width: 1, height: size.height * 0.92)),
                         with: .color(.black.opacity(0.25)))
            }
        }
        .frame(width: width, height: height)
    }
}

/// Plain clear case edge (the non-spine side wall).
private struct DiscClearEdge: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.10),
                                .black.opacity(0.28), .white.opacity(0.30)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: width, height: height)
            .overlay(Rectangle().stroke(Color.white.opacity(0.35), lineWidth: 1))
    }
}

private struct DiscStopperTab: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0.45)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 3)
                .stroke(Color.white.opacity(0.7), lineWidth: 1))
            .frame(width: width, height: height)
    }
}

/// Glass lid overlay shared by both faces: FX screen texture, a sheen
/// band that travels with rotation, and the double molded frame.
private struct DiscGlassOverlay: View {
    let size: CGSize
    let corner: CGFloat
    let sheenShift: CGFloat

    var body: some View {
        ZStack {
            if let fx = SkinAssets.image("disc/DiscFX5-screen.jpg") {
                Image(platformImage: fx)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .blendMode(.screen)
                    .opacity(0.35)
            }
            RoundedRectangle(cornerRadius: corner)
                .fill(LinearGradient(
                    stops: [Gradient.Stop(color: .clear, location: 0),
                            Gradient.Stop(color: .white.opacity(0.05), location: 0.32),
                            Gradient.Stop(color: .white.opacity(0.17), location: 0.48),
                            Gradient.Stop(color: .white.opacity(0.04), location: 0.62),
                            Gradient.Stop(color: .clear, location: 1)],
                    startPoint: UnitPoint(x: 0.05 + 0.35 * sheenShift, y: 0),
                    endPoint: UnitPoint(x: 0.75 + 0.35 * sheenShift, y: 1)))
            RoundedRectangle(cornerRadius: corner)
                .stroke(Color.white.opacity(0.55), lineWidth: 1.5)
            RoundedRectangle(cornerRadius: max(corner - 4, 2))
                .stroke(Color.white.opacity(0.20), lineWidth: 1)
                .padding(5)
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

/// Fake UPC/EAN-13 barcode seeded from the album identity, drawn as
/// Canvas bars (Android generates "06024" + 8 hash digits the same way
/// when no real UPC is known; here the check digit is made valid).
private struct DiscBarcode: View {
    let seedText: String
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let digits = Self.digits(seedText: seedText)
        VStack(spacing: 1) {
            Canvas { ctx, size in
                let bits = Self.ean13Bits(digits: digits)
                let unit = size.width / CGFloat(bits.count)
                var i = 0
                while i < bits.count {
                    if bits[i] {
                        var run = 1
                        while i + run < bits.count, bits[i + run] { run += 1 }
                        let isGuard = i < 3 || (45...49).contains(i) || i >= 92
                        let barHeight = size.height * (isGuard ? 1 : 0.92)
                        ctx.fill(Path(CGRect(x: CGFloat(i) * unit, y: 0,
                                             width: max(1, CGFloat(run) * unit),
                                             height: barHeight)),
                                 with: .color(Color(white: 0.08)))
                        i += run
                    } else {
                        i += 1
                    }
                }
            }
            .frame(height: height * 0.62)
            Text(digits)
                .font(.system(size: height * 0.15, design: .monospaced))
                .foregroundColor(Color(white: 0.08))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, width * 0.06)
        .padding(.vertical, height * 0.07)
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 4)
            .fill(Color(white: 0.965)))
    }

    private static func digits(seedText: String) -> String {
        // FNV-1a hash + LCG tail, deterministic per album.
        var hash: UInt64 = 1469598103934665603
        for byte in seedText.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        var tail = ""
        var state = hash
        for _ in 0..<7 {
            state = state &* 1103515245 &+ 12345
            tail += String((state >> 16) % 10)
        }
        let first12 = "06024" + tail
        let nums = first12.compactMap { $0.wholeNumberValue }
        var sum = 0
        for (index, n) in nums.enumerated() {
            sum += n * (index % 2 == 0 ? 1 : 3)
        }
        let check = (10 - sum % 10) % 10
        return first12 + String(check)
    }

    private static func ean13Bits(digits: String) -> [Bool] {
        let lCodes = ["0001101", "0011001", "0010011", "0111101", "0100011",
                      "0110001", "0101111", "0111011", "0110111", "0001011"]
        let gCodes = ["0100111", "0110011", "0011011", "0100001", "0011101",
                      "0111001", "0000101", "0010001", "0001001", "0010111"]
        let rCodes = ["1110010", "1100110", "1101100", "1000010", "1011100",
                      "1001110", "1010000", "1000100", "1001000", "1110100"]
        let parity = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG",
                      "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"]
        let nums = digits.compactMap { $0.wholeNumberValue }
        guard nums.count == 13 else { return [] }
        var bits = "101"
        let pattern = Array(parity[nums[0]])
        for i in 1...6 {
            bits += pattern[i - 1] == "L" ? lCodes[nums[i]] : gCodes[nums[i]]
        }
        bits += "01010"
        for i in 7...12 { bits += rCodes[nums[i]] }
        bits += "101"
        return bits.map { $0 == "1" }
    }
}
#endif
