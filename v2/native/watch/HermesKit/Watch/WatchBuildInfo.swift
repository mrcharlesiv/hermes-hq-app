import Foundation

/// The line at the very bottom of the watch's Settings that says which build is on the wrist, e.g. "Version 1.0.8 (202612141454)".
nonisolated enum WatchBuildInfo {
    /// `short` is `CFBundleShortVersionString`, `build` is `CFBundleVersion`; blank or missing parts are left out.
    /// Nil (no line) when the bundle names neither.
    static func line(short: String?, build: String?) -> String? {
        let short = nonBlank(short)
        let build = nonBlank(build)
        switch (short, build) {
        case let (short?, build?): return "Version \(short) (\(build))"
        case let (short?, nil): return "Version \(short)"
        case let (nil, build?): return "Build \(build)"
        case (nil, nil): return nil
        }
    }

    /// This app's own line.
    static func line(bundle: Bundle = .main) -> String? {
        line(short: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
             build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    /// The text without surrounding blanks, or nil when nothing is left. (Not a `String` extension: HermesKit is also
    /// built into the iPhone app, which already has a `nilIfEmpty`.)
    private static func nonBlank(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
