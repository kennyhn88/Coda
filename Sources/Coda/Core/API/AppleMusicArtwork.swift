import Foundation

/// Apple Music artwork for the playing track, whatever provider it came
/// from: motion artwork (动态封面) when the album has it, otherwise Apple's
/// static cover. Resolution is best-effort — any failure keeps the
/// provider's own cover.
struct AppleArtworkResult: Equatable, Sendable {
    var motionVideoURL: URL?
    var staticArtworkURL: URL?
    /// Poster frame shipped with the motion asset; shown until the video's
    /// first frame renders and used when motion is reduced.
    var previewFrameURL: URL?

    var isEmpty: Bool { motionVideoURL == nil && staticArtworkURL == nil && previewFrameURL == nil }

    enum Display: Equatable {
        case motion(video: URL, poster: URL?)
        case still(URL)
        case provider
    }

    /// Motion first, then Apple's still, then the provider cover. Reduce
    /// Motion demotes motion to its poster frame (or the still).
    func display(reduceMotion: Bool) -> Display {
        if let motionVideoURL, !reduceMotion {
            return .motion(video: motionVideoURL, poster: previewFrameURL ?? staticArtworkURL)
        }
        if let still = staticArtworkURL ?? previewFrameURL { return .still(still) }
        return .provider
    }

    mutating func merge(_ other: AppleArtworkResult) {
        if motionVideoURL == nil { motionVideoURL = other.motionVideoURL }
        if previewFrameURL == nil { previewFrameURL = other.previewFrameURL }
        if let otherStill = other.staticArtworkURL { staticArtworkURL = otherStill }
    }
}

/// What the resolver knows about the playing track.
struct AppleArtworkQuery: Equatable, Sendable {
    var title: String
    var artists: [String]
    var album: String
    var durationMS: Int
    var appleReference: AppleMusicTrackReference?
}

enum AppleArtworkOutcome: Equatable {
    case found(AppleArtworkResult)
    /// Apple answered and has nothing usable; safe to negative-cache.
    case none
    /// Network/token failure; not proof of absence, do not cache.
    case failed
}

/// One search hit considered for artwork matching.
struct AppleArtworkCandidate: Equatable {
    var title: String
    var artist: String
    var album: String
    var durationMS: Int
    var albumID: String?
    var staticArtworkURL: URL?
}

extension AppleMusicAPI {
    // MARK: Resolution

    /// Cheapest reliable path per track identity:
    /// Apple track with a known album → one album fetch; Apple track
    /// without → song fetch (album relationship + extend), album fetch
    /// only if motion is still missing; ISRC → filter lookup; anything
    /// else → title+artist search, strict match, then the album fetch
    /// for motion. At most two catalog requests.
    func resolveArtwork(_ query: AppleArtworkQuery) async -> AppleArtworkOutcome {
        do {
            if let reference = query.appleReference {
                do {
                    if let albumID = reference.albumID, !albumID.isEmpty {
                        let result = try await albumArtwork(albumID: albumID, storefront: reference.storefront)
                        if !result.isEmpty { return .found(result) }
                    } else if let result = try await songArtwork(catalogID: reference.catalogID,
                                                                 storefront: reference.storefront),
                              !result.isEmpty {
                        return .found(result)
                    } else if let isrc = reference.isrc, !isrc.isEmpty,
                              let result = try await isrcArtwork(isrc, storefront: reference.storefront),
                              !result.isEmpty {
                        return .found(result)
                    }
                } catch AppleMusicError.notFound {
                    // Catalog entry gone from its storefront; the search
                    // below may still find the album in the current one.
                }
            }
            guard let candidate = try await searchArtworkCandidate(query) else { return .none }
            var result = AppleArtworkResult(staticArtworkURL: candidate.staticArtworkURL)
            if let albumID = candidate.albumID, !albumID.isEmpty {
                result.merge(try await albumArtwork(albumID: albumID, storefront: storefront))
            }
            return result.isEmpty ? .none : .found(result)
        } catch is CancellationError {
            return .failed
        } catch AppleMusicError.notFound {
            return .none
        } catch {
            return .failed
        }
    }

