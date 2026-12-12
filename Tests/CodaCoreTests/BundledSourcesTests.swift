import Foundation
import Testing
@testable import CodaCore

@Suite("Bundled custom sources")
struct BundledSourcesTests {
    private static func script(name: String, marker: String = "") -> String {
        """
        /**
         * @name \(name)
         * @version 1.0.0
         * @author Tests
         */
        const { EVENT_NAMES, on, send } = globalThis.lx
        // \(marker)
        on(EVENT_NAMES.request, () => Promise.reject(new Error('unused')))
        send(EVENT_NAMES.inited, { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })
        """
    }

    /// Fifteen fake bundled scripts, including the two 裤佬 variants whose
    /// real headers collide until the bundled copy is disambiguated.
    private static var fakeBundled: [BundledScript] {
        (1...15).map { index in
            let name: String
            switch index {
            case 1: name = "👖裤佬SVIP音源(二改整合版)"
            case 11: name = "👖裤佬SVIP音源(二改整合版)·full"
            default: name = "Bundled \(index)"
            }
            return BundledScript(fileName: String(format: "%02d-fake.js", index),
                                 script: script(name: name, marker: "fake-\(index)"))
        }
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "bundled-sources-tests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    @Test @MainActor func seedsAllBundledSourcesEnabledInOrderOnFirstLaunch() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bundled-\(UUID().uuidString).json")
        let (defaults, suite) = makeDefaults()
        defer {
            try? FileManager.default.removeItem(at: file)
            defaults.removePersistentDomain(forName: suite)
        }

        let store = CustomSourceStore(fileURL: file, defaults: defaults,
                                      bundledScripts: { Self.fakeBundled })
        #expect(store.sources.count == 15)
        #expect(store.sources.allSatisfy { $0.isEnabled })
        #expect(store.sources.first?.name == "👖裤佬SVIP音源(二改整合版)")
        #expect(store.sources[10].name == "👖裤佬SVIP音源(二改整合版)·full")
        #expect(store.sources.map(\.name) == Self.fakeBundled.map {
            CustomSourceStore.header(of: $0.script)["name"]!
        })
        #expect(defaults.bool(forKey: CustomSourceStore.bundledSeededKey))
    }

    @Test @MainActor func seedingRunsOnlyOnceAndDeletedSourcesStayDeleted() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bundled-\(UUID().uuidString).json")
        let (defaults, suite) = makeDefaults()
        defer {
            try? FileManager.default.removeItem(at: file)
            defaults.removePersistentDomain(forName: suite)
        }

        let first = CustomSourceStore(fileURL: file, defaults: defaults,
                                      bundledScripts: { Self.fakeBundled })
        let deleted = first.sources[2]
        first.remove(deleted.id)
        first.setEnabled(first.sources[0].id, false)

        var providerCalls = 0
        let second = CustomSourceStore(fileURL: file, defaults: defaults,
                                       bundledScripts: { providerCalls += 1; return Self.fakeBundled })
        #expect(providerCalls == 0)
        #expect(second.sources.count == 14)
        #expect(!second.sources.contains { $0.name == deleted.name })
        #expect(second.sources.first?.isEnabled == false)
    }

    @Test @MainActor func existingManualSourcesKeepPriorityAndAreNotReplaced() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bundled-\(UUID().uuidString).json")
        let (defaults, suite) = makeDefaults()
        defer {
            try? FileManager.default.removeItem(at: file)
            defaults.removePersistentDomain(forName: suite)
        }

        // The user already imported a source that shares a bundled name,
        // with their own script, and disabled it.
        let manual = CustomSourceStore(fileURL: file)
        let mine = try await manual.importScript(
            Data(Self.script(name: "Bundled 2", marker: "mine").utf8), fileName: "mine.js")
        manual.setEnabled(mine.id, false)

        let store = CustomSourceStore(fileURL: file, defaults: defaults,
                                      bundledScripts: { Self.fakeBundled })
        #expect(store.sources.count == 15)
        #expect(store.sources.first?.id == mine.id)
        #expect(store.sources.first?.script.contains("mine") == true)
        #expect(store.sources.first?.isEnabled == false)
        #expect(store.sources.filter { $0.name == "Bundled 2" }.count == 1)
        #expect(store.sources.dropFirst().allSatisfy { $0.isEnabled })
    }

    @Test @MainActor func plainStoreDoesNotSeed() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bundled-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(CustomSourceStore(fileURL: file).sources.isEmpty)
    }

    /// The real bundled resources: all fifteen scripts present, readable,
    /// LX-shaped, and with unique header names after disambiguation.
    @Test func bundledResourcesAreComplete() {
        let scripts = BundledSources.scripts()
        #expect(scripts.count == BundledSources.fileNames.count)
        #expect(scripts.count == 15)
        #expect(scripts.map(\.fileName) == BundledSources.fileNames.map { $0 + ".js" })
        for item in scripts {
            #expect(item.script.contains("lx"))
            #expect(item.script.utf8.count <= CustomSourceStore.maximumScriptSize)
        }
        let names = scripts.map { CustomSourceStore.header(of: $0.script)["name"] ?? "" }
        #expect(names.allSatisfy { !$0.isEmpty })
        #expect(Set(names).count == names.count)
        #expect(names.contains("👖裤佬SVIP音源(二改整合版)"))
        #expect(names.contains("👖裤佬SVIP音源(二改整合版)·full"))
    }
}
