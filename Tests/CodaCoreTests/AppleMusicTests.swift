import Foundation
import Testing
@testable import CodaCore

/// Answers Apple Music requests from a handler, recording what was asked.
private final class AppleFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) private static var seen: [URLRequest] = []

    static func reset(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        lock.withLock { self.handler = handler; seen = [] }
    }
    static var requests: [URLRequest] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (status, data) = Self.lock.withLock { () -> (Int, Data) in
            Self.seen.append(request)
            return Self.handler?(request) ?? (404, Data("{}".utf8))
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func json(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func queryItems(_ request: URLRequest) -> [String: String] {
    Dictionary((URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
        .map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
}

@MainActor
private func fixtureAPI(storefront: String = "cn",
                        tokenProvider: (() async throws -> String)? = { "fixture-token" }) -> AppleMusicAPI {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AppleFixture.self]
    return AppleMusicAPI(configuration: configuration, storefront: storefront, tokenProvider: tokenProvider)
}

private func songItem(_ id: Int, name: String? = nil) -> [String: Any] {
    ["id": String(id), "type": "songs",
     "attributes": ["name": name ?? "歌\(id)", "artistName": "甲", "albumName": "专辑",
                    "durationInMillis": 200_000, "isrc": "ISRC\(id)",
                    "artwork": ["url": "https://is1-ssl.mzstatic.com/image/{w}x{h}bb.{f}",
                                "width": 1000, "height": 1000],
                    "previews": [["url": "https://audio-ssl.itunes.apple.com/preview.m4a"]]],
     "relationships": ["artists": ["data": [["id": "11", "type": "artists"],
                                            ["id": "22", "type": "artists"]]],
                       "albums": ["data": [["id": "99", "type": "albums"]]]]]
}

private func includedArtists() -> [[String: Any]] {
    [["id": "11", "type": "artists", "attributes": ["name": "甲"]],
     ["id": "22", "type": "artists", "attributes": ["name": "乙"]]]
}

@Suite(.serialized) struct AppleMusicTests {
    @Test func tokenExtractionFromHTMLAndScripts() {
        let token = "eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJ0ZWFtIn0.signature-part"
        #expect(AppleMusicAPI.extractToken(from: "<script>var t=\"\(token)\";</script>") == token)
        #expect(AppleMusicAPI.extractToken(from: "no token here") == nil)
        let html = """
        <script src="/assets/index-abc.js"></script>
        <script src="https://music.apple.com/assets/vendor-def.js"></script>
        <script src="/assets/extra-ghi.js"></script>
        <script src="/other.js"></script>
        """
        let urls = AppleMusicAPI.scriptURLs(from: html)
        #expect(urls.count == 2)
        #expect(urls[0].absoluteString == "https://music.apple.com/assets/index-abc.js")
        #expect(AppleMusicAPI.normalizeStorefront("US") == "us")
        #expect(AppleMusicAPI.normalizeStorefront("china") == "cn")
        #expect(AppleMusicAPI.normalizeStorefront(nil) == "cn")
    }

    @MainActor @Test func webTokenIsScrapedFromScriptAndSentAsBearer() async throws {
        let token = "eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJ0ZWFtIn0.signature-part"
        AppleFixture.reset { request in
            let url = request.url!.absoluteString
            if url == "https://music.apple.com/" {
                return (200, Data("<script src=\"/assets/index-abc.js\"></script>".utf8))
            }
            if url.contains("/assets/") { return (200, Data("token=\"\(token)\"".utf8)) }
            return (200, json(["results": ["songs": ["data": [songItem(1)], "meta": ["total": 1]]]]))
        }
        let api = fixtureAPI(tokenProvider: nil)
        let page = try await api.search(keyword: "歌", type: .songs, limit: 10, offset: 0)
        #expect(page.songs.count == 1)
        let catalog = try #require(AppleFixture.requests.last)
        #expect(catalog.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        #expect(catalog.url?.host == "amp-api.music.apple.com")
        #expect(catalog.value(forHTTPHeaderField: "Origin") == "https://music.apple.com")
    }

    @MainActor @Test func unauthorizedRefreshesTokenAndRetriesOnce() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int { lock.withLock { value += 1; return value } }
            var count: Int { lock.withLock { value } }
        }
        let counter = Counter()
        AppleFixture.reset { request in
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if authorization == "Bearer token-1" { return (401, json(["errors": []])) }
            return (200, json(["data": [["id": "34", "type": "genres",
                                         "attributes": ["name": "流行"]]]]))
        }
        let api = fixtureAPI(tokenProvider: { "token-\(counter.next())" })
        let genres = try await api.genres()
        #expect(genres.map(\.name) == ["流行"])
        #expect(counter.count == 2)
        #expect(AppleFixture.requests.count == 2)
    }

    @MainActor @Test func searchMapsAllTypesWithCreditsAndTotals() async throws {
        AppleFixture.reset { request in
            let type = queryItems(request)["types"] ?? ""
            switch type {
            case "songs":
                var item = songItem(100)
                var attributes = item["attributes"] as! [String: Any]
                attributes["contentRating"] = "explicit"
                attributes["playParams"] = ["catalogId": "101"]
                item["attributes"] = attributes
                return (200, json(["results": ["songs": ["data": [item], "meta": ["total": 7]]],
                                   "included": includedArtists()]))
            case "albums":
                return (200, json(["results": ["albums": ["data": [[
                    "id": "99", "type": "albums",
                    "attributes": ["name": "专辑", "artistName": "甲", "trackCount": 12,
                                   "releaseDate": "2024-01-02",
                                   "artwork": ["url": "https://example.com/{w}x{h}.{f}"]]]],
                    "meta": ["total": 3]]]]))
            case "artists":
                return (200, json(["results": ["artists": ["data": [[
                    "id": "11", "type": "artists", "attributes": ["name": "甲"]]],
                    "meta": ["total": 2]]]]))
            default:
                return (200, json(["results": ["playlists": ["data": [[
                    "id": "pl.abc", "type": "playlists",
                    "attributes": ["name": "精选歌单", "curatorName": "Apple Music",
                                   "trackCount": 50, "isChart": true,
                                   "description": ["standard": "<p>简介</p>"],
                                   "artwork": ["url": "https://example.com/{w}x{h}.{f}"],
                                   "editorialArtwork": ["superHero": [
                                       "url": "https://example.com/hero/{w}x{h}.{f}",
                                       "width": 1200, "height": 600]]]]],
                    "meta": ["total": 5]]]]))
            }
        }
        let api = fixtureAPI()
        let songs = try await api.search(keyword: "歌", type: .songs, limit: 10, offset: 0)
        #expect(songs.total == 7)
        let song = try #require(songs.songs.first)
        #expect(song.appleMusic?.catalogID == "101")
        #expect(song.artists == "甲 / 乙")
        #expect(song.appleMusic?.artists?.map(\.name) == ["甲", "乙"])
        #expect(song.appleMusic?.albumID == "99")
        #expect(song.appleMusic?.isrc == "ISRC100")
        #expect(song.appleMusic?.isExplicit == true)
        #expect(song.fee == 0)
        #expect(song.duration == 200)
        #expect(song.coverURL?.absoluteString.contains("800x800") == true)
        #expect(song.identityKey == "appleMusic-cn-101")

        let albums = try await api.search(keyword: "专", type: .albums, limit: 10, offset: 0)
        #expect(albums.total == 3)
        #expect(albums.albums.first?.id == "cn:99")
        #expect(albums.albums.first?.trackCount == 12)
        #expect((albums.albums.first?.releaseDateMS ?? 0) > 0)

        let artists = try await api.search(keyword: "甲", type: .artists, limit: 10, offset: 0)
        #expect(artists.total == 2)
        #expect(artists.artists.first?.id == "cn:11")

        let playlists = try await api.search(keyword: "精", type: .playlists, limit: 10, offset: 0)
        #expect(playlists.total == 5)
        let playlist = try #require(playlists.playlists.first)
        #expect(playlist.creatorName == "Apple Music")
        #expect(playlist.appleMusic?.playlistID == "pl.abc")
        #expect(playlist.appleMusic?.isChart == true)
        #expect(playlist.appleMusic?.description == "简介")
        #expect(playlist.appleMusic?.heroArtworkURL?.absoluteString.contains("1200x600") == true)
    }

    @MainActor @Test(arguments: [30, 50, 100])
    func searchPaginatesInternallyToFillLimit(limit: Int) async throws {
        AppleFixture.reset { request in
            let query = queryItems(request)
            let offset = Int(query["offset"] ?? "0") ?? 0
            let pageLimit = Int(query["limit"] ?? "25") ?? 25
            let rows = (0..<pageLimit).map { songItem(offset + $0 + 1) }
            return (200, json(["results": ["songs": ["data": rows, "meta": ["total": 500]]],
                               "included": includedArtists()]))
        }
        let page = try await fixtureAPI().search(keyword: "歌", type: .songs, limit: limit, offset: 0)
        #expect(page.songs.count == limit)
        #expect(page.total == 500)
        #expect(AppleFixture.requests.allSatisfy {
            (Int(queryItems($0)["limit"] ?? "0") ?? 0) <= 25
        })
    }

    @MainActor @Test func playlistTracksPageBeyondOneHundred() async throws {
        AppleFixture.reset { request in
            let path = request.url!.path
            if path.hasSuffix("/tracks") {
                let offset = Int(queryItems(request)["offset"] ?? "0") ?? 0
                let count = offset == 0 ? 100 : 50
                let rows = (0..<count).map { songItem(offset + $0 + 1) }
                return (200, json(["data": rows, "meta": ["total": 150], "included": includedArtists()]))
            }
            return (200, json(["data": [["id": "pl.abc", "type": "playlists",
                                         "attributes": ["name": "长歌单", "trackCount": 150]]]]))
        }
        let detail = try await fixtureAPI().playlistDetail(
            reference: AppleMusicPlaylistReference(playlistID: "pl.abc", storefront: "cn"))
        #expect(detail.playlist?.name == "长歌单")
        #expect(detail.songs.count == 150)
    }

    @MainActor @Test func albumTracksFallBackThroughIncludePlainAndParent() async throws {
        // Level 2: include rejected, plain endpoint answers.
        AppleFixture.reset { request in
            let path = request.url!.path
            if path.hasSuffix("/tracks") {
                if queryItems(request)["include"] != nil { return (500, json([:])) }
                return (200, json(["data": [songItem(1)], "included": includedArtists()]))
            }
            return (200, json(["data": [["id": "99", "type": "albums",
                                         "attributes": ["name": "专辑", "artistName": "甲"],
                                         "relationships": ["artists": ["data": [["id": "11", "type": "artists"]]]]]],
                               "included": includedArtists()]))
        }
        var detail = try await fixtureAPI().albumDetail(handle: "cn:99")
        #expect(detail.songs.count == 1)
        #expect(detail.artist?.name == "甲")

        // Level 3: both track endpoints fail, parent embeds the tracks.
        AppleFixture.reset { request in
            let path = request.url!.path
            if path.hasSuffix("/tracks") { return (500, json([:])) }
            return (200, json(["data": [["id": "99", "type": "albums",
                                         "attributes": ["name": "专辑", "artistName": "甲"],
                                         "relationships": [
                                             "artists": ["data": [["id": "11", "type": "artists"]]],
                                             "tracks": ["data": [songItem(2), songItem(3)]]]]],
                               "included": includedArtists()]))
        }
        detail = try await fixtureAPI().albumDetail(handle: "cn:99")
        #expect(detail.songs.map(\.name) == ["歌2", "歌3"])
    }

    @MainActor @Test func artistTopSongsAndAlbumsMergeLatestRelease() async throws {
        AppleFixture.reset { request in
            let path = request.url!.path
            if path.hasSuffix("/view/top-songs") {
                return (200, json(["data": [songItem(1)], "included": includedArtists()]))
            }
            if path.hasSuffix("/view/latest-release") {
                return (200, json(["data": [["id": "200", "type": "albums",
                                             "attributes": ["name": "最新", "artistName": "甲"]]]]))
            }
            if path.hasSuffix("/albums") {
                return (200, json(["data": [
                    ["id": "200", "type": "albums", "attributes": ["name": "最新", "artistName": "甲"]],
                    ["id": "199", "type": "albums", "attributes": ["name": "旧专", "artistName": "甲"]]],
                    "meta": ["total": 2]]))
            }
            return (200, json(["data": [["id": "11", "type": "artists",
                                         "attributes": ["name": "甲",
                                                        "editorialNotes": ["standard": "<p>简介</p>"]]]]]))
        }
        let api = fixtureAPI()
        let artist = try await api.artistDetail(handle: "cn:11")
        #expect(artist.artist?.name == "甲")
        #expect(artist.description == "简介")
        #expect(artist.songs.count == 1)
        let albums = try await api.artistAlbums(handle: "cn:11", limit: 50, offset: 0)
        #expect(albums.albums.map(\.id) == ["cn:200", "cn:199"])
        #expect(!albums.hasMore)
    }

    @MainActor @Test func chartsAndGenresParse() async throws {
        AppleFixture.reset { request in
            if request.url!.path.hasSuffix("/genres") {
                return (200, json(["data": [
                    ["id": "34", "type": "genres", "attributes": ["name": "流行"]],
                    ["id": "1", "type": "genres", "attributes": ["name": "音乐"]]]]))
            }
            return (200, json(["results": [
                "playlists": [["chart": "most-played", "data": [[
                    "id": "pl.top", "type": "playlists",
                    "attributes": ["name": "热门歌单", "isChart": true]]]]],
                "songs": [["chart": "most-played", "data": [songItem(1)]]],
                "albums": [["chart": "most-played", "data": [[
                    "id": "99", "type": "albums",
                    "attributes": ["name": "专辑", "artistName": "甲"]]]]]],
                "included": includedArtists()]))
        }
        let api = fixtureAPI()
        let charts = try await api.charts()
        #expect(charts.playlists.count == 1)
        #expect(charts.songs.count == 1)
        #expect(charts.albums.count == 1)
        #expect(try await api.genres().map(\.name) == ["流行"])
    }

    @Test func editorialAndRoomParsing() {
        func content(_ id: String, _ type: String, _ name: String) -> [String: Any] {
            ["id": id, "type": type, "attributes": ["name": name, "artistName": "甲",
                                                    "curatorName": "Apple Music"]]
        }
        let root: [String: Any] = ["data": [[
            "id": "grouping", "type": "groupings",
            "relationships": ["tabs": ["data": [[
                "id": "tab", "type": "tabs",
                "relationships": ["children": ["data": [
                    ["id": "hero", "type": "editorial-elements",
                     "attributes": ["editorialElementKind": "316"],
                     "relationships": ["children": ["data": [[
                         "id": "card", "type": "editorial-elements",
                         "relationships": ["contents": ["data": [content("pl.hero", "playlists", "头条")]]]]]]]],
                    ["id": "room1", "type": "rooms",
                     "attributes": ["name": "流行", "editorialElementKind": "326"],
                     "relationships": ["contents": ["data": [
                         content("pl.a", "playlists", "歌单甲"),
                         songItem(5),
                         content("88", "albums", "专辑乙")]]]],
                ]]]]]]]]]]
        let editorial = AppleMusicCatalog.parseEditorial(root, storefront: "cn")
        #expect(editorial.heroPlaylists.map(\.name) == ["头条"])
        #expect(editorial.shelves.first?.playlists.map(\.name) == ["歌单甲"])
        #expect(editorial.shelves.first?.songs.count == 1)
        #expect(editorial.shelves.first?.albums.map(\.name) == ["专辑乙"])
        #expect(editorial.rooms.contains { $0.id == "room:room1" })

        let roomRoot: [String: Any] = ["data": [[
            "id": "room1", "type": "rooms", "attributes": ["title": "流行"],
            "relationships": ["contents": ["data": [content("pl.a", "playlists", "歌单甲"),
                                                    songItem(6)]]]]]]
        let room = AppleMusicCatalog.parseRoom(roomRoot, storefront: "cn")
        #expect(room.title == "流行")
        #expect(room.playlists.count == 1)
        #expect(room.songs.count == 1)
    }

    @MainActor @Test func homeFallsBackToChartsWhenEditorialFails() async throws {
        AppleFixture.reset { request in
            if request.url!.path.contains("/editorial/") { return (500, json([:])) }
            return (200, json(["results": [
                "playlists": [["data": [["id": "pl.top", "type": "playlists",
                                         "attributes": ["name": "热门歌单"]]]]],
                "songs": [["data": [songItem(1)]]],
                "albums": [["data": [["id": "99", "type": "albums",
                                      "attributes": ["name": "专辑", "artistName": "甲"]]]]]],
                "included": includedArtists()]))
        }
        let catalog = AppleMusicCatalog(api: fixtureAPI())
        let sections = try await catalog.homeSections()
        #expect(sections.playlists.map(\.name) == ["热门歌单"])
        #expect(sections.trendingSongs.count == 1)
        #expect(sections.albums.count == 1)
    }

    @Test func ttmlConvertsToLRC() {
        let ttml = """
        <tt><body><div>
        <p begin="0:01.500" end="0:03.000">第一行</p>
        <p begin="1:02.25">第二<span>行</span></p>
        <p begin="125.5s">第三行</p>
        <p>无时间</p>
        </div></body></tt>
        """
        #expect(AppleMusicAPI.ttmlToLRC(ttml) == "[00:01.50]第一行\n[01:02.25]第二 行\n[02:05.50]第三行")
        #expect(AppleMusicAPI.lyricText(attributes: ["text": "纯文本"]) == "纯文本")
    }

    @MainActor @Test func lyricReturnsNilWhenMissing() async throws {
        AppleFixture.reset { _ in (200, json(["data": [songItem(1)]])) }
        #expect(try await fixtureAPI().lyric(catalogID: "1", storefront: "cn") == nil)
    }

    @Test func codableRoundTripKeepsReference() throws {
        let song = ProviderSong(
            id: 101, name: "歌", artists: "甲 / 乙", album: "专辑", coverURL: nil, duration: 200,
            source: .appleMusic,
            appleMusic: AppleMusicTrackReference(
                catalogID: "101", storefront: "us", albumID: "99",
                artists: [ProviderArtist(id: "us:11", name: "甲", coverURL: nil, source: .appleMusic)],
                isrc: "ABC", isExplicit: true, previewURL: URL(string: "https://example.com/p.m4a")))
        let decoded = try JSONDecoder().decode(ProviderSong.self, from: JSONEncoder().encode(song))
        #expect(decoded == song)
        #expect(decoded.identityKey == "appleMusic-us-101")

        var playlist = ProviderPlaylist(id: 0, name: "歌单", coverURL: nil, trackCount: 3,
                                        source: .appleMusic, creatorName: "Apple Music")
        playlist.appleMusic = AppleMusicPlaylistReference(
            playlistID: "pl.abc", storefront: "cn", curatorName: "Apple Music",
            description: "简介", heroArtworkURL: URL(string: "https://example.com/hero.jpg"),
            isChart: true)
        let decodedPlaylist = try JSONDecoder().decode(
            ProviderPlaylist.self, from: JSONEncoder().encode(playlist))
        #expect(decodedPlaylist == playlist)
    }

    @MainActor @Test func negativeIDsAreStableAndStorefrontIsolated() throws {
        let api = PlatformMusicAPI.shared
        func song(_ storefront: String) -> ProviderSong {
            ProviderSong(id: 101, name: "歌", artists: "甲", album: "专辑", coverURL: nil,
                         duration: 200, source: .appleMusic,
                         appleMusic: AppleMusicTrackReference(catalogID: "101", storefront: storefront,
                                                              albumID: "99"))
        }
        let cn = try api.register(song("cn"))
        let cnAgain = try api.register(song("cn"))
        let us = try api.register(song("us"))
        #expect(cn.id < 0)
        #expect(cn.id == cnAgain.id)
        #expect(cn.id != us.id)
        #expect(api.provider(ofID: cn.id) == .appleMusic)
        #expect(cn.provider == .appleMusic)
        #expect(cn.artists.first?.name == "甲")
        #expect(cn.album.id != 0)

        func playlist(_ storefront: String) -> ProviderPlaylist {
            var item = ProviderPlaylist(id: 0, name: "歌单", coverURL: nil, source: .appleMusic,
                                        creatorName: "Apple Music")
            item.appleMusic = AppleMusicPlaylistReference(playlistID: "pl.abc", storefront: storefront)
            return item
        }
        let cnList = try api.playlist(playlist("cn"))
        let usList = try api.playlist(playlist("us"))
        #expect(cnList.id != usList.id)
        #expect(cnList.creator?.nickname == "Apple Music")
        #expect(api.provider(ofID: cnList.id) == .appleMusic)
    }
}
