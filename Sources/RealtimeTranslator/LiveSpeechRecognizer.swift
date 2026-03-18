import AVFoundation
import Foundation
@preconcurrency import Speech

enum LiveSpeechRecognizerError: LocalizedError {
    case missingUsageDescription
    case unauthorized
    case recognizerUnavailable
    case recognitionUnavailable
    case onDeviceRecognitionUnavailable

    var errorDescription: String? {
        switch self {
        case .missingUsageDescription:
            return "Speech認識の利用説明が見つかりませんでした。"
        case .unauthorized:
            return "Speech Recognition の許可がありません。"
        case .recognizerUnavailable:
            return "英語のSpeech recognizerを初期化できませんでした。"
        case .recognitionUnavailable:
            return "Speech recognizer が現在利用できません。"
        case .onDeviceRecognitionUnavailable:
            return "オンデバイスSpeech認識が利用できません。"
        }
    }
}

final class LiveSpeechRecognizer: NSObject, @unchecked Sendable {
    var onPartialText: ((String) -> Void)?
    var onFinalText: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    private let stateQueue = DispatchQueue(label: "RealtimeTranslator.LiveSpeechRecognizer")

    private var recognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isRunning = false
    private var requiresOnDeviceRecognition = true
    private var currentLocale = Locale(identifier: "en-US")

    func start(locale: Locale, requiresOnDeviceRecognition: Bool = true) async throws {
        let authorizationStatus = try await Self.requestAuthorizationIfNeeded()
        guard authorizationStatus == .authorized else {
            throw LiveSpeechRecognizerError.unauthorized
        }

        try stateQueue.sync {
            try startLocked(locale: locale, requiresOnDeviceRecognition: requiresOnDeviceRecognition)
        }
    }

    func stop() {
        let requestAndTask = stateQueue.sync { () -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?) in
            isRunning = false
            let currentRequest = recognitionRequest
            let currentTask = recognitionTask
            recognitionRequest = nil
            recognitionTask = nil
            recognizer = nil
            return (currentRequest, currentTask)
        }

        requestAndTask.0?.endAudio()
        requestAndTask.1?.finish()
    }

    func append(buffer: AVAudioPCMBuffer) {
        stateQueue.sync {
            guard isRunning else {
                return
            }
            recognitionRequest?.append(buffer)
        }
    }

    private func startLocked(
        locale: Locale,
        requiresOnDeviceRecognition: Bool
    ) throws {
        stopLocked()

        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw LiveSpeechRecognizerError.recognizerUnavailable
        }

        if requiresOnDeviceRecognition, !recognizer.supportsOnDeviceRecognition {
            throw LiveSpeechRecognizerError.onDeviceRecognitionUnavailable
        }

        guard recognizer.isAvailable || recognizer.supportsOnDeviceRecognition else {
            throw LiveSpeechRecognizerError.recognitionUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = requiresOnDeviceRecognition
        if #available(macOS 13.0, *) {
            request.addsPunctuation = false
        }

        let task = recognizer.recognitionTask(with: request, delegate: self)

        self.recognizer = recognizer
        self.recognitionRequest = request
        self.recognitionTask = task
        self.isRunning = true
        self.requiresOnDeviceRecognition = requiresOnDeviceRecognition
        self.currentLocale = locale

        onStatus?("Apple Speech の逐次文字起こしを開始しました")
    }

    private func stopLocked() {
        let currentRequest = recognitionRequest
        let currentTask = recognitionTask
        recognitionRequest = nil
        recognitionTask = nil
        recognizer = nil
        isRunning = false

        currentRequest?.endAudio()
        currentTask?.cancel()
    }

    private static func requestAuthorizationIfNeeded() async throws -> SFSpeechRecognizerAuthorizationStatus {
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            throw LiveSpeechRecognizerError.missingUsageDescription
        }

        let currentStatus = SFSpeechRecognizer.authorizationStatus()
        if currentStatus != .notDetermined {
            return currentStatus
        }

        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}

extension LiveSpeechRecognizer: SFSpeechRecognitionTaskDelegate {
    func speechRecognitionTask(
        _ task: SFSpeechRecognitionTask,
        didHypothesizeTranscription transcription: SFTranscription
    ) {
        let text = transcription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return
        }
        onPartialText?(text)
    }

    func speechRecognitionTask(
        _ task: SFSpeechRecognitionTask,
        didFinishRecognition recognitionResult: SFSpeechRecognitionResult
    ) {
        let text = recognitionResult.bestTranscription.formattedString
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return
        }
        onFinalText?(text)
    }

    func speechRecognitionTask(
        _ task: SFSpeechRecognitionTask,
        didFinishSuccessfully successfully: Bool
    ) {
        let finishedTaskIdentifier = ObjectIdentifier(task)
        stateQueue.async { [weak self] in
            guard let self,
                  let currentTask = self.recognitionTask,
                  ObjectIdentifier(currentTask) == finishedTaskIdentifier else {
                return
            }
            self.recognitionTask = nil
            self.recognitionRequest = nil
            self.recognizer = nil
            self.isRunning = false
            if !successfully, let error = task.error {
                self.onStatus?("Apple Speech 文字起こしが終了しました: \(error.localizedDescription)")
            }
        }
    }
}
