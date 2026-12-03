import Foundation

/// Where the app gets photos from. Normally the Everview key server (`EVERVIEW_SERVER_HOST`), so the
/// app contains no keys. For development, keys from `Config/Secrets.xcconfig` (gitignored) also work.
/// Environment variables with the same names override them, which is handy when running from Xcode.
enum Secrets {
    static var geminiAPIKey: String? { value(plist: "GeminiAPIKey", env: "GEMINI_API_KEY") }
    static var unsplashAccessKey: String? { value(plist: "UnsplashAccessKey", env: "UNSPLASH_ACCESS_KEY") }
    static var geminiModel: String { value(plist: "GeminiModel", env: "GEMINI_MODEL") ?? "gemini-flash-latest" }

    /// The Everview key server (see server/README.md). Release builds use this and ship without keys.
    static var serverURL: URL? {
        value(plist: "EverviewServerHost", env: "EVERVIEW_SERVER_HOST").flatMap { URL(string: "https://" + $0) }
    }

    private static func value(plist key: String, env: String) -> String? {
        let raw = ProcessInfo.processInfo.environment[env]
            ?? Bundle.main.object(forInfoDictionaryKey: key) as? String
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.hasPrefix("$(") // build setting wasn't defined
        else { return nil }
        return trimmed
    }
}
