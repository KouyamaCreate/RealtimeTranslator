import Foundation
import RealtimeTranslatorCore

enum BackendLaunchConfiguration {
    case python(command: String)
    case standaloneBinary(executableURL: URL, displayName: String)

    var displayName: String {
        switch self {
        case let .python(command):
            return command
        case let .standaloneBinary(_, displayName):
            return displayName
        }
    }
}

enum BackendEventType: String, Decodable {
    case backendReady = "backend_ready"
    case status
    case preview
    case segment
    case translationReady = "translation_ready"
    case error
}

struct BackendMessage: Decodable {
    let type: BackendEventType
    let message: String?
    let text: String?
    let translation: String?
    let translationInstalled: Bool?
    let segmentID: String?
    let requestID: String?
    let trigger: String?
    let latencyMs: Double?

    enum CodingKeys: String, CodingKey {
        case type
        case message
        case text
        case translation
        case translationInstalled = "translation_installed"
        case segmentID = "segment_id"
        case requestID = "request_id"
        case trigger
        case latencyMs = "latency_ms"
    }
}

final class BackendClient: @unchecked Sendable {
    var onMessage: ((BackendMessage) -> Void)?

    private let decoder = JSONDecoder()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var isStopping = false

    func startIfNeeded(configuration: BackendLaunchConfiguration) {
        if let process, process.isRunning {
            return
        }

        isStopping = false
        stdoutBuffer.removeAll(keepingCapacity: true)
        stderrBuffer.removeAll(keepingCapacity: true)

        let process = Process()

        switch configuration {
        case let .python(command):
            guard let scriptURL = Bundle.module.url(
                forResource: "transcriber",
                withExtension: "py",
                subdirectory: "Backend"
            ) else {
                onMessage?(BackendMessage(
                    type: .error,
                    message: "Pythonバックエンドのスクリプトを見つけられませんでした。",
                    text: nil,
                    translation: nil,
                    translationInstalled: nil,
                    segmentID: nil,
                    requestID: nil,
                    trigger: nil,
                    latencyMs: nil
                ))
                return
            }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [command, "-u", scriptURL.path]
        case let .standaloneBinary(executableURL, _):
            process.executableURL = executableURL
            process.arguments = []
        }

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                return
            }
            self?.consumeOutputChunk(data)
        }

        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                return
            }
            self?.consumeStderrChunk(data)
        }

        process.terminationHandler = { [weak self] process in
            guard let self else {
                return
            }
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            self.stdinHandle = nil
            self.process = nil

            if self.isStopping || process.terminationStatus == 0 {
                return
            }

            self.onMessage?(BackendMessage(
                type: .error,
                message: "Pythonバックエンドが終了しました (code \(process.terminationStatus))。",
                text: nil,
                translation: nil,
                translationInstalled: nil,
                segmentID: nil,
                requestID: nil,
                trigger: nil,
                latencyMs: nil
            ))
        }

        do {
            try process.run()
            self.process = process
            self.stdinHandle = stdin.fileHandleForWriting
        } catch {
            onMessage?(BackendMessage(
                type: .error,
                message: "Pythonを起動できませんでした: \(error.localizedDescription)",
                text: nil,
                translation: nil,
                translationInstalled: nil,
                segmentID: nil,
                requestID: nil,
                trigger: nil,
                latencyMs: nil
            ))
        }
    }

    func restart(configuration: BackendLaunchConfiguration) {
        stop()
        startIfNeeded(configuration: configuration)
    }

    func stop() {
        isStopping = true
        send(["type": "shutdown"])
        process?.terminate()
        process = nil
        stdinHandle = nil
    }

    func warmup(model: String, sourceLanguage: String, translationEnabled: Bool) {
        send([
            "type": "warmup",
            "model": model,
            "source_language": sourceLanguage,
            "translation_enabled": translationEnabled,
        ])
    }

    func installTranslationModel(from source: String, to target: String) {
        send([
            "type": "install_translation_model",
            "from_language": source,
            "to_language": target,
        ])
    }

    func transcribe(
        audioBase64: String,
        sampleRate: Int,
        trigger: ChunkTrigger,
        model: String,
        sourceLanguage: String,
        translationEnabled: Bool
    ) {
        send([
            "type": "transcribe",
            "segment_id": UUID().uuidString,
            "audio_base64": audioBase64,
            "sample_rate": sampleRate,
            "trigger": trigger.rawValue,
            "model": model,
            "source_language": sourceLanguage,
            "translation_enabled": translationEnabled,
        ])
    }

    func transcribePreview(
        requestID: String,
        audioBase64: String,
        sampleRate: Int,
        model: String,
        sourceLanguage: String
    ) {
        send([
            "type": "transcribe_preview",
            "request_id": requestID,
            "audio_base64": audioBase64,
            "sample_rate": sampleRate,
            "model": model,
            "source_language": sourceLanguage,
        ])
    }

    private func send(_ object: [String: Any]) {
        guard let stdinHandle else {
            return
        }

        do {
            let data = try JSONSerialization.data(withJSONObject: object)
            stdinHandle.write(data)
            stdinHandle.write(Data([0x0A]))
        } catch {
            onMessage?(BackendMessage(
                type: .error,
                message: "バックエンドへの送信に失敗しました: \(error.localizedDescription)",
                text: nil,
                translation: nil,
                translationInstalled: nil,
                segmentID: nil,
                requestID: nil,
                trigger: nil,
                latencyMs: nil
            ))
        }
    }

    private func consumeOutputChunk(_ data: Data) {
        stdoutBuffer.append(data)
        drainLines(from: &stdoutBuffer).forEach { [weak self] lineData in
            guard let self else {
                return
            }
            guard let message = try? self.decoder.decode(BackendMessage.self, from: lineData) else {
                return
            }
            self.onMessage?(message)
        }
    }

    private func consumeStderrChunk(_ data: Data) {
        stderrBuffer.append(data)
        drainLines(from: &stderrBuffer).forEach { [weak self] lineData in
            guard let self, let text = String(data: lineData, encoding: .utf8) else {
                return
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return
            }
            self.onMessage?(BackendMessage(
                type: .status,
                message: trimmed,
                text: nil,
                translation: nil,
                translationInstalled: nil,
                segmentID: nil,
                requestID: nil,
                trigger: nil,
                latencyMs: nil
            ))
        }
    }

    private func drainLines(from buffer: inout Data) -> [Data] {
        let newline = Data([0x0A])
        var lines: [Data] = []

        while let range = buffer.range(of: newline) {
            let line = buffer.subdata(in: 0 ..< range.lowerBound)
            lines.append(line)
            buffer.removeSubrange(0 ..< range.upperBound)
        }

        return lines
    }
}

enum PCMEncoder {
    static func encode(_ samples: [Float]) -> String {
        var data = Data(capacity: samples.count * MemoryLayout<Int16>.size)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            var pcm = Int16(clamped * Float(Int16.max)).littleEndian
            withUnsafeBytes(of: &pcm) { rawBuffer in
                data.append(contentsOf: rawBuffer)
            }
        }
        return data.base64EncodedString()
    }
}
