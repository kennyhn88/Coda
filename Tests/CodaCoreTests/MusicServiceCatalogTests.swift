import Foundation
import Testing
@testable import CodaCore

@Suite("Shared music interface contract")
@MainActor
struct MusicServiceCatalogTests {
    @Test func everyOperationHasAnExplicitMapping() {
        #expect(Set(MusicServiceCatalog.mappings.keys) == Set(MusicServiceFeature.allCases))
        for feature in MusicServiceFeature.allCases {
            #expect(MusicProvider.netease.supports(feature))
        }
    }

    @Test func qqDoesNotAdvertiseNetEaseOnlyFeatures() {
        #expect(MusicProvider.qq.supports(.recommendedPlaylists))
        #expect(MusicProvider.qq.supports(.dailySongs))
        #expect(MusicProvider.qq.supports(.toplists))
        for feature: MusicServiceFeature in [.personalizedSuggestions, .personalFM, .cloud, .playlistChanges] {
            #expect(MusicProvider.qq.supports(feature))
        }
        for feature: MusicServiceFeature in [.radarPlaylists, .regionalSongs, .highQualityPlaylists,
                                             .intelligenceList, .profileStatistics, .cloudChanges, .accountSync] {
            #expect(!MusicProvider.qq.supports(feature))
        }
        #expect(MusicProvider.qq.dailySongsTitle == "每日 30 首")
        #expect(ExploreCategory.all(of: [.qq]).map(\.title) == ["推荐歌单"])
        #expect(ExploreCategory.all(of: [.kugou]).map(\.title) == ["推荐歌单", "热门歌单", "最新", "热藏", "飙升"])
    }

    @Test func externalHomeShelvesDoNotRequestUnavailableRegionalAPIs() async throws {
        var requestedAreas: [Int] = []
        let track = try PlatformMusicAPI.decode(Track.self, ["id": -123, "name": "External fixture"])
        let model = HomeDiscoveryModel(fetchHome: { _ in [.playlists: .playlists([])] },
                                       fetchPlaylists: { _ in Issue.record("Existing playlist shelf should be reused"); return [] },
                                       fetchSongs: { area in requestedAreas.append(area); return [track] },
                                       availableSlots: { [.playlists, .trending] })
        await model.load(loggedIn: false, force: true)
        #expect(requestedAreas == [0])
        #expect(model.failedSlots.isEmpty)
        #expect(model.contents[.regional] == nil)
        guard case .songs(let tracks) = model.contents[.trending] else {
            Issue.record("External songs did not populate the existing song shelf"); return
        }
        #expect(tracks.map(\.id) == [-123])
    }

    @Test func appleMusicIsCatalogOnly() {
        #expect(MusicProvider.appleMusic.isCatalogOnly)
        for feature: MusicServiceFeature in [.recommendedPlaylists, .recommendedSongs, .newAlbums,
                                             .toplists, .toplistSongs, .playlistDetail, .songDetails,
                                             .searchSongs, .searchArtists, .searchAlbums, .searchPlaylists,
                                             .albumDetail, .artistDetail, .artistAlbums, .lyrics] {
            #expect(MusicProvider.appleMusic.supports(feature))
        }
        for feature: MusicServiceFeature in [.login, .profile, .dailySongs, .personalFM, .userPlaylists,
                                             .likedSongs, .favoriteChanges, .playback, .audioQualities,
                                             .searchSuggestions, .playlistCreation, .cloud] {
            #expect(!MusicProvider.appleMusic.supports(feature))
        }
        #expect(MusicProvider.appleMusic.homeModules
                == [.discovery(.playlists), .discovery(.trending), .discovery(.newSongs), .albums])
        #expect(MusicProvider.appleMusic.homeDiscoverySlots == [.playlists, .trending, .newSongs])
        #expect(!AccountStore.hasSession(.appleMusic))
    }

    @Test func kugouRetainsItsSupportedRadioAndWritableFavorites() {
        #expect(MusicProvider.kugou.supports(.personalFM))
        #expect(MusicProvider.kugou.supports(.likedSongs))
        #expect(MusicProvider.kugou.supports(.favoriteChanges))
        #expect(MusicProvider.kugou.homeDiscoverySlots == [.playlists, .trending, .forYou, .newSongs, .hiddenGems])
    }
}
