import Foundation

public enum ChunkTrigger: String, Codable, Equatable, Sendable {
    case silence
    case maxDuration
    case flush
}

public struct SpeechChunk: Equatable, Sendable {
    public let samples: [Float]
    public let duration: TimeInterval
    public let trigger: ChunkTrigger

    public init(samples: [Float], duration: TimeInterval, trigger: ChunkTrigger) {
        self.samples = samples
        self.duration = duration
        self.trigger = trigger
    }
}

public struct AudioSegmenterConfiguration: Equatable, Sendable {
    public var sampleRate: Int
    public var speechThreshold: Float
    public var silenceHoldSeconds: TimeInterval
    public var maxChunkSeconds: TimeInterval
    public var minChunkSeconds: TimeInterval
    public var preRollSeconds: TimeInterval
    public var continuationOverlapSeconds: TimeInterval

    public init(
        sampleRate: Int = 16_000,
        speechThreshold: Float = 0.015,
        silenceHoldSeconds: TimeInterval = 0.42,
        maxChunkSeconds: TimeInterval = 3.1,
        minChunkSeconds: TimeInterval = 0.35,
        preRollSeconds: TimeInterval = 0.16,
        continuationOverlapSeconds: TimeInterval = 0.18
    ) {
        self.sampleRate = sampleRate
        self.speechThreshold = speechThreshold
        self.silenceHoldSeconds = silenceHoldSeconds
        self.maxChunkSeconds = maxChunkSeconds
        self.minChunkSeconds = minChunkSeconds
        self.preRollSeconds = preRollSeconds
        self.continuationOverlapSeconds = continuationOverlapSeconds
    }
}

public struct LiveTranscriptionPreview: Equatable, Sendable {
    public let samples: [Float]
    public let duration: TimeInterval

    public init(samples: [Float], duration: TimeInterval) {
        self.samples = samples
        self.duration = duration
    }
}

public struct LiveTranscriptionPreviewConfiguration: Equatable, Sendable {
    public var sampleRate: Int
    public var speechThreshold: Float
    public var emitIntervalSeconds: TimeInterval
    public var silenceResetSeconds: TimeInterval
    public var minPreviewSeconds: TimeInterval
    public var preRollSeconds: TimeInterval
    public var maxBufferSeconds: TimeInterval

    public init(
        sampleRate: Int = 16_000,
        speechThreshold: Float = 0.015,
        emitIntervalSeconds: TimeInterval = 0.8,
        silenceResetSeconds: TimeInterval = 0.85,
        minPreviewSeconds: TimeInterval = 0.45,
        preRollSeconds: TimeInterval = 0.18,
        maxBufferSeconds: TimeInterval = 5.5
    ) {
        self.sampleRate = sampleRate
        self.speechThreshold = speechThreshold
        self.emitIntervalSeconds = emitIntervalSeconds
        self.silenceResetSeconds = silenceResetSeconds
        self.minPreviewSeconds = minPreviewSeconds
        self.preRollSeconds = preRollSeconds
        self.maxBufferSeconds = maxBufferSeconds
    }
}

public struct LiveTranscriptionPreviewAccumulator: Sendable {
    public var configuration: LiveTranscriptionPreviewConfiguration

    private var preRollBuffer: [Float] = []
    private var activeBuffer: [Float] = []
    private var silenceSampleCount = 0
    private var samplesSinceLastEmission = 0
    private var isSpeaking = false

    public init(configuration: LiveTranscriptionPreviewConfiguration = LiveTranscriptionPreviewConfiguration()) {
        self.configuration = configuration
    }

    public mutating func append(samples: [Float], rms: Float) -> LiveTranscriptionPreview? {
        guard !samples.isEmpty else {
            return nil
        }

        updatePreRoll(with: samples)
        let isSpeechFrame = rms >= configuration.speechThreshold

        if isSpeaking {
            activeBuffer.append(contentsOf: samples)
            trimActiveBufferIfNeeded()
            samplesSinceLastEmission += samples.count

            if isSpeechFrame {
                silenceSampleCount = 0
            } else {
                silenceSampleCount += samples.count
            }

            if silenceDuration >= configuration.silenceResetSeconds {
                reset()
                return nil
            }

            guard activeDuration >= configuration.minPreviewSeconds else {
                return nil
            }
            guard samplesSinceLastEmission >= emitIntervalSamples else {
                return nil
            }

            samplesSinceLastEmission = 0
            return LiveTranscriptionPreview(samples: activeBuffer, duration: activeDuration)
        }

        guard isSpeechFrame else {
            return nil
        }

        isSpeaking = true
        silenceSampleCount = 0
        activeBuffer = preRollBuffer + samples
        trimActiveBufferIfNeeded()
        samplesSinceLastEmission = activeBuffer.count

        guard activeDuration >= configuration.minPreviewSeconds else {
            return nil
        }
        guard samplesSinceLastEmission >= emitIntervalSamples else {
            return nil
        }

        samplesSinceLastEmission = 0
        return LiveTranscriptionPreview(samples: activeBuffer, duration: activeDuration)
    }

    public mutating func reset() {
        preRollBuffer.removeAll(keepingCapacity: true)
        activeBuffer.removeAll(keepingCapacity: true)
        silenceSampleCount = 0
        samplesSinceLastEmission = 0
        isSpeaking = false
    }

