#if DEBUG
    import Foundation

    /// Local Xcode builds can share both a bundle ID and a version number.
    public enum DebugBuild {
        @MainActor public static let label: String = {
            let prefix = CalendarEngine.isDemoMode ? "Offline preview" : "Debug"
            guard let file = Bundle.main.url(forResource: "MagnifiCalBuild", withExtension: "txt"),
                  let stamp = try? String(contentsOf: file, encoding: .utf8), !stamp.isEmpty
            else { return prefix }
            return "\(prefix) · \(stamp)"
        }()
    }
#endif
