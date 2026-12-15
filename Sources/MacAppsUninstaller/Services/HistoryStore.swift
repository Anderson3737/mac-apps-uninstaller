import Foundation

struct HistoryEntry: Codable, Identifiable, Hashable {
    let id: UUID
    let date: Date
    let appName: String
    let bundleID: String?
    let version: String?
    /// DeletionMode raw value.
    let mode: String
    let succeeded: Bool
    let removedPaths: [String]
    let failedPaths: [String]
    let skippedPaths: [String]
    let freedBytes: Int64

    var modeTitle: String { DeletionMode(rawValue: mode)?.title ?? mode }
}

/// Keeps a record of every uninstall in
/// ~/Library/Application Support/Mac Apps Uninstaller/history.json.
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var entries: [HistoryEntry] = []

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = support
                .appendingPathComponent("Mac Apps Uninstaller", isDirectory: true)
                .appendingPathComponent("history.json")
        }
        load()
    }

    func record(_ result: UninstallResult, app: InstalledApp) {
        // Cancelled before anything happened: nothing worth remembering.
        guard !(result.removed.isEmpty && result.failures.isEmpty) else { return }
        let entry = HistoryEntry(
            id: UUID(),
            date: Date(),
            appName: app.name,
            bundleID: app.bundleID,
            version: app.version,
            mode: result.mode.rawValue,
            succeeded: result.appRemoved,
            removedPaths: result.removed.map(\.path),
            failedPaths: result.failures.map(\.url.path),
            skippedPaths: result.skippedNeedsAdmin.map(\.path),
            freedBytes: result.freedBytes
        )
        entries.insert(entry, at: 0)
        save()
    }

    func delete(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = (try? decoder.decode([HistoryEntry].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Couldn't save uninstall history: \(error)")
        }
    }
}
