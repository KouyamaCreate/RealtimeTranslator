import XCTest
@testable import RealtimeTranslatorCore

final class PresentationRetrievalTests: XCTestCase {
    func testChunkerSplitsLongPageText() {
        let text = Array(repeating: "This slide explains the ParaSights assay and the image segmentation pipeline.", count: 30)
            .joined(separator: "\n")

        let chunks = PresentationDocumentChunker.chunks(
            documentID: UUID(),
            title: "Talk Slides",
            pageTexts: [text],
            targetLength: 180,
            overlap: 40
        )

        XCTAssertGreaterThan(chunks.count, 2)
        XCTAssertTrue(chunks.allSatisfy { $0.pageNumber == 1 })
        XCTAssertTrue(chunks.allSatisfy { $0.sourceLabel == "Talk Slides p.1" })
    }

    func testRetrieverPrefersRelevantChunk() {
        let targetDocumentID = UUID()
        let targetChunk = PresentationDocumentChunk(
            documentID: targetDocumentID,
            documentTitle: "Paper",
            pageNumber: 3,
            sourceLabel: "Paper p.3",
            text: "Our ParaSights method uses sparse supervision to improve segmentation robustness."
        )
        let distractorChunk = PresentationDocumentChunk(
            documentID: UUID(),
            documentTitle: "Supplement",
            pageNumber: 1,
            sourceLabel: "Supplement p.1",
            text: "The dataset contains microscopy videos and acquisition metadata."
        )
        let documents = [
            PresentationDocumentRecord(
                id: targetDocumentID,
                title: "Paper",
                originalFilename: "paper.pdf",
                storedFilename: "stored-paper.pdf",
                importedAt: .now,
                pageCount: 6,
                characterCount: 1000,
                chunks: [targetChunk]
            ),
            PresentationDocumentRecord(
                id: UUID(),
                title: "Supplement",
                originalFilename: "supplement.pdf",
                storedFilename: "stored-supplement.pdf",
                importedAt: .now,
                pageCount: 4,
                characterCount: 800,
                chunks: [distractorChunk]
            ),
        ]

        let matches = PresentationContextRetriever.topMatches(
            query: "How does ParaSights improve segmentation robustness?",
            documents: documents,
            limit: 2
        )

        XCTAssertEqual(matches.first?.chunk.sourceLabel, "Paper p.3")
    }
}
