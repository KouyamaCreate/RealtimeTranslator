import XCTest
@testable import RealtimeTranslatorCore

final class AudioSegmentationTests: XCTestCase {
    func testEmitsChunkAfterSilence() {
        var accumulator = AudioSegmentAccumulator(
            configuration: AudioSegmenterConfiguration(
                sampleRate: 16_000,
                speechThreshold: 0.01,
                silenceHoldSeconds: 0.2,
                maxChunkSeconds: 1.0,
                minChunkSeconds: 0.1,
                preRollSeconds: 0.05,
                continuationOverlapSeconds: 0.05
            )
        )

        for _ in 0 ..< 4 {
            XCTAssertNil(accumulator.append(samples: repeating(0.12, count: 1600), rms: 0.12))
        }

        var emission: SpeechChunk?
        for _ in 0 ..< 3 {
            emission = accumulator.append(samples: repeating(0, count: 1600), rms: 0.0001)
            if emission != nil {
                break
            }
        }

        XCTAssertEqual(emission?.trigger, .silence)
        XCTAssertNotNil(emission)
        XCTAssertGreaterThan(emission?.duration ?? 0, 0.3)
    }

    func testSplitsLongUtteranceByMaximumDuration() {
        var accumulator = AudioSegmentAccumulator(
            configuration: AudioSegmenterConfiguration(
                sampleRate: 16_000,
                speechThreshold: 0.01,
                silenceHoldSeconds: 0.5,
                maxChunkSeconds: 0.45,
                minChunkSeconds: 0.1,
                preRollSeconds: 0.05,
                continuationOverlapSeconds: 0.05
            )
        )

        var firstChunk: SpeechChunk?
        for _ in 0 ..< 8 {
            firstChunk = accumulator.append(samples: repeating(0.12, count: 1200), rms: 0.12)
            if firstChunk != nil {
                break
            }
        }

        XCTAssertEqual(firstChunk?.trigger, .maxDuration)
        XCTAssertGreaterThan(firstChunk?.duration ?? 0, 0.4)

        var secondChunk: SpeechChunk?
        for _ in 0 ..< 8 {
            secondChunk = accumulator.append(samples: repeating(0.12, count: 1200), rms: 0.12)
            if secondChunk != nil {
                break
            }
        }

        XCTAssertNotNil(secondChunk)
    }

    func testLivePreviewEmitsDuringOngoingSpeech() {
        var accumulator = LiveTranscriptionPreviewAccumulator(
            configuration: LiveTranscriptionPreviewConfiguration(
                sampleRate: 16_000,
                speechThreshold: 0.01,
                emitIntervalSeconds: 0.2,
                silenceResetSeconds: 0.4,
                minPreviewSeconds: 0.2,
                preRollSeconds: 0.05,
                maxBufferSeconds: 1.2
            )
        )

        var preview: LiveTranscriptionPreview?
        for _ in 0 ..< 4 {
            preview = accumulator.append(samples: repeating(0.12, count: 1600), rms: 0.12)
            if preview != nil {
                break
            }
        }

        XCTAssertNotNil(preview)
        XCTAssertGreaterThan(preview?.duration ?? 0, 0.19)
    }

    func testLivePreviewResetsAfterSilence() {
        var accumulator = LiveTranscriptionPreviewAccumulator(
            configuration: LiveTranscriptionPreviewConfiguration(
                sampleRate: 16_000,
                speechThreshold: 0.01,
                emitIntervalSeconds: 0.2,
                silenceResetSeconds: 0.2,
                minPreviewSeconds: 0.2,
                preRollSeconds: 0.05,
                maxBufferSeconds: 1.2
            )
        )

        for _ in 0 ..< 3 {
            _ = accumulator.append(samples: repeating(0.12, count: 1600), rms: 0.12)
        }

        for _ in 0 ..< 3 {
            _ = accumulator.append(samples: repeating(0, count: 1600), rms: 0.0001)
        }

        var preview: LiveTranscriptionPreview?
        for _ in 0 ..< 4 {
            preview = accumulator.append(samples: repeating(0.14, count: 1600), rms: 0.14)
            if preview != nil {
                break
            }
        }

        XCTAssertNotNil(preview)
        XCTAssertLessThan(preview?.duration ?? .greatestFiniteMagnitude, 0.7)
    }

    private func repeating(_ sample: Float, count: Int) -> [Float] {
        Array(repeating: sample, count: count)
    }
}
