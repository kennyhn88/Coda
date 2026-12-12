import Foundation
import Testing
@testable import CodaCore

private let motionURL = "https://mvod.itunes.apple.com/itunes-assets/HLSVideo221/v4/aa/bb/cc/motion.m3u8"
private let artworkTemplate = "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/aa/bb/{w}x{h}bb.{f}"

private func albumAttributes(withMotion: Bool = true) -> [String: Any] {
    var attributes: [String: Any] = [
        "name": "专辑", "artistName": "甲",
        "artwork": ["url": artworkTemplate, "width": 3000, "height": 3000],
    ]
    if withMotion {
        attributes["editorialVideo"] = [
            "motionDetailSquare": [
                "video": motionURL,
                "previewFrame": ["url": "https://is1-ssl.mzstatic.com/image/thumb/preview/{w}x{h}bb.{f}",
                                 "width": 1200, "height": 1200],
            ],
            "motionDetailTall": [
                "video": "https://mvod.itunes.apple.com/tall.m3u8",
            ],
        ]
    }
    return attributes
}

@Suite struct AppleArtworkParsingTests {
    @Test func parsesMotionAndStill() {
        let result = AppleMusicAPI.artworkResult(attributes: albumAttributes())
        #expect(result.motionVideoURL?.absoluteString == motionURL)
        #expect(result.staticArtworkURL?.absoluteString
            == "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/aa/bb/1200x1200bb.jpg")
        #expect(result.previewFrameURL?.absoluteString
            == "https://is1-ssl.mzstatic.com/image/thumb/preview/1200x1200bb.jpg")
    }

    @Test func squareMotionWinsOverTall() {
        let motion = AppleMusicAPI.editorialVideo(albumAttributes())
        #expect(motion?.video.absoluteString == motionURL)
    }

    @Test func noEditorialVideoKeepsStill() {
        let result = AppleMusicAPI.artworkResult(attributes: albumAttributes(withMotion: false))
        #expect(result.motionVideoURL == nil)
        #expect(result.staticArtworkURL != nil)
        #expect(!result.isEmpty)
    }

    @Test func rejectsNonAppleMotionURLs() {
        #expect(AppleMusicAPI.validatedMotionURL("https://example.com/motion.m3u8") == nil)
        #expect(AppleMusicAPI.validatedMotionURL("http://mvod.itunes.apple.com/motion.m3u8") == nil)
        #expect(AppleMusicAPI.validatedMotionURL("https://mvod.itunes.apple.com/motion.mp4") == nil)
        #expect(AppleMusicAPI.validatedMotionURL(motionURL) != nil)
    }

    @Test func displayPriority() {
        let motion = URL(string: motionURL)!
        let still = URL(string: "https://is1-ssl.mzstatic.com/still.jpg")!
        let poster = URL(string: "https://is1-ssl.mzstatic.com/poster.jpg")!
        let full = AppleArtworkResult(motionVideoURL: motion, staticArtworkURL: still,
                                      previewFrameURL: poster)
        #expect(full.display(reduceMotion: false) == .motion(video: motion, poster: poster))
        #expect(full.display(reduceMotion: true) == .still(still))
        #expect(AppleArtworkResult(motionVideoURL: motion, previewFrameURL: poster)
            .display(reduceMotion: true) == .still(poster))
        #expect(AppleArtworkResult(staticArtworkURL: still).display(reduceMotion: false) == .still(still))
        #expect(AppleArtworkResult().display(reduceMotion: false) == .provider)
    }
}

@Suite struct AppleArtworkMatchingTests {
    private func candidate(_ title: String, artist: String = "甲", album: String = "专辑",
                           durationMS: Int = 200_000) -> AppleArtworkCandidate {
        AppleArtworkCandidate(title: title, artist: artist, album: album,
                              durationMS: durationMS, albumID: "99",
                              staticArtworkURL: URL(string: "https://is1-ssl.mzstatic.com/a.jpg"))
    }

    private var query: AppleArtworkQuery {
        AppleArtworkQuery(title: "晴天", artists: ["甲"], album: "专辑",
                          durationMS: 200_000, appleReference: nil)
    }

    @Test func picksExactMatch() {
        let candidates = [candidate("晴天", artist: "乙"), candidate("晴天")]
        #expect(AppleMusicAPI.bestCandidateIndex(query: query, candidates: candidates) == 1)
    }

