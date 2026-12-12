import Foundation
import SwiftUI

/// Resolves Apple Music artwork (motion first) for the playing track and
/// caches it per track identity, mirroring the Android player's policy:
/// hits live 12h, misses 5min, failures are not cached, at most 48
/// entries. The provider cover shows immediately; Apple's swaps in when
/// resolved. Stale results for a previous track are dropped.
@MainActor
final class AppleArtworkStore: ObservableObject {
    @Published private(set) var currentKey: String?
    @Published private(set) var current: AppleArtworkResult?

    private struct Entry {
        var result: AppleArtworkResult?
        var expiresAt: Date
    }

    private let resolve: (AppleArtworkQuery) async -> AppleArtworkOutcome
    private var cache: [String: Entry] = [:]
    private var cacheOrder: [String] = []
    private var task: Task<Void, Never>?
    private var generation = 0

    private static let positiveTTL: TimeInterval = 12 * 60 * 60
    private static let negativeTTL: TimeInterval = 5 * 60
    private static let capacity = 48

    init(resolve: @escaping (AppleArtworkQuery) async -> AppleArtworkOutcome = {
        await AppleMusicAPI.shared.resolveArtwork($0)
    }) {
        self.resolve = resolve
    }

    /// Identity for caching and stale-result checks. Apple tracks key on
    /// their catalog ID; others on provider + track ID (title/artist when
    /// the provider has no usable ID).
    nonisolated static func key(for track: Track) -> String {
        if let reference = track.platformSong?.appleMusic {
            return "apple:\(reference.storefront):\(reference.catalogID)"
        }
        if track.id != 0 {
            return "\(track.provider.rawValue):\(track.id)"
        }
        return "\(track.provider.rawValue):\(track.name)|\(track.artistNames)"
    }

    nonisolated static func query(for track: Track) -> AppleArtworkQuery {
        AppleArtworkQuery(
            title: track.name,
            artists: track.artists.map(\.name).filter { !$0.isEmpty },
            album: track.album.name,
            durationMS: track.durationMS,
            appleReference: track.platformSong?.appleMusic)
    }

    func update(track: Track?) {
        guard let track else {
            generation += 1
            task?.cancel()
            task = nil
            currentKey = nil
            current = nil
            return
        }
        let key = Self.key(for: track)
        guard key != currentKey else { return }
        generation += 1
        let generation = generation
        task?.cancel()
        task = nil
        currentKey = key

        if let entry = cache[key] {
            if entry.expiresAt > Date() {
                touch(key)
                current = entry.result
                return
            }
            cache[key] = nil
            cacheOrder.removeAll { $0 == key }
        }
        current = nil

        let query = Self.query(for: track)
        let resolve = resolve
        task = Task { [weak self] in
            let outcome = await resolve(query)
            guard !Task.isCancelled, let self, self.generation == generation,
                  self.currentKey == key else { return }
            self.task = nil
            switch outcome {
            case .found(let result):
                self.store(key, result: result, ttl: Self.positiveTTL)
                self.current = result
            case .none:
                self.store(key, result: nil, ttl: Self.negativeTTL)
                self.current = nil
            case .failed:
                self.current = nil
            }
        }
    }

    private func store(_ key: String, result: AppleArtworkResult?, ttl: TimeInterval) {
        cache[key] = Entry(result: result, expiresAt: Date().addingTimeInterval(ttl))
        touch(key)
        while cacheOrder.count > Self.capacity, let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            cache[oldest] = nil
        }
    }

    private func touch(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }
}
