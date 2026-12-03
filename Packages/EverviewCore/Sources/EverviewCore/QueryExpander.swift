import Foundation

/// Turns a free-text description into several photo-search queries.
public protocol QueryExpanding: Sendable {
    /// - Parameter avoiding: queries already used for this theme, so a re-expansion brings new angles.
    func expand(_ description: String, avoiding: [String]) async throws -> [String]
}

public struct HTTPError: LocalizedError, Sendable {
    public let service: String
    public let status: Int
    public let body: String

    public var errorDescription: String? {
        switch status {
        case 401, 403: "\(service) rejected the API key (HTTP \(status))."
        case 429: "\(service) rate limit reached. Try again later."
        default: "\(service) request failed (HTTP \(status))."
        }
    }
}

/// Google Gemini (free tier via Google AI Studio) query expansion.
public struct GeminiQueryExpander: QueryExpanding {
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(apiKey: String, model: String = "gemini-flash-latest", session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    public func expand(_ description: String, avoiding: [String]) async throws -> [String] {
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": Self.prompt(for: description, avoiding: avoiding)]]]],
            "generationConfig": ["responseMimeType": "application/json", "temperature": 1.0],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPError(service: "Gemini", status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }

        struct Response: Decodable {
            struct Candidate: Decodable { let content: Content? }
            struct Content: Decodable { let parts: [Part]? }
            struct Part: Decodable { let text: String? }
            let candidates: [Candidate]?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let text = decoded.candidates?.first?.content?.parts?.compactMap(\.text).joined() ?? ""
        return Self.parseQueries(text)
    }

    static func prompt(for description: String, avoiding: [String]) -> String {
        var prompt = """
        You pick desktop wallpaper photos from a stock photo site such as Unsplash.
        Turn the user's description into 6 short search queries (2-5 words each).
        Keep the subject and mood of the description, but vary the scenes, angles, seasons and times of day \
        so the wallpapers don't all look the same. Use plain words a photo site search understands.
        Return only a JSON array of strings.

        Description: "\(description)"
        """
        if !avoiding.isEmpty {
            prompt += "\nDo not repeat these queries: \(avoiding.joined(separator: "; "))"
        }
        return prompt
    }

    /// Accepts a JSON array, an object with a `queries` array, optionally wrapped in Markdown code fences.
    public static func parseQueries(_ text: String) -> [String] {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let data = Data(cleaned.utf8)
        var raw: [String] = []
        if let array = try? JSONDecoder().decode([String].self, from: data) {
            raw = array
        } else if let object = try? JSONDecoder().decode([String: [String]].self, from: data),
                  let array = object["queries"] ?? object.values.first {
            raw = array
        }

        return clean(raw)
    }

    /// Trims, drops empties and duplicates (ignoring case), and keeps at most 8 queries.
    public static func clean(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for query in raw {
            let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
            if result.count == 8 { break }
        }
        return result
    }
}
