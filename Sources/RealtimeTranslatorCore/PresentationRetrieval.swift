import Foundation

public struct PresentationDocumentChunk: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let documentID: UUID
    public let documentTitle: String
    public let pageNumber: Int
    public let sourceLabel: String
    public let text: String

    public init(
        id: UUID = UUID(),
        documentID: UUID,
        documentTitle: String,
        pageNumber: Int,
        sourceLabel: String,
        text: String
    ) {
        self.id = id
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.pageNumber = pageNumber
        self.sourceLabel = sourceLabel
        self.text = text
    }
}

public struct PresentationDocumentRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let originalFilename: String
    public let storedFilename: String
    public let importedAt: Date
    public let pageCount: Int
    public let characterCount: Int
    public let chunks: [PresentationDocumentChunk]

    public init(
        id: UUID,
        title: String,
        originalFilename: String,
        storedFilename: String,
        importedAt: Date,
        pageCount: Int,
        characterCount: Int,
        chunks: [PresentationDocumentChunk]
    ) {
        self.id = id
        self.title = title
        self.originalFilename = originalFilename
        self.storedFilename = storedFilename
        self.importedAt = importedAt
        self.pageCount = pageCount
        self.characterCount = characterCount
        self.chunks = chunks
    }
}

public struct PresentationRetrievalMatch: Identifiable, Hashable, Sendable {
    public let chunk: PresentationDocumentChunk
    public let score: Double

    public var id: UUID {
        chunk.id
    }

    public init(chunk: PresentationDocumentChunk, score: Double) {
        self.chunk = chunk
        self.score = score
    }
}

public enum PresentationDocumentChunker {
    public static func chunks(
        documentID: UUID,
        title: String,
        pageTexts: [String],
        targetLength: Int = 1_000,
        overlap: Int = 160
    ) -> [PresentationDocumentChunk] {
        var chunks: [PresentationDocumentChunk] = []

        for (index, rawPageText) in pageTexts.enumerated() {
            let cleaned = normalizedPageText(rawPageText)
            guard !cleaned.isEmpty else {
                continue
            }

            let pageNumber = index + 1
            let fragments = splitIntoFragments(cleaned, targetLength: targetLength, overlap: overlap)

            for fragment in fragments where !fragment.isEmpty {
                chunks.append(
                    PresentationDocumentChunk(
                        documentID: documentID,
                        documentTitle: title,
                        pageNumber: pageNumber,
                        sourceLabel: "\(title) p.\(pageNumber)",
                        text: fragment
                    )
                )
            }
        }

        return chunks
    }

    private static func normalizedPageText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitIntoFragments(
        _ text: String,
        targetLength: Int,
        overlap: Int
    ) -> [String] {
        let paragraphs = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !paragraphs.isEmpty else {
            return []
        }

        var fragments: [String] = []
        var current = ""

        func flushCurrent() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                current = ""
                return
            }
            fragments.append(trimmed)
            if overlap > 0 && trimmed.count > overlap {
                current = String(trimmed.suffix(overlap))
            } else {
                current = ""
            }
        }

        for paragraph in paragraphs {
            if paragraph.count > targetLength {
                if !current.isEmpty {
                    flushCurrent()
                }

                let largePieces = stride(from: 0, to: paragraph.count, by: max(1, targetLength - overlap)).map { offset in
                    let start = paragraph.index(paragraph.startIndex, offsetBy: offset)
                    let end = paragraph.index(start, offsetBy: min(targetLength, paragraph.distance(from: start, to: paragraph.endIndex)), limitedBy: paragraph.endIndex) ?? paragraph.endIndex
                    return String(paragraph[start ..< end])
                }

                fragments.append(contentsOf: largePieces.map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty })
                current = ""
                continue
            }

            let candidate = current.isEmpty ? paragraph : current + "\n" + paragraph
            if candidate.count <= targetLength {
                current = candidate
            } else {
                flushCurrent()
                current = paragraph
            }
        }

        if !current.isEmpty {
            flushCurrent()
        }

        return fragments
    }
}

public enum PresentationContextRetriever {
    public static func topMatches(
        query: String,
        documents: [PresentationDocumentRecord],
        limit: Int = 6
    ) -> [PresentationRetrievalMatch] {
        let normalizedQuery = query.lowercased()
        let queryTokens = significantTokens(in: normalizedQuery)
        guard !queryTokens.isEmpty else {
            return []
        }

        let matches = documents.flatMap { document in
            document.chunks.compactMap { chunk -> PresentationRetrievalMatch? in
                let score = relevanceScore(
                    query: normalizedQuery,
                    queryTokens: queryTokens,
                    chunk: chunk
                )
                guard score > 0 else {
                    return nil
                }
                return PresentationRetrievalMatch(chunk: chunk, score: score)
            }
        }

        return matches
            .sorted { lhs, rhs in
                if lhs.score == rhs.score {
                    return lhs.chunk.pageNumber < rhs.chunk.pageNumber
                }
                return lhs.score > rhs.score
            }
            .prefix(limit)
            .map { $0 }
    }

    private static func relevanceScore(
        query: String,
        queryTokens: Set<String>,
        chunk: PresentationDocumentChunk
    ) -> Double {
        let chunkText = chunk.text.lowercased()
        let chunkTokens = significantTokens(in: chunkText)
        let overlap = queryTokens.intersection(chunkTokens)
        guard !overlap.isEmpty else {
            return 0
        }

        var score = Double(overlap.count) * 3
        score += overlap.reduce(into: 0.0) { partialResult, token in
            if token.count >= 8 {
                partialResult += 1.4
            } else if token.count >= 5 {
                partialResult += 0.8
            } else {
                partialResult += 0.35
            }
        }

        if chunkText.contains(query) {
            score += 4
        }

        if chunk.documentTitle.lowercased().contains(query) {
            score += 1.5
        }

        let density = Double(overlap.count) / Double(max(queryTokens.count, 1))
        score += density * 2
        return score
    }

    private static func significantTokens(in text: String) -> Set<String> {
        Set(
            text
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map { $0.lowercased() }
                .filter { token in
                    token.count >= 3 && !stopWords.contains(token)
                }
        )
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "that", "with", "this", "from", "into", "about",
        "have", "will", "your", "they", "their", "there", "what", "when",
        "where", "which", "whose", "were", "been", "being", "them", "than",
        "then", "also", "just", "over", "such", "show", "more", "most",
        "some", "many", "much", "only", "very", "than", "ours", "ourselves",
        "does", "did", "done", "using", "used", "use", "into", "onto", "across",
    ]
}
