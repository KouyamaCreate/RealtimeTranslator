import Foundation

enum ContextualRefinementError: LocalizedError {
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Groq補正の応答を解釈できませんでした。"
        }
    }
}

struct ContextualRefinementResult {
    let english: String
    let japanese: String
}

actor ContextualTranscriptRefinementService {
    func refineSegment(
        rawEnglishText: String,
        fallbackJapanese: String,
        recentCards: [TranscriptCard],
        conferenceOverviewNotes: String,
        currentPresentationAbstract: String,
        groqAPIKey: String,
        model: String
    ) async throws -> ContextualRefinementResult {
        let history = recentCards
            .prefix(4)
            .reversed()
            .map { card in
                let japanese = card.japaneseText.isEmpty ? "N/A" : truncated(card.japaneseText, maxCharacters: 220)
                return "EN: \(truncated(card.englishText, maxCharacters: 220))\nJA: \(japanese)"
            }
            .joined(separator: "\n\n")

        let userPrompt = """
        Improve the current Whisper transcript and translate it into natural Japanese for a live conference subtitle.
        Use recent context and the conference notes to correct likely ASR mistakes in technical terms, acronyms, speaker intent, and question phrasing.
        Preserve meaning conservatively. If you are uncertain about a term, keep the closest plausible English wording instead of inventing new content.
        Keep the Japanese concise enough for subtitle display.
        Return exactly:
        <corrected_english>...</corrected_english>
        <japanese_translation>...</japanese_translation>

        Current raw English transcript:
        \(truncated(rawEnglishText, maxCharacters: 900))

        Rough offline Japanese draft (may be inaccurate):
        \(fallbackJapanese.isEmpty ? "N/A" : truncated(fallbackJapanese, maxCharacters: 900))

        Conference overview, session theme, glossary, field-specific terminology, speaker names:
        \(normalizedContext(conferenceOverviewNotes, maxCharacters: 2400))

        Current presentation abstract or talk summary:
        \(normalizedContext(currentPresentationAbstract, maxCharacters: 2200))

        Recent transcript context:
        \(history.isEmpty ? "None" : truncated(history, maxCharacters: 1800))
        """

        let content = try await GroqChatClient(
            apiKey: groqAPIKey,
            model: model
        ).complete(
            systemPrompt: "You are a precise conference interpreter and ASR post-editor. Fix likely transcript errors using only supplied context, then produce concise Japanese subtitles.",
            userPrompt: userPrompt,
            temperature: 0
        )

        guard
            let correctedEnglish = extractTag("corrected_english", from: content),
            let japanese = extractTag("japanese_translation", from: content) ?? fallbackContent(from: content)
        else {
            throw ContextualRefinementError.invalidResponse
        }
        return ContextualRefinementResult(english: correctedEnglish, japanese: japanese)
    }

    private func extractTag(_ tag: String, from text: String) -> String? {
        guard
            let startRange = text.range(of: "<\(tag)>"),
            let endRange = text.range(of: "</\(tag)>")
        else {
            return nil
        }

        let content = text[startRange.upperBound ..< endRange.lowerBound]
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func fallbackContent(from text: String) -> String? {
        let trimmed = text
            .replacingOccurrences(of: "<japanese_translation>", with: "")
            .replacingOccurrences(of: "</japanese_translation>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func normalizedContext(_ text: String, maxCharacters: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "None" : truncated(trimmed, maxCharacters: maxCharacters)
    }

    private func truncated(_ text: String, maxCharacters: Int) -> String {
        guard text.count > maxCharacters else {
            return text
        }
        return String(text.prefix(maxCharacters)) + "\n...[truncated]"
    }
}