    @Test func rejectsWrongArtistAndDuration() {
        #expect(AppleMusicAPI.bestCandidateIndex(
            query: query, candidates: [candidate("晴天", artist: "乙")]) == nil)
        #expect(AppleMusicAPI.bestCandidateIndex(
            query: query, candidates: [candidate("晴天", durationMS: 240_000)]) == nil)
    }

    @Test func rejectsVersionConflict() {
        #expect(AppleMusicAPI.bestCandidateIndex(
            query: query, candidates: [candidate("晴天 (Live)")]) == nil)
    }

    @Test func bracketedAnnotationStillMatches() {
        var annotated = query
        annotated.title = "晴天 (电影插曲)"
        #expect(AppleMusicAPI.bestCandidateIndex(
            query: annotated, candidates: [candidate("晴天")]) == 0)
    }

    @Test func unknownDurationFallsBackToTitleArtistAlbum() {
        var noDuration = query
        noDuration.durationMS = 0
        #expect(AppleMusicAPI.bestCandidateIndex(
            query: noDuration, candidates: [candidate("晴天", durationMS: 0)]) == 0)
    }
}

/// Answers catalog requests from a handler, recording paths.
private final class ArtworkFixture: URLProtocol, @unchecked Sendable {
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

private func artworkJSON(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

@MainActor
private func artworkFixtureAPI() -> AppleMusicAPI {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ArtworkFixture.self]
    return AppleMusicAPI(configuration: configuration, storefront: "cn",
                         tokenProvider: { "fixture-token" })
}

@MainActor @Suite(.serialized) struct AppleArtworkResolutionTests {
    @Test func appleTrackWithAlbumIsOneRequest() async {
        ArtworkFixture.reset { _ in
            (200, artworkJSON(["data": [["id": "99", "type": "albums",
                                         "attributes": albumAttributes()]]]))
        }
        let reference = AppleMusicTrackReference(catalogID: "123", storefront: "cn", albumID: "99")
        let outcome = await artworkFixtureAPI().resolveArtwork(
            AppleArtworkQuery(title: "晴天", artists: ["甲"], album: "专辑",
                              durationMS: 200_000, appleReference: reference))
        #expect(ArtworkFixture.requests.count == 1)
        #expect(ArtworkFixture.requests.first?.url?.path.hasSuffix("/albums/99") == true)
        #expect(ArtworkFixture.requests.first?.url?.query?.contains("extend=editorialVideo") == true)
        guard case .found(let result) = outcome else {
            Issue.record("expected found, got \(outcome)")
            return
        }
        #expect(result.motionVideoURL?.absoluteString == motionURL)
    }

    @Test func searchMatchThenAlbumFetchForMotion() async {
        ArtworkFixture.reset { request in
            let path = request.url!.path
            if path.hasSuffix("/search") {
                return (200, artworkJSON(["results": ["songs": ["data": [[
                    "id": "123", "type": "songs",
                    "attributes": ["name": "晴天", "artistName": "甲", "albumName": "专辑",
                                   "durationInMillis": 200_000,
                                   "artwork": ["url": artworkTemplate, "width": 3000, "height": 3000]],
                    "relationships": ["albums": ["data": [["id": "99", "type": "albums"]]]],
                ]]]]]))
            }
            if path.hasSuffix("/albums/99") {
                return (200, artworkJSON(["data": [["id": "99", "type": "albums",
                                                    "attributes": albumAttributes()]]]))
            }
            return (404, artworkJSON([:]))
        }
        let outcome = await artworkFixtureAPI().resolveArtwork(
            AppleArtworkQuery(title: "晴天", artists: ["甲"], album: "专辑",
                              durationMS: 200_000, appleReference: nil))
        #expect(ArtworkFixture.requests.count == 2)
        guard case .found(let result) = outcome else {
            Issue.record("expected found, got \(outcome)")
            return
        }
        #expect(result.motionVideoURL?.absoluteString == motionURL)
        #expect(result.staticArtworkURL != nil)
    }

    @Test func noSearchMatchIsNoneNotFailure() async {
        ArtworkFixture.reset { _ in
            (200, artworkJSON(["results": ["songs": ["data": []]]]))
        }
        let outcome = await artworkFixtureAPI().resolveArtwork(
            AppleArtworkQuery(title: "晴天", artists: ["甲"], album: "专辑",
                              durationMS: 200_000, appleReference: nil))
        #expect(outcome == .none)
    }

    @Test func serverErrorIsFailure() async {
        ArtworkFixture.reset { _ in (500, artworkJSON([:])) }
        let outcome = await artworkFixtureAPI().resolveArtwork(
            AppleArtworkQuery(title: "晴天", artists: ["甲"], album: "专辑",
                              durationMS: 200_000, appleReference: nil))
        #expect(outcome == .failed)
    }
}
