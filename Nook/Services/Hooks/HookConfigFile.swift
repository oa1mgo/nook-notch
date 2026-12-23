import Foundation

/// Loads a provider's hook configuration without ever clobbering it.
///
/// A missing file is a normal first install, so callers start from an empty
/// object. A file that exists but cannot be read or parsed must abort the
/// install instead: writing generated configuration over it would erase hooks
/// (and, for files like WorkBuddy's settings.json, unrelated settings) the user
/// can still recover by hand.
enum HookConfigFile {
    enum Failure: Error {
        case unreadable(URL)
        case malformed(URL)
    }

    static func loadOrStart(_ url: URL) -> Result<[String: Any], Failure> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .success([:])
        }
        guard let data = try? Data(contentsOf: url) else {
            return .failure(.unreadable(url))
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.malformed(url))
        }
        return .success(json)
    }
}
