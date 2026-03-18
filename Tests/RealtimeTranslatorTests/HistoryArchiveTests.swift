import Foundation
import XCTest
@testable import RealtimeTranslator

final class HistoryArchiveTests: XCTestCase {
    func testSaveHistoryArchiveWritesNamedJSONFile() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = BackupStore(fileManager: .default, rootDirectory: tempRoot)
        let destinationURL = store.historyArchivesDirectory.appendingPathComponent("conference-session")
        let archive = TranscriptHistoryArchive(
            id: UUID().uuidString,
            name: "conference-session",
            archivedAt: .now,
            appMode: .audience,
            selectedModel: "small.en",
            sourceLanguage: "en",
            conferenceOverviewNotes: "session notes",
            currentPresentationAbstract: "talk abstract",
            presentationDocumentFilenames: ["slides.pdf"],
            transcripts: [
                TranscriptCard(
                    id: "segment-1",
                    englishText: "Thank you for the question.",
                    japaneseText: "質問ありがとうございます。",
                    createdAt: .now,
                    trigger: .silence,
                    latencyMs: 320
                ),
            ],
            answers: [
                PresentationAnswerDraft(
                    id: "answer-1",
                    createdAt: .now,
                    questionEnglish: "Can you explain the method?",
                    questionJapanese: "手法を説明できますか。",
                    answerEnglish: "The method uses sparse supervision.",
                    answerJapanese: "手法は疎な教師あり学習を使います。",
                    sourceReferences: ["slides.pdf p.3"],
                    backendLabel: "Groq"
                ),
            ]
        )

        let completion = expectation(description: "archive save")
        let resultBox = ArchiveSaveResultBox()

        store.saveHistoryArchive(archive, to: destinationURL) { result in
            switch result {
            case let .success(url):
                resultBox.savedURL = url
            case let .failure(error):
                resultBox.saveError = error
            }
            completion.fulfill()
        }

        wait(for: [completion], timeout: 2.0)
        XCTAssertNil(resultBox.saveError)
        XCTAssertEqual(resultBox.savedURL?.pathExtension, "json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: resultBox.savedURL?.path ?? ""))

        let data = try? Data(contentsOf: resultBox.savedURL ?? destinationURL.appendingPathExtension("json"))
        let decoded = try? JSONDecoder.iso8601.decode(TranscriptHistoryArchive.self, from: data ?? Data())
        XCTAssertEqual(decoded?.name, "conference-session")
        XCTAssertEqual(decoded?.transcripts.count, 1)
        XCTAssertEqual(decoded?.answers.count, 1)
    }
}

private final class ArchiveSaveResultBox: @unchecked Sendable {
    var savedURL: URL?
    var saveError: Error?
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