    private var activeDuration: TimeInterval {
        TimeInterval(activeBuffer.count) / TimeInterval(configuration.sampleRate)
    }

    private var silenceDuration: TimeInterval {
        TimeInterval(silenceSampleCount) / TimeInterval(configuration.sampleRate)
    }

    private var emitIntervalSamples: Int {
        max(1, Int(configuration.emitIntervalSeconds * TimeInterval(configuration.sampleRate)))
    }

    private var maxPreRollSamples: Int {
        max(0, Int(configuration.preRollSeconds * TimeInterval(configuration.sampleRate)))
    }

    private var maxActiveSamples: Int {
        max(1, Int(configuration.maxBufferSeconds * TimeInterval(configuration.sampleRate)))
    }

    private mutating func updatePreRoll(with samples: [Float]) {
        preRollBuffer.append(contentsOf: samples)
        let overflow = preRollBuffer.count - maxPreRollSamples
        if overflow > 0 {
            preRollBuffer.removeFirst(overflow)
        }
    }

    private mutating func trimActiveBufferIfNeeded() {
        let overflow = activeBuffer.count - maxActiveSamples
        if overflow > 0 {
            activeBuffer.removeFirst(overflow)
        }
    }
}

public struct AudioSegmentAccumulator: Sendable {
    public var configuration: AudioSegmenterConfiguration

    private var preRollBuffer: [Float] = []
    private var activeBuffer: [Float] = []
    private var silenceSampleCount = 0
    private var isSpeaking = false

    public init(configuration: AudioSegmenterConfiguration = AudioSegmenterConfiguration()) {
        self.configuration = configuration
    }

    public mutating func append(samples: [Float], rms: Float) -> SpeechChunk? {
        guard !samples.isEmpty else {
            return nil
        }

        updatePreRoll(with: samples)
        let isSpeechFrame = rms >= configuration.speechThreshold

        if isSpeaking {
            activeBuffer.append(contentsOf: samples)

            if isSpeechFrame {
                silenceSampleCount = 0
            } else {
                silenceSampleCount += samples.count
            }

            if activeDuration >= configuration.maxChunkSeconds {
                return finalize(trigger: .maxDuration, continuing: true, trimTrailingSilence: false)
            }

            if silenceDuration >= configuration.silenceHoldSeconds {
                return finalize(trigger: .silence, continuing: false, trimTrailingSilence: true)
            }

            return nil
        }

        guard isSpeechFrame else {
            return nil
        }

        isSpeaking = true
        silenceSampleCount = 0
        activeBuffer = preRollBuffer + samples
        return nil
    }

    public mutating func flush() -> SpeechChunk? {
        finalize(trigger: .flush, continuing: false, trimTrailingSilence: true)
    }

    private var activeDuration: TimeInterval {
        TimeInterval(activeBuffer.count) / TimeInterval(configuration.sampleRate)
    }

    private var silenceDuration: TimeInterval {
        TimeInterval(silenceSampleCount) / TimeInterval(configuration.sampleRate)
    }

    private var maxPreRollSamples: Int {
        max(0, Int(configuration.preRollSeconds * TimeInterval(configuration.sampleRate)))
    }

    private var overlapSamples: Int {
        max(0, Int(configuration.continuationOverlapSeconds * TimeInterval(configuration.sampleRate)))
    }

    private mutating func updatePreRoll(with samples: [Float]) {
        preRollBuffer.append(contentsOf: samples)
        let overflow = preRollBuffer.count - maxPreRollSamples
        if overflow > 0 {
            preRollBuffer.removeFirst(overflow)
        }
    }

    private mutating func finalize(
        trigger: ChunkTrigger,
        continuing: Bool,
        trimTrailingSilence: Bool
    ) -> SpeechChunk? {
        guard !activeBuffer.isEmpty else {
            resetState(continuing: false)
            return nil
        }

        var emittedSamples = activeBuffer
        if trimTrailingSilence, silenceSampleCount > 0 {
            emittedSamples = Array(emittedSamples.dropLast(min(silenceSampleCount, emittedSamples.count)))
        }

        let emittedDuration = TimeInterval(emittedSamples.count) / TimeInterval(configuration.sampleRate)

        if emittedDuration < configuration.minChunkSeconds {
            resetState(continuing: continuing)
            return nil
        }

        if continuing {
            let tail = Array(activeBuffer.suffix(min(overlapSamples, activeBuffer.count)))
            activeBuffer = tail
            preRollBuffer = tail
            isSpeaking = true
            silenceSampleCount = 0
        } else {
            resetState(continuing: false)
        }

        return SpeechChunk(samples: emittedSamples, duration: emittedDuration, trigger: trigger)
    }

    private mutating func resetState(continuing: Bool) {
        if continuing {
            let tail = Array(activeBuffer.suffix(min(overlapSamples, activeBuffer.count)))
            activeBuffer = tail
            preRollBuffer = tail
            isSpeaking = true
        } else {
            activeBuffer.removeAll(keepingCapacity: true)
            preRollBuffer.removeAll(keepingCapacity: true)
            isSpeaking = false
        }
        silenceSampleCount = 0
    }
}
