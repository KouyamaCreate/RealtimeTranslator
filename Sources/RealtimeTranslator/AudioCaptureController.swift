@preconcurrency import AVFoundation
import Foundation
import RealtimeTranslatorCore

enum AudioCaptureError: LocalizedError {
    case microphoneDenied
    case converterUnavailable

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "System Settings > Privacy & Security > Microphone で許可してください。"
        case .converterUnavailable:
            return "音声フォーマット変換を初期化できませんでした。"
        }
    }
}

final class AudioCaptureController: @unchecked Sendable {
    var onMicLevel: ((Double) -> Void)?
    var onChunk: ((SpeechChunk) -> Void)?
    var onLivePreview: ((LiveTranscriptionPreview) -> Void)?
    var onStatus: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!
    private let processingQueue = DispatchQueue(label: "RealtimeTranslator.AudioProcessing")
    private let liveSpeechRecognizerLock = NSLock()

    private var converter: AVAudioConverter?
    private var segmenter = AudioSegmentAccumulator()
    private var livePreviewAccumulator = LiveTranscriptionPreviewAccumulator()
    private var livePreviewConfiguration: LiveTranscriptionPreviewConfiguration?
    private var liveSpeechRecognizer: LiveSpeechRecognizer?
    private var isRunning = false
    private var inputGainFactor: Float = 1

    func updateSegmentationConfiguration(_ configuration: AudioSegmenterConfiguration) {
        processingQueue.async { [weak self] in
            self?.segmenter.configuration = configuration
        }
    }

    func updateInputGain(factor: Float) {
        processingQueue.async { [weak self] in
            self?.inputGainFactor = max(1, factor)
        }
    }

    func updateLivePreviewConfiguration(_ configuration: LiveTranscriptionPreviewConfiguration?) {
        processingQueue.async { [weak self] in
            guard let self else {
                return
            }
            guard self.livePreviewConfiguration != configuration else {
                return
            }
            self.livePreviewConfiguration = configuration
            if let configuration {
                self.livePreviewAccumulator.configuration = configuration
            }
            self.livePreviewAccumulator.reset()
        }
    }

    func setLiveSpeechRecognizer(_ recognizer: LiveSpeechRecognizer?) {
        liveSpeechRecognizerLock.lock()
        liveSpeechRecognizer = recognizer
        liveSpeechRecognizerLock.unlock()
    }

    func start() async throws {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else {
            throw AudioCaptureError.microphoneDenied
        }

        guard !isRunning else {
            return
        }

        let inputNode = engine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        guard converter != nil else {
            throw AudioCaptureError.converterUnavailable
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.handleIncomingBuffer(buffer)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
        onStatus?("Listening… マイク入力を監視中")
    }

    func stop() {
        guard isRunning else {
            return
        }

        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        isRunning = false
        onMicLevel?(0)

        processingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.livePreviewAccumulator.reset()
            if let chunk = self.segmenter.flush() {
                self.onChunk?(chunk)
            }
        }
    }

    private func handleIncomingBuffer(_ buffer: AVAudioPCMBuffer) {
        liveSpeechRecognizerLock.lock()
        let liveSpeechRecognizer = liveSpeechRecognizer
        liveSpeechRecognizerLock.unlock()
        liveSpeechRecognizer?.append(buffer: buffer)

        guard let converter else {
            return
        }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outputFrameCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let convertedBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outputFrameCapacity
        ) else {
            return
        }

        let inputState = ConverterInputState()
        var error: NSError?
        let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
            if inputState.hasProvidedInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            inputState.hasProvidedInput = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard error == nil, status != .error else {
            onStatus?("音声変換に失敗しました")
            return
        }

        guard
            let channelData = convertedBuffer.floatChannelData?.pointee,
            convertedBuffer.frameLength > 0
        else {
            return
        }

        let frameCount = Int(convertedBuffer.frameLength)
        let samples = Array(UnsafeBufferPointer(start: channelData, count: frameCount))

        processingQueue.async { [weak self] in
            self?.consume(samples: samples)
        }
    }

    private func consume(samples: [Float]) {
        guard !samples.isEmpty else {
            return
        }

        let boostedSamples = samples.map { sample in
            max(-1, min(1, sample * inputGainFactor))
        }

        let rms = sqrt(boostedSamples.reduce(into: 0) { partialResult, sample in
            partialResult += sample * sample
        } / Float(max(boostedSamples.count, 1)))

        onMicLevel?(Double(rms))

        if livePreviewConfiguration != nil,
           let preview = livePreviewAccumulator.append(samples: boostedSamples, rms: rms) {
            onLivePreview?(preview)
        }

        if let chunk = segmenter.append(samples: boostedSamples, rms: rms) {
            onChunk?(chunk)
        }
    }
}

private final class ConverterInputState: @unchecked Sendable {
    var hasProvidedInput = false
}
