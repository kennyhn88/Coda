import Foundation

/// Apple Music public catalog. Anonymous access uses the web player's
/// developer token, scraped from music.apple.com at runtime and kept only
/// in memory; there is no account, library or official stream in v1, so
/// playback resolves through Unblock/LX like other catalog sources.
enum AppleMusicError: LocalizedError, Equatable {
    case tokenUnavailable
    case httpStatus(Int)
    case invalidResponse
    case notFound
    case noOfficialStream

    var errorDescription: String? {
        switch self {
        case .tokenUnavailable: return "Apple Music 目录暂时无法访问，请稍后重试"
        case .httpStatus(let code): return "Apple Music 请求失败（\(code)），请稍后重试"
        case .invalidResponse: return "Apple Music 返回了无法识别的数据，请稍后重试"
        case .notFound: return "Apple Music 中找不到这项内容"
        case .noOfficialStream: return "Apple Music 仅提供目录，播放将通过其他音源解析"
        }
    }
}

struct AppleMusicSearchPage {
    var songs: [ProviderSong] = []
    var albums: [ProviderAlbum] = []
    var artists: [ProviderArtist] = []
    var playlists: [ProviderPlaylist] = []
    var total: Int = 0
}

struct AppleMusicCharts {
    var playlists: [ProviderPlaylist] = []
    var songs: [ProviderSong] = []
    var albums: [ProviderAlbum] = []
}

struct AppleMusicGenre: Identifiable, Hashable {
    let id: String
    let name: String
}

@MainActor
final class AppleMusicAPI {
    static let shared = AppleMusicAPI()
    static let storefrontKey = "settings.appleMusicStorefront"
    static let supportedStorefronts = ["cn", "hk", "tw", "us", "jp", "kr", "sg", "gb", "ca", "au"]
    static let webUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private let session: URLSession
    private let defaults: UserDefaults
    private let storefrontOverride: String?
    private let tokenProvider: (() async throws -> String)?
    private var cachedToken: String?
    private var tokenTask: Task<String, Error>?

    init(configuration: URLSessionConfiguration = .ephemeral,
         defaults: UserDefaults = .standard,
         storefront: String? = nil,
         tokenProvider: (() async throws -> String)? = nil) {
        configuration.timeoutIntervalForRequest = 15
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
        self.defaults = defaults
        storefrontOverride = storefront
        self.tokenProvider = tokenProvider
    }

    var storefront: String {
        Self.normalizeStorefront(storefrontOverride ?? defaults.string(forKey: Self.storefrontKey))
    }

    nonisolated static func normalizeStorefront(_ value: String?) -> String {
        let code = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return code.count == 2 && code.allSatisfy({ $0.isASCII && $0.isLetter }) ? code : "cn"
    }

    nonisolated static func storefrontLabel(_ code: String) -> String {
        switch normalizeStorefront(code) {
        case "cn": return "中国大陆"
        case "hk": return "中国香港"
        case "tw": return "中国台湾"
        case "us": return "美国"
        case "jp": return "日本"
        case "kr": return "韩国"
        case "sg": return "新加坡"
        case "gb": return "英国"
        case "ca": return "加拿大"
        case "au": return "澳大利亚"
        default: return code.uppercased()
        }
    }

    /// Splits a "<storefront>:<id>" catalog handle; bare IDs use the current storefront.
    func splitHandle(_ value: String) -> (storefront: String, id: String) {
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, Self.normalizeStorefront(parts[0]) == parts[0].lowercased(), parts[0].count == 2 {
            return (parts[0].lowercased(), parts[1])
        }
        return (storefront, value)
    }

    // MARK: Token

    private func token() async throws -> String {
        if let cachedToken { return cachedToken }
        if let tokenTask { return try await tokenTask.value }
        let task = Task<String, Error> { [self] in
            if let tokenProvider { return try await tokenProvider() }
            return try await fetchWebToken()
        }
        tokenTask = task
        do {
            let value = try await task.value
            cachedToken = value
            tokenTask = nil
            return value
        } catch {
            tokenTask = nil
            throw error
        }
    }

    private func invalidateToken() {
        cachedToken = nil
        tokenTask = nil
    }

