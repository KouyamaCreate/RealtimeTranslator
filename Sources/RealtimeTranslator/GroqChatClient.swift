import Foundation

enum GroqClientError: LocalizedError {
    case invalidURL
    case invalidResponse
    case apiError(Int, String)
    case networkError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Groq API URLを構築できませんでした。"
        case .invalidResponse:
            return "Groq APIから無効な応答が返りました。"
        case let .apiError(status, body):
            return "Groq API error \(status): \(Self.summarize(body: body))"
        case let .networkError(message):
            return "Groq APIとの通信に失敗しました: \(message)"
        }
    }

    var isTransient: Bool {
        switch self {
        case let .apiError(status, _):
            return [408, 409, 425, 429, 500, 502, 503, 504, 529].contains(status)
        case .networkError:
            return true
        case .invalidURL, .invalidResponse:
            return false
        }
    }

    var userFacingSummary: String {
        switch self {
        case .invalidURL:
            return "API URLが不正です"
        case .invalidResponse:
            return "応答の形式が不正です"
        case let .apiError(status, body):
            return "\(status): \(Self.summarize(body: body))"
        case let .networkError(message):
            return message
        }
    }

    private static func summarize(body: String) -> String {
        if let data = body.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(GroqAPIErrorEnvelope.self, from: data),
           let message = parsed.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty {
            return message
        }

        let compact = body
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if compact.isEmpty {
            return "message unavailable"
        }
        return String(compact.prefix(180))
    }
}

struct GroqChatClient {
    let apiKey: String
    let model: String

    func complete(
        systemPrompt: String,
        userPrompt: String,
        temperature: Double = 0,
        timeout: TimeInterval = 90,
        maxAttempts: Int = 3
    ) async throws -> String {
        var lastError: GroqClientError?

        for attempt in 1 ... max(1, maxAttempts) {
            do {
                return try await performRequest(
                    systemPrompt: systemPrompt,
                    userPrompt: userPrompt,
                    temperature: temperature,
                    timeout: timeout
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let normalized = normalize(error)
                lastError = normalized
                guard attempt < maxAttempts, normalized.isTransient else {
                    throw normalized
                }
                try await Task.sleep(nanoseconds: retryDelayNanoseconds(for: attempt))
            }
        }

        throw lastError ?? .invalidResponse
    }

    private func performRequest(
        systemPrompt: String,
        userPrompt: String,
        temperature: Double,
        timeout: TimeInterval
    ) async throws -> String {
        guard let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") else {
            throw GroqClientError.invalidURL
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(
            GroqChatRequest(
                model: model,
                temperature: temperature,
                messages: [
                    .init(role: "system", content: systemPrompt),
                    .init(role: "user", content: userPrompt),
                ]
            )
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GroqClientError.invalidResponse
        }
        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw GroqClientError.apiError(httpResponse.statusCode, body)
        }

        let parsed = try JSONDecoder().decode(GroqChatResponse.self, from: data)
        guard let content = parsed.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty else {
            throw GroqClientError.invalidResponse
        }

        return content
    }

    private func normalize(_ error: Error) -> GroqClientError {
        if let groqError = error as? GroqClientError {
            return groqError
        }
        if error is DecodingError {
            return .invalidResponse
        }
        if let urlError = error as? URLError {
            return .networkError(Self.describe(urlError))
        }
        return .networkError(error.localizedDescription)
    }

    private func retryDelayNanoseconds(for attempt: Int) -> UInt64 {
        let seconds = min(pow(2.0, Double(attempt - 1)) * 0.75, 4.0)
        return UInt64(seconds * 1_000_000_000)
    }

    private static func describe(_ error: URLError) -> String {
        switch error.code {
        case .timedOut:
            return "通信がタイムアウトしました"
        case .networkConnectionLost:
            return "通信が途中で切断されました"
        case .notConnectedToInternet:
            return "インターネット未接続です"
        case .cannotConnectToHost, .cannotFindHost:
            return "Groq APIへ接続できません"
        case .dnsLookupFailed:
            return "DNS解決に失敗しました"
        default:
            return error.localizedDescription
        }
    }
}

private struct GroqChatRequest: Encodable {
    let model: String
    let temperature: Double
    let messages: [Message]

    struct Message: Encodable {
        let role: String
        let content: String
    }
}

private struct GroqChatResponse: Decodable {
    let choices: [Choice]

    struct Choice: Decodable {
        let message: Message
    }

    struct Message: Decodable {
        let content: String?
    }
}

private struct GroqAPIErrorEnvelope: Decodable {
    let error: GroqAPIErrorPayload?
}

private struct GroqAPIErrorPayload: Decodable {
    let message: String?
}
