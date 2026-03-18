import Foundation

actor GroqModelCatalogService {
    static let fallbackModels = [
        "llama-3.1-8b-instant",
        "llama-3.3-70b-versatile",
        "openai/gpt-oss-20b",
        "openai/gpt-oss-120b",
        "moonshotai/kimi-k2-instruct-0905",
        "qwen/qwen3-32b",
        "meta-llama/llama-4-scout-17b-16e-instruct",
    ]

    func fetchAvailableTextModels(apiKey: String) async throws -> [String] {
        guard let url = URL(string: "https://api.groq.com/openai/v1/models") else {
            throw GroqClientError.invalidURL
        }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GroqClientError.invalidResponse
        }
        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw GroqClientError.apiError(httpResponse.statusCode, body)
        }

        let parsed = try JSONDecoder().decode(GroqModelsResponse.self, from: data)
        let filtered = parsed.data
            .map(\.id)
            .filter(Self.isTextModel(_:))

        return Self.sortedModelIDs(from: filtered)
    }

    private static func isTextModel(_ modelID: String) -> Bool {
        let lowered = modelID.lowercased()
        let excludedMarkers = [
            "whisper",
            "tts",
            "speech",
            "orpheus",
            "prompt-guard",
            "safeguard",
        ]
        return !excludedMarkers.contains { lowered.contains($0) }
    }

    private static func sortedModelIDs(from fetched: [String]) -> [String] {
        let uniqueFetched = Array(Set(fetched))
        let preferred = fallbackModels.filter { uniqueFetched.contains($0) }
        let others = uniqueFetched
            .filter { !preferred.contains($0) }
            .sorted()
        return preferred + others
    }
}

private struct GroqModelsResponse: Decodable {
    let data: [GroqModel]
}

private struct GroqModel: Decodable {
    let id: String
}
