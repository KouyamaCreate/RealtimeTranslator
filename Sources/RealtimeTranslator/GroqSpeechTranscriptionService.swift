import Foundation

struct GroqSpeechTranscriptionResult: Sendable {
    let text: String
    let latencyMs: Double
}

actor GroqSpeechTranscriptionService {
    static let defaultModel = "whisper-large-v3-turbo"

    func transcribeSegment(
        samples: [Float],
        sampleRate: Int,
        language: String?,
        prompt: String,
        apiKey: String,
        model: String = defaultModel,
        timeout: TimeInterval = 45,
        maxAttempts: Int = 3
    ) async throws -> GroqSpeechTranscriptionResult {
        var lastError: GroqClientError?

        for attempt in 1 ... max(1, maxAttempts) {
            do {
                return try await performRequest(
                    samples: samples,
                    sampleRate: sampleRate,
                    language: language,
                    prompt: prompt,
                    apiKey: apiKey,
                    model: model,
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
        samples: [Float],
        sampleRate: Int,
        language: String?,
        prompt: String,
        apiKey: String,
        model: String,
        timeout: TimeInterval
    ) async throws -> GroqSpeechTranscriptionResult {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else {
            throw GroqClientError.invalidURL
        }

        let audioData = WAVEncoder.encodeMono16BitPCM(samples: samples, sampleRate: sampleRate)
        let boundary = "Boundary-\(UUID().uuidString)"

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = makeRequestBody(
            boundary: boundary,
            audioData: audioData,
            model: model,
            language: language,
            prompt: prompt
        )

        let startedAt = Date()
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GroqClientError.invalidResponse
        }
        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw GroqClientError.apiError(httpResponse.statusCode, body)
        }

        guard
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else {
            throw GroqClientError.invalidResponse
        }

        return GroqSpeechTranscriptionResult(
            text: text,
            latencyMs: Date().timeIntervalSince(startedAt) * 1_000
        )
    }

    private func makeRequestBody(
        boundary: String,
        audioData: Data,
        model: String,
        language: String?,
        prompt: String
    ) -> Data {
        var body = Data()

        func append(_ string: String) {
            body.append(Data(string.utf8))
        }

        func appendField(name: String, value: String) {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }

        appendField(name: "model", value: model)
        appendField(name: "response_format", value: "text")
        appendField(name: "temperature", value: "0")

        if let language, !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            appendField(name: "language", value: language)
        }

        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            appendField(name: "prompt", value: trimmedPrompt)
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"segment.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(audioData)
        append("\r\n")
        append("--\(boundary)--\r\n")

        return body
    }

    private func normalize(_ error: Error) -> GroqClientError {
        if let groqError = error as? GroqClientError {
            return groqError
        }
        if error is DecodingError {
            return .invalidResponse
        }
        if let urlError = error as? URLError {
            return .networkError(describe(urlError))
        }
        return .networkError(error.localizedDescription)
    }

    private func retryDelayNanoseconds(for attempt: Int) -> UInt64 {
        let seconds = min(pow(2.0, Double(attempt - 1)) * 0.75, 4.0)
        return UInt64(seconds * 1_000_000_000)
    }

    private func describe(_ error: URLError) -> String {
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

private enum WAVEncoder {
    static func encodeMono16BitPCM(samples: [Float], sampleRate: Int) -> Data {
        let bytesPerSample = MemoryLayout<Int16>.size
        let channelCount = 1
        let pcmByteCount = samples.count * bytesPerSample
        let riffChunkSize = 36 + pcmByteCount
        let byteRate = sampleRate * channelCount * bytesPerSample
        let blockAlign = channelCount * bytesPerSample

        var data = Data()

        func appendASCII(_ string: String) {
            data.append(Data(string.utf8))
        }

        func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
            var littleEndianValue = value.littleEndian
            withUnsafeBytes(of: &littleEndianValue) { rawBuffer in
                data.append(contentsOf: rawBuffer)
            }
        }

        appendASCII("RIFF")
        appendLittleEndian(UInt32(riffChunkSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLittleEndian(UInt32(16))
        appendLittleEndian(UInt16(1))
        appendLittleEndian(UInt16(channelCount))
        appendLittleEndian(UInt32(sampleRate))
        appendLittleEndian(UInt32(byteRate))
        appendLittleEndian(UInt16(blockAlign))
        appendLittleEndian(UInt16(16))
        appendASCII("data")
        appendLittleEndian(UInt32(pcmByteCount))

        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let scaled = Int16(clamped * Float(Int16.max))
            appendLittleEndian(scaled)
        }

        return data
    }
}