    private func fetchWebToken() async throws -> String {
        let html = try await fetchText(URL(string: "https://music.apple.com/")!)
        if let token = Self.extractToken(from: html) { return token }
        for script in Self.scriptURLs(from: html).prefix(2) {
            try Task.checkCancellation()
            if let body = try? await fetchText(script), let token = Self.extractToken(from: body) {
                return token
            }
        }
        throw AppleMusicError.tokenUnavailable
    }

    private func fetchText(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml,*/*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppleMusicError.tokenUnavailable
        }
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func extractToken(from text: String) -> String? {
        firstMatch(#"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#, in: text)
    }

    nonisolated static func scriptURLs(from html: String) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: #"src="([^"]*?/assets/[^"]*?\.js)""#) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var urls: [URL] = []
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges > 1, let found = Range(match.range(at: 1), in: html) else { continue }
            var value = String(html[found])
            if value.hasPrefix("//") { value = "https:" + value }
            else if value.hasPrefix("/") { value = "https://music.apple.com" + value }
            else if !value.hasPrefix("http") { value = "https://music.apple.com/" + value }
            if let url = URL(string: value), !urls.contains(url) { urls.append(url) }
            if urls.count >= 2 { break }
        }
        return urls
    }

    nonisolated static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }

    // MARK: Transport

    /// One catalog GET. A 401/403 means the scraped web token rotated:
    /// drop it, fetch a fresh one and retry exactly once.
    func getJSON(path: String, query: [(String, String)] = [], searchHost: Bool = false) async throws -> [String: Any] {
        do {
            return try await perform(path: path, query: query, searchHost: searchHost)
        } catch AppleMusicError.httpStatus(let code) where code == 401 || code == 403 {
            invalidateToken()
            return try await perform(path: path, query: query, searchHost: searchHost)
        }
    }

    private func perform(path: String, query: [(String, String)], searchHost: Bool) async throws -> [String: Any] {
        let host = searchHost ? "amp-api.music.apple.com" : "amp-api-edge.music.apple.com"
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/" + path
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw AppleMusicError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppleMusicError.invalidResponse }
        if http.statusCode == 404 { throw AppleMusicError.notFound }
        guard (200..<300).contains(http.statusCode) else { throw AppleMusicError.httpStatus(http.statusCode) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppleMusicError.invalidResponse
        }
        return json
    }

    private func catalogPath(_ storefront: String, _ suffix: String) -> String {
        "v1/catalog/\(storefront)/\(suffix)"
    }

    private func encoded(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? id
    }

    // MARK: Search

    func search(keyword: String, type: NeteaseAPI.SearchType, limit: Int, offset: Int) async throws -> AppleMusicSearchPage {
        let storefront = storefront
        let apiType: String
        switch type {
        case .songs: apiType = "songs"
        case .albums: apiType = "albums"
        case .artists: apiType = "artists"
        case .playlists: apiType = "playlists"
        }
        let wanted = min(max(limit, 1), 100)
        var page = AppleMusicSearchPage()
        var fetched = 0
        var total: Int?
        while fetched < wanted {
            let pageLimit = min(25, wanted - fetched)
            var query: [(String, String)] = [("term", keyword), ("types", apiType),
                ("limit", String(pageLimit)), ("offset", String(offset + fetched)), ("l", "zh-CN")]
            if apiType == "songs" || apiType == "albums" { query.append(("include", "artists,albums")) }
            let root = try await getJSON(path: catalogPath(storefront, "search"), query: query, searchHost: true)
            let result = Self.dict(Self.dict(root["results"])?[apiType])
            let rows = Self.rows(result?["data"])
            let included = Self.rows(root["included"])
            if total == nil { total = Self.int(Self.dict(result?["meta"])?["total"]) }
            switch type {
            case .songs:
                page.songs += rows.compactMap { Self.mapSong($0, included: included, storefront: storefront) }
            case .albums:
                page.albums += rows.compactMap { Self.mapAlbum($0, included: included, storefront: storefront) }
            case .artists:
                page.artists += rows.compactMap { Self.mapArtist($0, storefront: storefront) }
            case .playlists:
                page.playlists += rows.compactMap { Self.mapPlaylist($0, storefront: storefront) }
            }
            fetched += rows.count
            if rows.count < pageLimit { break }
            if let total, offset + fetched >= total { break }
            try Task.checkCancellation()
        }
        page.total = total ?? (offset + fetched)
        return page
    }

    // MARK: Songs / lyrics

    func song(catalogID: String, storefront: String) async throws -> ProviderSong {
        let root = try await getJSON(path: catalogPath(storefront, "songs/\(encoded(catalogID))"),
                                     query: [("include", "artists,albums"), ("l", "zh-CN")])
        guard let item = Self.rows(root["data"]).first,
              let song = Self.mapSong(item, included: Self.rows(root["included"]), storefront: storefront) else {
            throw AppleMusicError.notFound
        }
        return song
    }

    /// LRC text, or nil when Apple has no lyrics for the track.
    func lyric(catalogID: String, storefront: String) async throws -> String? {
        let root = try await getJSON(path: catalogPath(storefront, "songs/\(encoded(catalogID))"),
                                     query: [("include", "lyrics")])
        guard let item = Self.rows(root["data"]).first else { return nil }
        let lyricRows = Self.rows(Self.dict(Self.dict(item["relationships"])?["lyrics"])?["data"])
        let included = Self.rows(root["included"]).filter { ($0["type"] as? String) == "lyrics" }
        let attributes = Self.dict((lyricRows.first ?? included.first)?["attributes"])
        guard let attributes else { return nil }
        let text = Self.lyricText(attributes: attributes)
        return text.isEmpty ? nil : text
    }

    nonisolated static func lyricText(attributes: [String: Any]) -> String {
        if let ttml = attributes["ttml"] as? String {
            let converted = ttmlToLRC(ttml)
            if !converted.isEmpty { return converted }
        }
        return (attributes["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func ttmlToLRC(_ ttml: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<p\b([^>]*)>([\s\S]*?)</p>"#,
                                                   options: [.caseInsensitive]) else { return "" }
        var lines: [String] = []
        for match in regex.matches(in: ttml, range: NSRange(ttml.startIndex..., in: ttml)) {
            guard match.numberOfRanges > 2,
                  let attrRange = Range(match.range(at: 1), in: ttml),
                  let bodyRange = Range(match.range(at: 2), in: ttml) else { continue }
            let attrs = String(ttml[attrRange])
            guard let begin = firstMatch(#"begin\s*=\s*["'][^"']+["']"#, in: attrs),
                  let raw = begin.split(separator: "=").last.map({
                      $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                  }),
                  let milliseconds = ttmlMilliseconds(raw) else { continue }
            let text = stripHTML(String(ttml[bodyRange]))
            guard !text.isEmpty else { continue }
            let minutes = milliseconds / 60_000
            let seconds = Double(milliseconds % 60_000) / 1000
            lines.append(String(format: "[%02d:%05.2f]%@", minutes, seconds, text))
        }
        return lines.joined(separator: "\n")
    }

    nonisolated static func ttmlMilliseconds(_ raw: String) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if value.hasSuffix("s"), let seconds = Double(value.dropLast().replacingOccurrences(of: ",", with: ".")) {
            return Int(seconds * 1000)
        }
        let parts = value.split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3,
              let seconds = Double(parts[parts.count - 1].replacingOccurrences(of: ",", with: ".")),
              let minutes = Int(parts[parts.count - 2]) else { return nil }
        let hours = parts.count == 3 ? (Int(parts[0]) ?? 0) : 0
        return Int((Double(hours * 3600 + minutes * 60) + seconds) * 1000)
    }

    // MARK: Albums / playlists (paginated tracks with fallbacks)

    func albumDetail(handle: String) async throws
        -> (album: ProviderAlbum?, artist: ProviderArtist?, description: String, songs: [ProviderSong]) {
        let (storefront, id) = splitHandle(handle)
        let root = try await getJSON(path: catalogPath(storefront, "albums/\(encoded(id))"),
                                     query: [("include", "tracks,artists"), ("l", "zh-CN")])
        guard let item = Self.rows(root["data"]).first else { throw AppleMusicError.notFound }
        let included = Self.rows(root["included"])
        let album = Self.mapAlbum(item, included: included, storefront: storefront)
        let artist = Self.relationshipRows(item, "artists").first.flatMap { row in
            Self.includedItem(included, type: "artists", id: row["id"] as? String)
                .flatMap { Self.mapArtist($0, storefront: storefront) }
                ?? (row["id"] as? String).map {
                    ProviderArtist(id: "\(storefront):\($0)", name: album?.artistName ?? "",
                                   coverURL: nil, source: .appleMusic)
                }
        }
        let songs = try await allTracks(parentPath: catalogPath(storefront, "albums/\(encoded(id))"),
                                        storefront: storefront, fallbackAlbumID: id,
                                        fallbackArtist: artist)
        let notes = Self.dict(Self.dict(item["attributes"])?["editorialNotes"])
        let description = Self.stripHTML((notes?["standard"] as? String) ?? (notes?["short"] as? String) ?? "")
        return (album, artist, description, songs)
    }

    func playlistDetail(reference: AppleMusicPlaylistReference) async throws
        -> (playlist: ProviderPlaylist?, songs: [ProviderSong]) {
        let storefront = reference.storefront
        let id = reference.playlistID
        let root = try await getJSON(path: catalogPath(storefront, "playlists/\(encoded(id))"),
                                     query: [("include", "tracks"),
                                             ("extend", "editorialArtwork,editorialVideo"), ("l", "zh-CN")])
        guard let item = Self.rows(root["data"]).first else { throw AppleMusicError.notFound }
        let playlist = Self.mapPlaylist(item, storefront: storefront)
        let songs = try await allTracks(parentPath: catalogPath(storefront, "playlists/\(encoded(id))"),
                                        storefront: storefront, fallbackAlbumID: nil, fallbackArtist: nil)
        return (playlist, songs)
    }

    /// Every track of an album/playlist. The relationship endpoint pages at
    /// 100; some catalog entries reject `include`, so fall back to the plain
    /// endpoint and finally to the parent's embedded track list.
    func allTracks(parentPath: String, storefront: String,
                   fallbackAlbumID: String?, fallbackArtist: ProviderArtist?) async throws -> [ProviderSong] {
        for include in [true, false] {
            do {
                return try await pagedTracks(path: parentPath + "/tracks", storefront: storefront,
                                             include: include, fallbackAlbumID: fallbackAlbumID,
                                             fallbackArtist: fallbackArtist)
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        let root = try await getJSON(path: parentPath,
                                     query: [("include", "tracks,artists"), ("l", "zh-CN")])
        guard let parent = Self.rows(root["data"]).first else { throw AppleMusicError.notFound }
        let included = Self.rows(root["included"])
        return Self.relationshipRows(parent, "tracks").compactMap {
            Self.mapSong($0, included: included, storefront: storefront,
                         fallbackAlbumID: fallbackAlbumID, fallbackArtist: fallbackArtist)
        }
    }

    private func pagedTracks(path: String, storefront: String, include: Bool,
                             fallbackAlbumID: String?, fallbackArtist: ProviderArtist?) async throws -> [ProviderSong] {
        var songs: [ProviderSong] = []
        var offset = 0
        while true {
            var query: [(String, String)] = [("limit", "100"), ("offset", String(offset)), ("l", "zh-CN")]
            if include { query.append(("include", "artists,albums")) }
            let root = try await getJSON(path: path, query: query)
            let rows = Self.rows(root["data"])
            let included = Self.rows(root["included"])
            songs += rows.compactMap {
                Self.mapSong($0, included: included, storefront: storefront,
                             fallbackAlbumID: fallbackAlbumID, fallbackArtist: fallbackArtist)
            }
            offset += rows.count
            let total = Self.int(Self.dict(root["meta"])?["total"])
            if rows.count < 100 { break }
            if let total, offset >= total { break }
            if Self.dict(root["links"])?["next"] == nil, total == nil, rows.count < 100 { break }
            try Task.checkCancellation()
        }
        return songs
    }

    // MARK: Artists

    func artistDetail(handle: String) async throws
        -> (artist: ProviderArtist?, description: String, songs: [ProviderSong]) {
        let (storefront, id) = splitHandle(handle)
        async let profile = getJSON(path: catalogPath(storefront, "artists/\(encoded(id))"),
            query: [("extend", "editorialNotes,artistBio,editorialArtwork,bornOrFormed"),
                    ("l", "zh-CN"), ("platform", "web")])
        async let top = getJSON(path: catalogPath(storefront, "artists/\(encoded(id))/view/top-songs"),
            query: [("limit", "50"), ("offset", "0"), ("include", "artists,albums"), ("l", "zh-CN")])
        let (profileRoot, topRoot) = try await (profile, top)
        let item = Self.rows(profileRoot["data"]).first
        let artist = item.flatMap { Self.mapArtist($0, storefront: storefront) }
        let attributes = Self.dict(item?["attributes"])
        let notes = Self.dict(attributes?["editorialNotes"])
        let description = Self.stripHTML((notes?["standard"] as? String) ?? (notes?["short"] as? String)
            ?? (notes?["tagline"] as? String) ?? (attributes?["artistBio"] as? String) ?? "")
        let included = Self.rows(topRoot["included"])
        let songs = Self.rows(topRoot["data"]).compactMap {
            Self.mapSong($0, included: included, storefront: storefront, fallbackArtist: artist)
        }
        return (artist, description, songs)
    }

    func artistAlbums(handle: String, limit: Int, offset: Int) async throws
        -> (albums: [ProviderAlbum], hasMore: Bool) {
        let (storefront, id) = splitHandle(handle)
        let pageLimit = min(max(limit, 1), 50)
        var latest: [ProviderAlbum] = []
        if offset == 0 {
            if let root = try? await getJSON(
                path: catalogPath(storefront, "artists/\(encoded(id))/view/latest-release"),
                query: [("l", "zh-CN")]) {
                latest = Self.rows(root["data"]).compactMap {
                    Self.mapAlbum($0, included: Self.rows(root["included"]), storefront: storefront)
                }
            }
        }
        let root = try await getJSON(path: catalogPath(storefront, "artists/\(encoded(id))/albums"),
            query: [("limit", String(pageLimit)), ("offset", String(offset)), ("l", "zh-CN")])
        let rows = Self.rows(root["data"])
        let included = Self.rows(root["included"])
        var merged: [ProviderAlbum] = []
        var seen = Set<String>()
        for album in latest + rows.compactMap({ Self.mapAlbum($0, included: included, storefront: storefront) }) {
            if seen.insert(album.id).inserted { merged.append(album) }
        }
        let total = Self.int(Self.dict(root["meta"])?["total"])
        let hasMore = total.map { offset + rows.count < $0 } ?? (rows.count >= pageLimit)
        return (merged, hasMore)
    }

    // MARK: Charts / genres / new albums

    func charts(genre: String? = nil, limit: Int = 25) async throws -> AppleMusicCharts {
        let storefront = storefront
        var query: [(String, String)] = [("types", "albums,playlists,songs"),
            ("limit", String(min(max(limit, 1), 25))), ("l", "zh-CN"), ("include", "artists,albums")]
        if let genre, !genre.isEmpty { query.append(("genre", genre)) }
        let root = try await getJSON(path: catalogPath(storefront, "charts"), query: query)
        return Self.mapCharts(root, storefront: storefront)
    }

    nonisolated static func mapCharts(_ root: [String: Any], storefront: String) -> AppleMusicCharts {
        let results = dict(root["results"])
        let included = rows(root["included"])
        var charts = AppleMusicCharts()
        charts.playlists = chartRows(results?["playlists"]).compactMap { mapPlaylist($0, storefront: storefront) }
        charts.songs = chartRows(results?["songs"]).compactMap {
            mapSong($0, included: included, storefront: storefront)
        }
        charts.albums = chartRows(results?["albums"]).compactMap {
            mapAlbum($0, included: included, storefront: storefront)
        }
        return charts
    }

    nonisolated static func chartRows(_ value: Any?) -> [[String: Any]] {
        if let list = value as? [[String: Any]] {
            return list.flatMap { rows($0["data"]) }
        }
        return rows(dict(value)?["data"])
    }

    func genres() async throws -> [AppleMusicGenre] {
        let root = try await getJSON(path: catalogPath(storefront, "genres"),
                                     query: [("l", "zh-CN"), ("limit", "100")])
        return Self.rows(root["data"]).compactMap { item in
            guard let id = item["id"] as? String,
                  let name = (Self.dict(item["attributes"])?["name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name != "音乐", name.lowercased() != "music" else { return nil }
            return AppleMusicGenre(id: id, name: name)
        }
    }

    func newAlbums(limit: Int, offset: Int) async throws -> [ProviderAlbum] {
        guard offset == 0 else { return [] }
        return try await charts(limit: min(max(limit, 1), 25)).albums
    }

    // MARK: Mapping

    nonisolated static func dict(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
    nonisolated static func rows(_ value: Any?) -> [[String: Any]] {
        (value as? [[String: Any]]) ?? []
    }
    nonisolated static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }
    nonisolated static func relationshipRows(_ item: [String: Any], _ name: String) -> [[String: Any]] {
        rows(dict(dict(item["relationships"])?[name])?["data"])
    }
    nonisolated static func includedItem(_ included: [[String: Any]], type: String, id: String?) -> [String: Any]? {
        guard let id else { return nil }
        return included.first { ($0["type"] as? String) == type && ($0["id"] as? String) == id }
    }

    nonisolated static func artworkURL(_ artwork: [String: Any]?, maxDimension: Int = 800,
                                       preserveAspect: Bool = false) -> URL? {
        guard let template = artwork?["url"] as? String, !template.isEmpty else { return nil }
        var width = maxDimension
        var height = maxDimension
        if preserveAspect, let rawWidth = int(artwork?["width"]), let rawHeight = int(artwork?["height"]),
           rawWidth > 0, rawHeight > 0 {
            if rawWidth >= rawHeight {
                height = max(1, Int((Double(maxDimension * rawHeight) / Double(rawWidth)).rounded()))
            } else {
                width = max(1, Int((Double(maxDimension * rawWidth) / Double(rawHeight)).rounded()))
            }
        }
        let value = template.replacingOccurrences(of: "{w}", with: String(width))
            .replacingOccurrences(of: "{h}", with: String(height))
            .replacingOccurrences(of: "{f}", with: "jpg")
        return URL(string: value)
    }

    nonisolated static func editorialArtworkURL(_ attributes: [String: Any]?,
                                                maxDimension: Int = 1200) -> URL? {
        guard let editorial = dict(attributes?["editorialArtwork"]) else { return nil }
        for name in ["superHeroTall", "subscriptionHero", "superHero", "superHeroWide", "storeFlowcase",
                     "bannerUber", "originalFlowcase", "contentTile"] {
            if let url = artworkURL(dict(editorial[name]), maxDimension: maxDimension, preserveAspect: true) {
                return url
            }
        }
        return nil
    }

    nonisolated static func stripHTML(_ value: String) -> String {
        var text = value.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n",
                                              options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        for (entity, replacement) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
                                      ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " ")] {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func mapSong(_ item: [String: Any], included: [[String: Any]] = [],
                                    storefront: String, fallbackAlbumID: String? = nil,
                                    fallbackArtist: ProviderArtist? = nil) -> ProviderSong? {
        guard let attributes = dict(item["attributes"]),
              let name = (attributes["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        let catalogID = (dict(attributes["playParams"])?["catalogId"] as? String)
            ?? (item["id"] as? String) ?? ""
        guard !catalogID.isEmpty else { return nil }

        // Every credited artist, resolved through `included` when present:
        // playback matching needs the full credit list, not just the lead.
        var credits: [ProviderArtist] = []
        var seenArtists = Set<String>()
        for row in relationshipRows(item, "artists") {
            guard let artistID = row["id"] as? String, seenArtists.insert(artistID).inserted else { continue }
            let full = includedItem(included, type: "artists", id: artistID)
            let artistName = (dict(full?["attributes"])?["name"] as? String)
                ?? (dict(row["attributes"])?["name"] as? String) ?? ""
            let cover = artworkURL(dict(dict(full?["attributes"])?["artwork"]))
            credits.append(ProviderArtist(id: "\(storefront):\(artistID)", name: artistName,
                                          coverURL: cover, source: .appleMusic))
        }
        let artistName = (attributes["artistName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if credits.isEmpty {
            if let fallbackArtist {
                credits = [fallbackArtist]
            } else if !artistName.isEmpty {
                credits = [ProviderArtist(id: "\(storefront):name:\(artistName)", name: artistName,
                                          coverURL: nil, source: .appleMusic)]
            }
        } else if credits.count == 1, credits[0].name.isEmpty, !artistName.isEmpty {
            credits[0] = ProviderArtist(id: credits[0].id, name: artistName,
                                        coverURL: credits[0].coverURL, source: .appleMusic)
        }
        let joinedArtists = credits.map(\.name).filter { !$0.isEmpty }.joined(separator: " / ")

        var albumID = relationshipRows(item, "albums").first?["id"] as? String ?? fallbackAlbumID
        if albumID == nil, let url = attributes["url"] as? String {
            albumID = firstMatch(#"/album/(?:[^/]+/)?(\d+)"#, in: url)
                .flatMap { $0.split(separator: "/").last.map(String.init) }
        }
        let preview = rows(attributes["previews"]).first?["url"] as? String
        let reference = AppleMusicTrackReference(
            catalogID: catalogID, storefront: storefront, albumID: albumID,
            artists: credits.isEmpty ? nil : credits,
            isrc: attributes["isrc"] as? String,
            isExplicit: (attributes["contentRating"] as? String)?.lowercased() == "explicit" ? true : nil,
            previewURL: preview.flatMap(URL.init(string:)))
        return ProviderSong(
            id: Int(catalogID) ?? 0, name: name,
            artists: joinedArtists.isEmpty ? artistName : joinedArtists,
            album: (attributes["albumName"] as? String) ?? "",
            coverURL: artworkURL(dict(attributes["artwork"])),
            duration: Double(int(attributes["durationInMillis"]) ?? 0) / 1000,
            source: .appleMusic, appleMusic: reference,
            fee: 0)
    }

    nonisolated static func mapAlbum(_ item: [String: Any], included: [[String: Any]] = [],
                                     storefront: String) -> ProviderAlbum? {
        guard let id = item["id"] as? String, let attributes = dict(item["attributes"]),
              let name = (attributes["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        var artistName = (attributes["artistName"] as? String) ?? ""
        if artistName.isEmpty, let row = relationshipRows(item, "artists").first,
           let full = includedItem(included, type: "artists", id: row["id"] as? String) {
            artistName = (dict(full["attributes"])?["name"] as? String) ?? ""
        }
        var album = ProviderAlbum(id: "\(storefront):\(id)", name: name, artistName: artistName,
                                  coverURL: artworkURL(dict(attributes["artwork"])), source: .appleMusic)
        album.trackCount = int(attributes["trackCount"])
        if let release = attributes["releaseDate"] as? String {
            album.releaseDateMS = releaseDateMS(release)
        }
        return album
    }

    nonisolated static func releaseDateMS(_ value: String) -> Int? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return Int(date.timeIntervalSince1970 * 1000)
            }
        }
        return nil
    }

    nonisolated static func mapArtist(_ item: [String: Any], storefront: String) -> ProviderArtist? {
        guard let id = item["id"] as? String, let attributes = dict(item["attributes"]),
              let name = (attributes["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        let cover = artworkURL(dict(attributes["artwork"]))
            ?? editorialArtworkURL(attributes, maxDimension: 800)
        return ProviderArtist(id: "\(storefront):\(id)", name: name, coverURL: cover, source: .appleMusic)
    }

    nonisolated static func mapPlaylist(_ item: [String: Any], storefront: String) -> ProviderPlaylist? {
        guard let id = item["id"] as? String, let attributes = dict(item["attributes"]),
              let name = (attributes["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        let curator = (attributes["curatorName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var playlist = ProviderPlaylist(
            id: 0, name: name, coverURL: artworkURL(dict(attributes["artwork"])),
            trackCount: int(attributes["trackCount"]) ?? 0, source: .appleMusic,
            creatorName: curator ?? "")
        let description = dict(attributes["description"])
        playlist.appleMusic = AppleMusicPlaylistReference(
            playlistID: id, storefront: storefront, curatorName: curator,
            description: stripHTML((description?["standard"] as? String)
                ?? (description?["short"] as? String) ?? ""),
            heroArtworkURL: editorialArtworkURL(attributes),
            isChart: (attributes["isChart"] as? Bool) == true ? true : nil)
        return playlist
    }
}
