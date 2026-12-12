import Foundation

/// Apple Music discovery: editorial groupings (hero + shelves) and rooms,
/// with catalog charts as the fallback when editorial is unavailable.
struct AppleMusicHomeSections {
    var playlists: [ProviderPlaylist] = []
    var trendingSongs: [ProviderSong] = []
    var newSongs: [ProviderSong] = []
    var albums: [ProviderAlbum] = []
    var isEmpty: Bool { playlists.isEmpty && trendingSongs.isEmpty && newSongs.isEmpty && albums.isEmpty }
}

struct AppleMusicExploreCategory: Identifiable, Hashable {
    /// A genre ID, or "room:<id>" for an editorial room.
    let id: String
    let title: String
    var artworkURL: URL? = nil
}

struct AppleMusicRoomContent {
    var title: String = ""
    var playlists: [ProviderPlaylist] = []
    var albums: [ProviderAlbum] = []
    var songs: [ProviderSong] = []
}

struct AppleMusicEditorialShelf {
    var title: String = ""
    var playlists: [ProviderPlaylist] = []
    var songs: [ProviderSong] = []
    var albums: [ProviderAlbum] = []
}

struct AppleMusicEditorial {
    var heroPlaylists: [ProviderPlaylist] = []
    var shelves: [AppleMusicEditorialShelf] = []
    var rooms: [AppleMusicExploreCategory] = []
    var isEmpty: Bool { heroPlaylists.isEmpty && shelves.allSatisfy {
        $0.playlists.isEmpty && $0.songs.isEmpty && $0.albums.isEmpty } }
}

@MainActor
final class AppleMusicCatalog {
    static let shared = AppleMusicCatalog()
    private let api: AppleMusicAPI

    init(api: AppleMusicAPI = .shared) { self.api = api }

    // MARK: Editorial / rooms

    func editorial() async throws -> AppleMusicEditorial {
        let storefront = api.storefront
        let root = try await api.getJSON(
            path: "v1/editorial/\(storefront)/groupings",
            query: [("name", "music"), ("l", "zh-CN"), ("platform", "web"),
                    ("include", "tabs"), ("extend", "editorialArtwork"),
                    ("art[url]", "f"), ("limit[contents]", "24")])
        return Self.parseEditorial(root, storefront: storefront)
    }

    func room(id: String) async throws -> AppleMusicRoomContent {
        let storefront = api.storefront
        let roomID = id.hasPrefix("room:") ? String(id.dropFirst(5)) : id
        let encoded = roomID.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? roomID
        let root = try await api.getJSON(
            path: "v1/editorial/\(storefront)/rooms/\(encoded)",
            query: [("include", "contents"), ("extend", "editorialArtwork"),
                    ("limit[contents]", "200"), ("l", "zh-CN"), ("platform", "web")])
        return Self.parseRoom(root, storefront: storefront)
    }

