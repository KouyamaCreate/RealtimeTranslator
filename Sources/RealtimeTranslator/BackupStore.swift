import Foundation

final class BackupStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "RealtimeTranslator.BackupStore")
    private let snapshotEncoder: JSONEncoder
    private let archiveEncoder: JSONEncoder
    private let decoder: JSONDecoder
    private let fileManager: FileManager
    private let rootDirectory: URL
    private let backupsDirectory: URL
    private let historyArchivesDirectoryURL: URL
    private let importedDocumentsDirectoryURL: URL
    private let latestSnapshotURL: URL
    private var lastArchiveDate = Date.distantPast

    init(fileManager: FileManager = .default, rootDirectory: URL? = nil) {
        self.fileManager = fileManager

        let resolvedRootDirectory: URL
        if let rootDirectory {
            resolvedRootDirectory = rootDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            resolvedRootDirectory = appSupport.appendingPathComponent("RealtimeTranslator", isDirectory: true)
        }

        self.rootDirectory = resolvedRootDirectory
        backupsDirectory = resolvedRootDirectory.appendingPathComponent("Backups", isDirectory: true)
        historyArchivesDirectoryURL = resolvedRootDirectory.appendingPathComponent("HistoryArchives", isDirectory: true)
        importedDocumentsDirectoryURL = resolvedRootDirectory.appendingPathComponent("ImportedPDFs", isDirectory: true)
        latestSnapshotURL = resolvedRootDirectory.appendingPathComponent("latest-snapshot.json")

        snapshotEncoder = JSONEncoder()
        snapshotEncoder.outputFormatting = [.sortedKeys]
        snapshotEncoder.dateEncodingStrategy = .iso8601

        archiveEncoder = JSONEncoder()
        archiveEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        archiveEncoder.dateEncodingStrategy = .iso8601

        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        try? fileManager.createDirectory(at: resolvedRootDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: historyArchivesDirectoryURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: importedDocumentsDirectoryURL, withIntermediateDirectories: true)
    }

    var importedDocumentsDirectory: URL {
        importedDocumentsDirectoryURL
    }

    var historyArchivesDirectory: URL {
        historyArchivesDirectoryURL
    }

    func loadLatest() -> AppSnapshot? {
        queue.sync {
            guard
                let data = try? Data(contentsOf: latestSnapshotURL),
                let snapshot = try? decoder.decode(AppSnapshot.self, from: data)
            else {
                return nil
            }
            return snapshot
        }
    }

    func save(snapshot: AppSnapshot, archival: Bool, completion: (@Sendable (Date) -> Void)? = nil) {
        queue.async {
            self.writeLatest(snapshot)
            if archival {
                self.writeArchiveIfNeeded(snapshot)
            }
            completion?(snapshot.savedAt)
        }
    }

    func removeImportedDocument(named storedFilename: String) {
        queue.async {
            let url = self.importedDocumentsDirectoryURL.appendingPathComponent(storedFilename)
            try? self.fileManager.removeItem(at: url)
        }
    }

    func saveHistoryArchive(
        _ archive: TranscriptHistoryArchive,
        to destinationURL: URL,
        completion: (@Sendable (Result<URL, Error>) -> Void)? = nil
    ) {
        queue.async {
            do {
                let targetURL: URL
                if destinationURL.pathExtension.isEmpty {
                    targetURL = destinationURL.appendingPathExtension("json")
                } else {
                    targetURL = destinationURL
                }

                try self.fileManager.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try self.archiveEncoder.encode(archive)
                try data.write(to: targetURL, options: .atomic)
                completion?(.success(targetURL))
            } catch {
                completion?(.failure(error))
            }
        }
    }

    private func writeLatest(_ snapshot: AppSnapshot) {
        guard let data = try? snapshotEncoder.encode(snapshot) else {
            return
        }
        try? data.write(to: latestSnapshotURL, options: .atomic)
    }

    private func writeArchiveIfNeeded(_ snapshot: AppSnapshot) {
        guard snapshot.savedAt.timeIntervalSince(lastArchiveDate) >= 300 else {
            return
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let archiveName = "snapshot-\(formatter.string(from: snapshot.savedAt).replacingOccurrences(of: ":", with: "-")).json"
        let archiveURL = backupsDirectory.appendingPathComponent(archiveName)

        guard let data = try? archiveEncoder.encode(snapshot) else {
            return
        }

        try? data.write(to: archiveURL, options: .atomic)
        lastArchiveDate = snapshot.savedAt
    }
}
