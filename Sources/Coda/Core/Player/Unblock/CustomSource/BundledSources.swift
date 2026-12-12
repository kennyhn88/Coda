import Foundation

/// One LX script shipped inside the app, seeded into `CustomSourceStore`
/// enabled on first launch.
struct BundledScript: Sendable {
    let fileName: String
    let script: String
}

/// The LX custom sources bundled with the app, in seed order (the order
/// they are tried in on a fresh install). The scripts live in
/// `BundledSources/` next to this file and ship as a SwiftPM `.copy`
/// resource: Xcode embeds `Coda_CodaCore.bundle` in the iOS app, and
/// `Scripts/build-app.sh` copies SwiftPM bundles into the Mac app's
/// `Contents/Resources`.
enum BundledSources {
    /// Ordered bundled script file names (without extension). Explicit
    /// rather than a directory listing so seed order is deterministic and
    /// a missing file is visible instead of silently reordering sources.
    static let fileNames = [
        "01-kulao-lx",
        "02-lx-02-hyw",
        "03-lx-03-fish",
        "04-lx-04-xinghai",
        "05-lx-05-quandou",
        "06-lx-06-molan",
        "07-lx-07-hubhui",
        "08-lx-08-jiexiang",
        "09-lx-09-ciallo",
        "10-lx-10-qdy",
        "11-lx-11-kulao-full",
        "12-lx-12-yuningxi",
        "13-lx-13-anni-v5",
        "14-lx-14-dujia-v8",
        "15-lx-15-qixian",
    ]

    /// Reads every bundled script that is present, in seed order.
    /// Unreadable files are skipped; callers compare the count against
    /// `fileNames` if they need to know the bundle was complete.
    static func scripts() -> [BundledScript] {
        // The macOS packaging script embeds SwiftPM bundles in Contents/Resources.
        let bundle = Bundle.main.url(forResource: "Coda_CodaCore", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? .module
        return fileNames.compactMap { name in
            guard let url = bundle.url(forResource: name, withExtension: "js", subdirectory: "BundledSources"),
                  let script = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return BundledScript(fileName: name + ".js", script: script)
        }
    }
}
