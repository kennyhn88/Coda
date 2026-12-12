import Foundation
import Testing
@testable import CodaCore

@Suite("Player skins")
struct PlayerSkinTests {
    @Test func cycleOrderMatchesAndroidMinusVinyl() {
        // Android artworkMode order 0→1→2→4→5→0 (3 黑胶 not ported).
        #expect(PlayerSkin.default.next == .disc3d)
        #expect(PlayerSkin.disc3d.next == .yubai)
        #expect(PlayerSkin.yubai.next == .linnLP12)
        #expect(PlayerSkin.linnLP12.next == .fullscreen)
        #expect(PlayerSkin.fullscreen.next == .default)
    }

    @Test func displayNames() {
        #expect(PlayerSkin.allCases.map(\.displayName)
            == ["默认", "3D唱片", "羽白", "Linn LP12", "全屏"])
    }

    @Test func storedDefaultsToDefaultSkin() {
        let suite = "PlayerSkinTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PlayerSkin.stored(in: defaults) == .default)
        defaults.set(PlayerSkin.yubai.rawValue, forKey: PlayerSkin.storageKey)
        #expect(PlayerSkin.stored(in: defaults) == .yubai)
        defaults.set("vinyl", forKey: PlayerSkin.storageKey)
        #expect(PlayerSkin.stored(in: defaults) == .default)
    }

    @Test func skinAssetsAreBundled() {
        for path in ["disc/DiscFX1-screen.jpg", "disc/DiscShapeMask.png",
                     "yubai/BG.png", "yubai/arm/arm000.png", "yubai/arm/arm027.png",
                     "linn_lp12/background.png", "linn_lp12/player.pag",
                     "linn_lp12/album.pag", "linn_lp12/arm/arm_000.png",
                     "linn_lp12/arm/arm_068.png"] {
            #expect(SkinAssets.url(for: path) != nil, "missing skin asset \(path)")
        }
    }
}