    private func albumArtwork(albumID: String, storefront: String) async throws -> AppleArtworkResult {
        let root = try await getJSON(
            path: "v1/catalog/\(storefront)/albums/\(albumID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? albumID)",
            query: [("extend", "editorialVideo"), ("l", "zh-CN")])
        guard let item = Self.rows(root["data"]).first else { return AppleArtworkResult() }
        return Self.artworkResult(attributes: Self.dict(item["attributes"]))
    }

    /// Song fetch that also asks for the album relationship and the
    /// editorial video extension; motion may arrive on either the song or
    /// the included album. Falls back to the album fetch when it doesn't.
    private func songArtwork(catalogID: String, storefront: String) async throws -> AppleArtworkResult? {
        let root = try await getJSON(
            path: "v1/catalog/\(storefront)/songs/\(catalogID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? catalogID)",
            query: [("include", "albums"), ("extend", "editorialVideo"), ("l", "zh-CN")])
        guard let item = Self.rows(root["data"]).first else { return nil }
        return try await artworkResult(song: item, included: Self.rows(root["included"]),
                                       storefront: storefront)
    }

    private func isrcArtwork(_ isrc: String, storefront: String) async throws -> AppleArtworkResult? {
        let root = try await getJSON(
            path: "v1/catalog/\(storefront)/songs",
            query: [("filter[isrc]", isrc), ("include", "albums"),
                    ("extend", "editorialVideo"), ("l", "zh-CN")])
        guard let item = Self.rows(root["data"]).first else { return nil }
        return try await artworkResult(song: item, included: Self.rows(root["included"]),
                                       storefront: storefront)
    }

    private func artworkResult(song item: [String: Any], included: [[String: Any]],
                               storefront: String) async throws -> AppleArtworkResult {
        var result = Self.artworkResult(attributes: Self.dict(item["attributes"]))
        let albumID = Self.relationshipRows(item, "albums").first?["id"] as? String
        if let albumID,
           let album = Self.includedItem(included, type: "albums", id: albumID) {
            result.merge(Self.artworkResult(attributes: Self.dict(album["attributes"])))
        }
        if result.motionVideoURL == nil, let albumID, !albumID.isEmpty {
            result.merge(try await albumArtwork(albumID: albumID, storefront: storefront))
        }
        return result
    }

    private func searchArtworkCandidate(_ query: AppleArtworkQuery) async throws -> AppleArtworkCandidate? {
        let term = ([query.title] + Array(query.artists.prefix(1)))
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !term.isEmpty else { return nil }
        let root = try await getJSON(
            path: "v1/catalog/\(storefront)/search",
            query: [("term", term), ("types", "songs"), ("limit", "10"),
                    ("include", "albums"), ("l", "zh-CN")],
            searchHost: true)
        let rows = Self.rows(Self.dict(Self.dict(root["results"])?["songs"])?["data"])
        let candidates = rows.compactMap { Self.artworkCandidate($0) }
        guard let index = Self.bestCandidateIndex(query: query, candidates: candidates) else { return nil }
        return candidates[index]
    }

    // MARK: Parsing (pure, fixture-tested)

    nonisolated static func artworkResult(attributes: [String: Any]?) -> AppleArtworkResult {
        var result = AppleArtworkResult(
            staticArtworkURL: artworkURL(dict(attributes?["artwork"]), maxDimension: 1200))
        if let motion = editorialVideo(attributes) {
            result.motionVideoURL = motion.video
            result.previewFrameURL = motion.previewFrame
        }
        return result
    }

    /// `editorialVideo` hangs off album attributes when the request asks
    /// for `extend=editorialVideo`. Square variants first — the player
    /// cover is square; tall is a last resort and gets center-cropped.
    nonisolated static func editorialVideo(_ attributes: [String: Any]?)
        -> (video: URL, previewFrame: URL?)? {
        guard let editorial = dict(attributes?["editorialVideo"]) else { return nil }
        for name in ["motionDetailSquare", "motionSquareVideo1x1",
                     "motionDetailTall", "motionTallVideo3x4", "motionDetail"] {
            guard let entry = dict(editorial[name]),
                  let raw = entry["video"] as? String,
                  let video = validatedMotionURL(raw) else { continue }
            let preview: URL?
            if let frame = dict(entry["previewFrame"]) {
                preview = artworkURL(frame, maxDimension: 1200)
            } else if let frame = entry["previewFrame"] as? String {
                preview = URL(string: frame)
            } else {
                preview = nil
            }
            return (video, preview)
        }
        return nil
    }

