import SwiftUI

#if os(iOS)
import libpag
import UIKit

/// Native PAG playback via Tencent libpag (Apache-2.0), the same
/// runtime QQ Music uses for its skins. Used by the Linn LP12 skin:
/// `player.pag` (gold glitter / desktop light, always playing) and
/// `album.pag` (spinning platter, cover injected via replaceImage).
/// libpag is an iOS-only SPM binary target (libpag/pag-ios 4.5.106);
/// the Mac build never links it and keeps the default skin.
struct PAGArtworkView: UIViewRepresentable {
    /// Bundle-relative path, e.g. "linn_lp12/player.pag".
    let relativePath: String
    let scaleMode: PAGScaleMode
    let isPlaying: Bool
    /// Injected into editable image slot 0 when non-nil (album.pag).
    var coverImage: UIImage? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PAGView {
        let view = PAGView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.setRepeatCount(0) // repeat forever, as Android
        view.setScaleMode(scaleMode)
        return view
    }

    func updateUIView(_ view: PAGView, context: Context) {
        context.coordinator.update(view: view, relativePath: relativePath,
                                   isPlaying: isPlaying, coverImage: coverImage)
    }

    static func dismantleUIView(_ view: PAGView, coordinator: Coordinator) {
        view.pause()
    }

    final class Coordinator {
        private var loadedPath: String?
        private var pagFile: PAGFile?
        private var injectedCoverID: ObjectIdentifier?

        func update(view: PAGView, relativePath: String, isPlaying: Bool, coverImage: UIImage?) {
            if loadedPath != relativePath {
                loadedPath = relativePath
                injectedCoverID = nil
                pagFile = SkinAssets.url(for: relativePath)
                    .flatMap { PAGFile.load($0.path) }
                if let pagFile {
                    view.setComposition(pagFile)
                }
            }
            if let pagFile, let coverImage {
                let coverID = ObjectIdentifier(coverImage)
                if injectedCoverID != coverID, let cgImage = coverImage.cgImage {
                    injectedCoverID = coverID
                    // Android centre-crops the cover to 300px before
                    // injecting; the PAG image layer scale mode does
                    // the equivalent fill here.
                    if let pagImage = PAGImage.fromCGImage(cgImage) {
                        pagFile.replaceImage(0, data: pagImage)
                        _ = view.flush()
                    }
                }
            }
            if isPlaying {
                if !view.isPlaying() { view.play() }
            } else if view.isPlaying() {
                view.pause()
            }
        }
    }
}
#endif
