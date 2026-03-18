import Foundation
import PDFKit
import RealtimeTranslatorCore

enum PresentationDocumentImportError: LocalizedError {
    case failedToOpenPDF(String)

    var errorDescription: String? {
        switch self {
        case .failedToOpenPDF(let name):
            return "\(name) をPDFとして読み込めませんでした。"
        }
    }
}

struct PresentationDocumentImporter {
    let backupStore: BackupStore
    let fileManager: FileManager = .default

    func importPDFs(from urls: [URL]) throws -> [PresentationDocumentRecord] {
        try fileManager.createDirectory(at: backupStore.importedDocumentsDirectory, withIntermediateDirectories: true)

        return try urls.map { url in
            guard let document = PDFDocument(url: url) else {
                throw PresentationDocumentImportError.failedToOpenPDF(url.lastPathComponent)
            }

            let id = UUID()
            let safeFilename = url.lastPathComponent.replacingOccurrences(of: "/", with: "-")
            let storedFilename = "\(id.uuidString)-\(safeFilename)"
            let destinationURL = backupStore.importedDocumentsDirectory.appendingPathComponent(storedFilename)

            if fileManager.fileExists(atPath: destinationURL.path) {
                try? fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: url, to: destinationURL)

            let pageTexts = (0 ..< document.pageCount).map { index in
                document.page(at: index)?.string ?? ""
            }
            let characterCount = pageTexts.reduce(0) { $0 + $1.count }
            let title = url.deletingPathExtension().lastPathComponent
            let chunks = PresentationDocumentChunker.chunks(
                documentID: id,
                title: title,
                pageTexts: pageTexts
            )

            return PresentationDocumentRecord(
                id: id,
                title: title,
                originalFilename: url.lastPathComponent,
                storedFilename: storedFilename,
                importedAt: Date(),
                pageCount: document.pageCount,
                characterCount: characterCount,
                chunks: chunks
            )
        }
    }
}