    /// Same validation as the Android player: HTTPS HLS on Apple's CDN.
    /// Motion artwork is served from mvod.itunes.apple.com, stills from
    /// mzstatic — both must pass.
    nonisolated static func validatedMotionURL(_ value: String) -> URL? {
        guard value.count <= 4096, let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "mzstatic.com" || host.hasSuffix(".mzstatic.com")
                || host.hasSuffix(".itunes.apple.com"),
              url.path.lowercased().hasSuffix(".m3u8") else { return nil }
        return url
    }

    nonisolated static func artworkCandidate(_ item: [String: Any]) -> AppleArtworkCandidate? {
        guard let attributes = dict(item["attributes"]),
              let name = (attributes["name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return AppleArtworkCandidate(
            title: name,
            artist: (attributes["artistName"] as? String) ?? "",
            album: (attributes["albumName"] as? String) ?? "",
            durationMS: int(attributes["durationInMillis"]) ?? 0,
            albumID: relationshipRows(item, "albums").first?["id"] as? String,
            staticArtworkURL: artworkURL(dict(attributes["artwork"]), maxDimension: 1200))
    }

    // MARK: Search matching (pure, fixture-tested)

    /// Strict like the playback matcher: a wrong cover is worse than the
    /// provider's own. Title must match (bracketed annotations ignored),
    /// the lead artist must be credited, durations must agree when both
    /// are known, and version markers (live/remix/…) must not conflict.
    nonisolated static func bestCandidateIndex(query: AppleArtworkQuery,
                                               candidates: [AppleArtworkCandidate]) -> Int? {
        let expectedArtists = query.artists.map(AudioSourceTrackMatcher.normalized)
            .filter { !$0.isEmpty }
        guard let primaryArtist = expectedArtists.first else { return nil }
        var best: (index: Int, score: Int)?
        for (index, candidate) in candidates.prefix(10).enumerated() {
            let exactTitle = AudioSourceTrackMatcher.normalized(candidate.title)
                == AudioSourceTrackMatcher.normalized(query.title)
            let strippedTitle = !AudioSourceTrackMatcher.normalized(
                AudioSourceTrackMatcher.stripped(query.title)).isEmpty
                && AudioSourceTrackMatcher.normalized(AudioSourceTrackMatcher.stripped(candidate.title))
                    == AudioSourceTrackMatcher.normalized(AudioSourceTrackMatcher.stripped(query.title))
            guard exactTitle || strippedTitle else { continue }
            guard !hasVersionConflict(query.title, candidate.title) else { continue }
            let offered = candidate.artist
                .split(whereSeparator: { "/&、,，;；".contains($0) })
                .map { AudioSourceTrackMatcher.normalized(String($0)) }
                .filter { !$0.isEmpty }
            guard offered.contains(primaryArtist) else { continue }
            var score = exactTitle ? 120 : 100
            if query.durationMS > 0, candidate.durationMS > 0 {
                let difference = abs(candidate.durationMS - query.durationMS)
                guard difference <= AudioSourceTrackMatcher.maximumDurationDifferenceMS else { continue }
                score += 20 - difference / 250
            }
            if !query.album.isEmpty,
               AudioSourceTrackMatcher.normalized(candidate.album)
                == AudioSourceTrackMatcher.normalized(query.album) {
                score += 15
            }
            if Set(offered) == Set(expectedArtists) { score += 10 }
            if candidate.staticArtworkURL != nil { score += 1 }
            if best == nil || score > best!.score { best = (index, score) }
        }
        return best?.index
    }

    private nonisolated static func hasVersionConflict(_ original: String, _ candidate: String) -> Bool {
        let markers = ["live", "remix", "伴奏", "dj", "cover", "翻唱", "instrumental", "karaoke", "现场", "纯音乐"]
        let originalMarkers = Set(markers.filter {
            AudioSourceTrackMatcher.normalized(original).contains($0)
        })
        let candidateMarkers = Set(markers.filter {
            AudioSourceTrackMatcher.normalized(candidate).contains($0)
        })
        return originalMarkers != candidateMarkers
    }
}