    nonisolated static func parseEditorial(_ root: [String: Any], storefront: String) -> AppleMusicEditorial {
        var editorial = AppleMusicEditorial()
        guard let grouping = AppleMusicAPI.rows(root["data"]).first else { return editorial }
        let included = AppleMusicAPI.rows(root["included"])
        let children = descendants(grouping, relationship: "tabs")
            .flatMap { descendants($0, relationship: "children") }
        var seenRooms = Set<String>()
        for child in children {
            let attributes = AppleMusicAPI.dict(child["attributes"])
            let kind = (attributes?["editorialElementKind"] as? String)
                ?? AppleMusicAPI.int(attributes?["editorialElementKind"]).map(String.init) ?? ""
            let title = ((attributes?["name"] as? String) ?? (attributes?["title"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if (child["type"] as? String) == "rooms", let id = child["id"] as? String, !title.isEmpty,
               seenRooms.insert(id).inserted {
                editorial.rooms.append(AppleMusicExploreCategory(
                    id: "room:\(id)", title: title,
                    artworkURL: AppleMusicAPI.editorialArtworkURL(attributes, maxDimension: 600)))
            }
            if kind == "316" {
                for card in descendants(child, relationship: "children") {
                    for content in contents(card) {
                        if let playlist = mapContentPlaylist(content, included: included, storefront: storefront),
                           !editorial.heroPlaylists.contains(where: {
                               $0.appleMusic?.playlistID == playlist.appleMusic?.playlistID }) {
                            editorial.heroPlaylists.append(playlist)
                        }
                    }
                }
            } else if kind == "326" || kind == "327" {
                guard !title.isEmpty else { continue }
                var shelf = AppleMusicEditorialShelf(title: title)
                for content in contents(child) {
                    switch content["type"] as? String {
                    case "playlists":
                        if let playlist = mapContentPlaylist(content, included: included, storefront: storefront) {
                            shelf.playlists.append(playlist)
                        }
                    case "songs":
                        let item = resolved(content, included: included)
                        if let song = AppleMusicAPI.mapSong(item, included: included, storefront: storefront) {
                            shelf.songs.append(song)
                        }
                    case "albums":
                        let item = resolved(content, included: included)
                        if let album = AppleMusicAPI.mapAlbum(item, included: included, storefront: storefront) {
                            shelf.albums.append(album)
                        }
                    default:
                        break
                    }
                }
                if !shelf.playlists.isEmpty || !shelf.songs.isEmpty || !shelf.albums.isEmpty {
                    editorial.shelves.append(shelf)
                    if let id = child["id"] as? String, seenRooms.insert(id).inserted {
                        editorial.rooms.append(AppleMusicExploreCategory(
                            id: "room:\(id)", title: title,
                            artworkURL: AppleMusicAPI.editorialArtworkURL(attributes, maxDimension: 600)))
                    }
                }
            }
        }
        return editorial
    }

    nonisolated static func parseRoom(_ root: [String: Any], storefront: String) -> AppleMusicRoomContent {
        var content = AppleMusicRoomContent()
        guard let room = AppleMusicAPI.rows(root["data"]).first else { return content }
        let attributes = AppleMusicAPI.dict(room["attributes"])
        content.title = ((attributes?["title"] as? String) ?? (attributes?["name"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let included = AppleMusicAPI.rows(root["included"])
        for item in contents(room) {
            switch item["type"] as? String {
            case "playlists":
                if let playlist = mapContentPlaylist(item, included: included, storefront: storefront) {
                    content.playlists.append(playlist)
                }
            case "albums":
                if let album = AppleMusicAPI.mapAlbum(resolved(item, included: included),
                                                      included: included, storefront: storefront) {
                    content.albums.append(album)
                }
            case "songs":
                if let song = AppleMusicAPI.mapSong(resolved(item, included: included),
                                                    included: included, storefront: storefront) {
                    content.songs.append(song)
                }
            default:
                break
            }
        }
        return content
    }

    /// Editorial contents are sometimes stubs; the full resource rides in `included`.
    nonisolated static func resolved(_ item: [String: Any], included: [[String: Any]]) -> [String: Any] {
        if AppleMusicAPI.dict(item["attributes"]) != nil { return item }
        return AppleMusicAPI.includedItem(included, type: item["type"] as? String ?? "",
                                         id: item["id"] as? String) ?? item
    }

    nonisolated static func mapContentPlaylist(_ item: [String: Any], included: [[String: Any]],
                                               storefront: String) -> ProviderPlaylist? {
        guard (item["type"] as? String) == "playlists" else { return nil }
        return AppleMusicAPI.mapPlaylist(resolved(item, included: included), storefront: storefront)
    }

    nonisolated static func descendants(_ item: [String: Any], relationship: String) -> [[String: Any]] {
        var result: [[String: Any]] = []
        var pending: [(node: [String: Any], depth: Int)] =
            AppleMusicAPI.relationshipRows(item, relationship).map { ($0, 0) }
        while !pending.isEmpty, result.count < 256 {
            let current = pending.removeFirst()
            result.append(current.node)
            guard current.depth < 6 else { continue }
            pending += AppleMusicAPI.relationshipRows(current.node, relationship)
                .map { ($0, current.depth + 1) }
        }
        return result
    }

    nonisolated static func contents(_ item: [String: Any]) -> [[String: Any]] {
        let direct = AppleMusicAPI.relationshipRows(item, "contents")
        if !direct.isEmpty { return direct }
        return descendants(item, relationship: "children")
            .flatMap { AppleMusicAPI.relationshipRows($0, "contents") }
    }

    // MARK: Home / recommendations

    func homeSections() async throws -> AppleMusicHomeSections {
        var sections = AppleMusicHomeSections()
        if let editorial = try? await editorial(), !editorial.isEmpty {
            var seenPlaylists = Set<String>()
            sections.playlists = (editorial.heroPlaylists
                + editorial.shelves.flatMap(\.playlists)).filter {
                    seenPlaylists.insert($0.appleMusic?.playlistID ?? $0.name).inserted
                }
            var seenSongs = Set<String>()
            let shelfSongs = editorial.shelves.flatMap(\.songs).filter {
                seenSongs.insert($0.appleMusic?.catalogID ?? $0.name).inserted
            }
            sections.trendingSongs = Array(shelfSongs.prefix(30))
            sections.newSongs = Array(shelfSongs.dropFirst(30).prefix(30))
            var seenAlbums = Set<String>()
            sections.albums = editorial.shelves.flatMap(\.albums).filter {
                seenAlbums.insert($0.id).inserted
            }
        }
        if sections.playlists.isEmpty || sections.trendingSongs.isEmpty || sections.albums.isEmpty {
            let charts = try await api.charts(limit: 25)
            if sections.playlists.isEmpty { sections.playlists = charts.playlists }
            if sections.trendingSongs.isEmpty { sections.trendingSongs = charts.songs }
            if sections.newSongs.isEmpty { sections.newSongs = Array(charts.songs.dropFirst(10)) }
            if sections.albums.isEmpty { sections.albums = charts.albums }
        }
        guard !sections.isEmpty else { throw AppleMusicError.invalidResponse }
        return sections
    }

    func recommendedPlaylists(limit: Int) async throws -> [ProviderPlaylist] {
        Array(try await homeSections().playlists.prefix(max(limit, 1)))
    }

    func recommendedSongs(limit: Int) async throws -> [ProviderSong] {
        let charts = try await api.charts(limit: 25)
        return Array(charts.songs.prefix(max(limit, 1)))
    }

    func newAlbums(limit: Int, offset: Int) async throws -> [ProviderAlbum] {
        guard offset == 0 else { return [] }
        if let editorial = try? await editorial() {
            let albums = editorial.shelves.flatMap(\.albums)
            if !albums.isEmpty { return Array(albums.prefix(max(limit, 1))) }
        }
        return try await api.newAlbums(limit: limit, offset: offset)
    }

    // MARK: Explore

    func exploreCategories() async throws -> [AppleMusicExploreCategory] {
        async let genres = api.genres()
        async let editorial = try? editorial()
        let (genreList, editorialValue) = try await (genres, editorial)
        var categories = genreList.map { AppleMusicExploreCategory(id: $0.id, title: $0.name) }
        var seen = Set(categories.map(\.title))
        for room in editorialValue?.rooms ?? [] where seen.insert(room.title).inserted {
            categories.append(room)
        }
        return categories
    }

    /// One explore page. Genre pages are charts (no offset upstream, so
    /// later pages are empty); room pages slice the room's contents.
    func categoryContent(id: String, limit: Int, offset: Int) async throws
        -> (playlists: [ProviderPlaylist], albums: [ProviderAlbum], songs: [ProviderSong], hasMore: Bool) {
        let pageLimit = max(limit, 1)
        if id.hasPrefix("room:") {
            let content = try await room(id: id)
            let playlists = Array(content.playlists.dropFirst(offset).prefix(pageLimit))
            let albums = Array(content.albums.dropFirst(offset).prefix(pageLimit))
            let songs = Array(content.songs.dropFirst(offset).prefix(pageLimit))
            let hasMore = offset + pageLimit < max(content.playlists.count,
                                                   content.albums.count, content.songs.count)
            return (playlists, albums, songs, hasMore)
        }
        guard offset == 0 else { return ([], [], [], false) }
        let charts = try await api.charts(genre: id, limit: 25)
        return (Array(charts.playlists.prefix(pageLimit)), Array(charts.albums.prefix(pageLimit)),
                Array(charts.songs.prefix(pageLimit)), false)
    }
}
