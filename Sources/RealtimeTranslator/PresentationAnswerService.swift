import Foundation
import RealtimeTranslatorCore

#if canImport(FoundationModels)
import FoundationModels
#endif

enum PresentationAnswerError: LocalizedError {
    case noReferenceDocuments
    case noRelevantContext
    case unavailable(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .noReferenceDocuments:
            return "回答生成には論文PDFまたはスライドPDFの読み込みが必要です。"
        case .noRelevantContext:
            return "質問の聞き取りが曖昧か、読み込んだ資料から十分に関連する箇所を見つけられませんでした。"
        case .unavailable(let reason):
            return reason
        case .invalidResponse:
            return "回答生成サービスの応答を解釈できませんでした。"
        }
    }
}

actor PresentationAnswerService {
    private var preparedDocumentBriefs: [UUID: String] = [:]

    func engineSummary(isNetworkAvailable: Bool, apiKeyAvailable: Bool) -> String {
        if isNetworkAvailable, apiKeyAvailable {
            return "Online: Groq API"
        }

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            if model.isAvailable {
                return "Offline fallback: Apple Foundation Models"
            }
            return "Offline fallback unavailable: \(availabilityDescription(model.availability))"
        }
        #endif

        return "Offline fallback unavailable"
    }

    func generateAnswer(
        questionEnglish: String,
        questionJapanese: String,
        documents: [PresentationDocumentRecord],
        transcriptHistory: [TranscriptCard],
        conferenceOverviewNotes: String,
        currentPresentationAbstract: String,
        isNetworkAvailable: Bool,
        groqAPIKey: String,
        groqModel: String
    ) async throws -> PresentationAnswerDraft {
        guard !documents.isEmpty else {
            throw PresentationAnswerError.noReferenceDocuments
        }

        let normalizedQuestionEnglish = normalizedQuestion(questionEnglish)
        let normalizedQuestionJapanese = normalizedJapaneseQuestion(questionJapanese)
        let documentBriefs = makeDocumentBriefs(for: documents)
        let retrievedMatches = PresentationContextRetriever.topMatches(
            query: normalizedQuestionEnglish,
            documents: documents,
            limit: 6
        )
        let matches = answerContext(
            questionEnglish: normalizedQuestionEnglish,
            retrievedMatches: retrievedMatches,
            documents: documents
        )
        guard !matches.isEmpty else {
            throw PresentationAnswerError.noRelevantContext
        }

        let sourceReferences = uniqueSourceLabels(matches.map(\.chunk.sourceLabel))
        let prompt = buildPrompt(
            questionEnglish: normalizedQuestionEnglish,
            questionJapanese: normalizedQuestionJapanese,
            transcriptHistory: transcriptHistory,
            conferenceOverviewNotes: conferenceOverviewNotes,
            currentPresentationAbstract: currentPresentationAbstract,
            documentBriefs: documentBriefs,
            matches: matches
        )

        let parsedAnswer: ParsedAnswer
        let trimmedAPIKey = groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if isNetworkAvailable, !trimmedAPIKey.isEmpty {
            parsedAnswer = try await GroqAnswerClient(
                apiKey: trimmedAPIKey,
                model: groqModel
            ).generateAnswer(from: prompt)
        } else {
            parsedAnswer = try await generateOfflineAnswer(prompt: prompt, sourceReferences: sourceReferences)
        }

        return PresentationAnswerDraft(
            id: UUID().uuidString,
            createdAt: Date(),
            questionEnglish: parsedAnswer.normalizedQuestionEnglish.isEmpty ? normalizedQuestionEnglish : parsedAnswer.normalizedQuestionEnglish,
            questionJapanese: parsedAnswer.normalizedQuestionJapanese.isEmpty ? normalizedQuestionJapanese : parsedAnswer.normalizedQuestionJapanese,
            answerEnglish: parsedAnswer.english,
            answerJapanese: parsedAnswer.japanese,
            sourceReferences: parsedAnswer.sourceReferences.isEmpty ? sourceReferences : parsedAnswer.sourceReferences,
            backendLabel: parsedAnswer.backendLabel
        )
    }

    private func buildPrompt(
        questionEnglish: String,
        questionJapanese: String,
        transcriptHistory: [TranscriptCard],
        conferenceOverviewNotes: String,
        currentPresentationAbstract: String,
        documentBriefs: [String],
        matches: [PresentationRetrievalMatch]
    ) -> String {
        let history = transcriptHistory
            .prefix(6)
            .reversed()
            .map { card in
                "[\(card.createdAt.formatted(.dateTime.hour().minute()))] EN: \(card.englishText)\nJA: \(card.japaneseText)"
            }
            .joined(separator: "\n\n")

        let context = matches.enumerated().map { index, match in
            """
            [S\(index + 1)] \(match.chunk.sourceLabel)
            \(match.chunk.text)
            """
        }.joined(separator: "\n\n")

        let briefs = documentBriefs.enumerated().map { index, brief in
            """
            [D\(index + 1)]
            \(brief)
            """
        }.joined(separator: "\n\n")

        return """
        You are helping a conference presenter answer an audience question using only the supplied materials.
        The ASR question may be noisy. First rewrite it conservatively into the most likely real question. Do not switch to a different topic.
        Stay close to the supplied materials. If the exact wording of the question is noisy, answer the most likely intended question.
        If direct evidence is weak, give the closest answer supported by the paper summary and source context. Do not change to an unrelated topic.
        Use 2 or 3 very short sentences.
        Use simple, common words that a middle school student can understand.
        Do not use hard words when an easy word works.
        If a technical term from the paper is necessary, keep it, but explain it in easy words.
        Always return one short answer attempt that is relevant to the paper. Do not return an empty answer.
        Return exactly the following XML-like sections with no markdown fences:
        <normalized_question_english>...</normalized_question_english>
        <normalized_question_japanese>...</normalized_question_japanese>
        <english_answer>...</english_answer>
        <japanese_answer>...</japanese_answer>
        <source_refs>source 1 | source 2 | source 3</source_refs>

        Question in English:
        \(questionEnglish)

        Rough Japanese translation:
        \(questionJapanese.isEmpty ? "N/A" : questionJapanese)

        Conference overview:
        \(conferenceOverviewNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "None" : conferenceOverviewNotes)

        Current presentation abstract:
        \(currentPresentationAbstract.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "None" : currentPresentationAbstract)

        Prepared document briefs:
        \(briefs.isEmpty ? "None" : briefs)

        Recent transcript context:
        \(history.isEmpty ? "None" : history)

        Source context:
        \(context)
        """
    }

    private func generateOfflineAnswer(
        prompt: String,
        sourceReferences: [String]
    ) async throws -> ParsedAnswer {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.isAvailable else {
                throw PresentationAnswerError.unavailable(availabilityDescription(model.availability))
            }

            let session = LanguageModelSession(
                model: model,
                instructions: "Answer using only provided context. Return the requested XML-like sections exactly."
            )
            let response = try await session.respond(to: prompt)
            let parsed = try parseTaggedAnswer(response.content)
            return ParsedAnswer(
                normalizedQuestionEnglish: parsed.normalizedQuestionEnglish,
                normalizedQuestionJapanese: parsed.normalizedQuestionJapanese,
                english: parsed.english,
                japanese: parsed.japanese,
                sourceReferences: parsed.sourceReferences.isEmpty ? sourceReferences : parsed.sourceReferences,
                backendLabel: "Offline: Foundation Models"
            )
        }
        #endif

        throw PresentationAnswerError.unavailable("オンラインでGroqを使うには `GROQ_API_KEY` が必要です。")
    }

    private func uniqueSourceLabels(_ labels: [String]) -> [String] {
        var seen = Set<String>()
        return labels.filter { seen.insert($0).inserted }
    }

    private func makeDocumentBriefs(for documents: [PresentationDocumentRecord]) -> [String] {
        documents.prefix(3).map { document in
            if let cached = preparedDocumentBriefs[document.id] {
                return cached
            }

            let brief = buildDocumentBrief(for: document)
            preparedDocumentBriefs[document.id] = brief
            return brief
        }
    }

    private func buildDocumentBrief(for document: PresentationDocumentRecord) -> String {
        let highlightedChunks = prioritizedChunks(for: document)
        let excerpt = highlightedChunks
            .prefix(4)
            .map { truncated($0.text, maxCharacters: 260) }
            .joined(separator: "\n\n")

        return """
        Title: \(document.title)
        File: \(document.originalFilename)
        Key points prepared from the PDF:
        \(excerpt.isEmpty ? "No prepared notes available." : excerpt)
        """
    }

    private func prioritizedChunks(for document: PresentationDocumentRecord) -> [PresentationDocumentChunk] {
        let preferredMarkers = [
            "abstract", "introduction", "method", "methods", "result", "results",
            "conclusion", "discussion", "limitation", "future work"
        ]

        let scored = document.chunks.map { chunk -> (PresentationDocumentChunk, Int) in
            let lowered = chunk.text.lowercased()
            let markerScore = preferredMarkers.reduce(into: 0) { partialResult, marker in
                if lowered.contains(marker) {
                    partialResult += 3
                }
            }
            let pageScore = max(0, 4 - min(chunk.pageNumber, 4))
            return (chunk, markerScore + pageScore)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.1 == rhs.1 {
                    return lhs.0.pageNumber < rhs.0.pageNumber
                }
                return lhs.1 > rhs.1
            }
            .map(\.0)
    }

    private func hasUsableContext(_ matches: [PresentationRetrievalMatch]) -> Bool {
        guard let best = matches.first else {
            return false
        }
        return best.score >= 2.0
    }

    private func answerContext(
        questionEnglish: String,
        retrievedMatches: [PresentationRetrievalMatch],
        documents: [PresentationDocumentRecord]
    ) -> [PresentationRetrievalMatch] {
        if hasUsableContext(retrievedMatches) {
            return retrievedMatches
        }

        var combined: [PresentationRetrievalMatch] = retrievedMatches
        combined.append(contentsOf: fallbackMatches(questionEnglish: questionEnglish, documents: documents))

        var seen = Set<UUID>()
        return combined.filter { match in
            seen.insert(match.chunk.id).inserted
        }
    }

    private func fallbackMatches(
        questionEnglish: String,
        documents: [PresentationDocumentRecord],
        limit: Int = 6
    ) -> [PresentationRetrievalMatch] {
        let questionTokens = significantQuestionTokens(questionEnglish)

        let ranked = documents.flatMap { document in
            prioritizedChunks(for: document).prefix(4).enumerated().map { index, chunk in
                let lowered = chunk.text.lowercased()
                let tokenOverlap = questionTokens.filter { lowered.contains($0) }.count
                let score = Double(tokenOverlap) * 2.0 + Double(max(0, 4 - index))
                return PresentationRetrievalMatch(chunk: chunk, score: score)
            }
        }

        return ranked
            .sorted { lhs, rhs in
                if lhs.score == rhs.score {
                    return lhs.chunk.pageNumber < rhs.chunk.pageNumber
                }
                return lhs.score > rhs.score
            }
            .prefix(limit)
            .map { $0 }
    }

    private func normalizedQuestion(_ text: String) -> String {
        let lowered = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let fillers = [
            "thank you for the nice talk",
            "thank you for your presentation",
            "i have a question",
            "my question is",
            "can i ask",
            "could i ask",
            "can you explain",
            "could you explain",
            "would you explain",
            "can you tell us",
            "could you tell us",
            "please explain",
            "i want to ask",
        ]

        var normalized = lowered
        for filler in fillers {
            normalized = normalized.replacingOccurrences(
                of: filler,
                with: "",
                options: [.caseInsensitive]
            )
        }

        normalized = normalized
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))

        return normalized.isEmpty ? lowered : normalized
    }

    private func significantQuestionTokens(_ text: String) -> [String] {
        text
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 4 }
    }

    private func normalizedJapaneseQuestion(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "N/A" : trimmed
    }

    private func truncated(_ text: String, maxCharacters: Int) -> String {
        guard text.count > maxCharacters else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(text.prefix(maxCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

#if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func availabilityDescription(
        _ availability: SystemLanguageModel.Availability
    ) -> String {
        switch availability {
        case .available:
            return "Foundation Models available"
        case .unavailable(let reason):
            switch reason {
            case .appleIntelligenceNotEnabled:
                return "Apple Intelligenceが有効ではありません"
            case .deviceNotEligible:
                return "このMacはFoundation Modelsの対象外です"
            case .modelNotReady:
                return "Foundation Modelsの準備が完了していません"
            @unknown default:
                return "Foundation Modelsを利用できません"
            }
        }
    }
#endif
}

private struct ParsedAnswer {
    let normalizedQuestionEnglish: String
    let normalizedQuestionJapanese: String
    let english: String
    let japanese: String
    let sourceReferences: [String]
    let backendLabel: String
}

private func parseTaggedAnswer(_ text: String) throws -> ParsedAnswer {
    func extract(_ tag: String) -> String? {
        guard
            let startRange = text.range(of: "<\(tag)>"),
            let endRange = text.range(of: "</\(tag)>")
        else {
            return nil
        }

        let content = text[startRange.upperBound ..< endRange.lowerBound]
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    guard let english = extract("english_answer"),
          let japanese = extract("japanese_answer")
    else {
        throw PresentationAnswerError.invalidResponse
    }

    let normalizedQuestionEnglish = extract("normalized_question_english") ?? ""
    let normalizedQuestionJapanese = extract("normalized_question_japanese") ?? ""
    let sourceRefs = extract("source_refs")?
        .split(separator: "|")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty } ?? []

    return ParsedAnswer(
        normalizedQuestionEnglish: normalizedQuestionEnglish,
        normalizedQuestionJapanese: normalizedQuestionJapanese,
        english: AnswerSentenceFormatter.english(english),
        japanese: AnswerSentenceFormatter.japanese(japanese),
        sourceReferences: sourceRefs,
        backendLabel: ""
    )
}

private struct GroqAnswerClient {
    let apiKey: String
    let model: String

    func generateAnswer(from prompt: String) async throws -> ParsedAnswer {
        let content = try await GroqChatClient(
            apiKey: apiKey,
            model: model
        ).complete(
            systemPrompt: "You draft precise conference answers from provided source material. Keep the question on topic, use simple words, and obey the output format exactly.",
            userPrompt: prompt,
            temperature: 0
        )

        let tagged = try parseTaggedAnswer(content)
        return ParsedAnswer(
            normalizedQuestionEnglish: tagged.normalizedQuestionEnglish,
            normalizedQuestionJapanese: tagged.normalizedQuestionJapanese,
            english: tagged.english,
            japanese: tagged.japanese,
            sourceReferences: tagged.sourceReferences,
            backendLabel: "Online: Groq \(model)"
        )
    }
}

private enum AnswerSentenceFormatter {
    static func english(_ text: String) -> String {
        normalizedSentenceBlock(text, separators: CharacterSet(charactersIn: ".!?"), joiner: " ")
    }

    static func japanese(_ text: String) -> String {
        normalizedSentenceBlock(text, separators: CharacterSet(charactersIn: "。！？"), joiner: "")
    }

    private static func normalizedSentenceBlock(
        _ text: String,
        separators: CharacterSet,
        joiner: String
    ) -> String {
        let parts = text
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { character in
                character.unicodeScalars.contains { scalar in
                    separators.contains(scalar)
                }
            })
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        guard !parts.isEmpty else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let limited = Array(parts.prefix(3))
        let punctuation = joiner.isEmpty ? "。" : "."
        return limited
            .map { part in
                part.hasSuffix(punctuation) ? part : part + punctuation
            }
            .joined(separator: joiner)
    }
}
