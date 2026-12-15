import Foundation

/// Holds the list of installed apps and keeps it up to date.
@MainActor
final class AppLibrary: ObservableObject {
    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var isScanning = false

    private var sizeTask: Task<Void, Never>?

    /// How many app sizes are calculated at the same time.
    nonisolated private static let sizeConcurrency = 4

    func refresh() async {
        guard !isScanning else { return }
        isScanning = true
        sizeTask?.cancel()

        let found = await Task.detached(priority: .userInitiated) {
            AppScanner.scanInstalledApps()
        }.value

        apps = found
        isScanning = false
        startSizeCalculation(for: found.map { ($0.id, $0.url) })
    }

    /// Adds apps dropped onto the window. Returns their ids (existing ones included).
    /// Apps outside the usual folders (e.g. ~/Downloads) are added to the list.
    func addDropped(_ urls: [URL]) async -> [InstalledApp.ID] {
        var ids: [InstalledApp.ID] = []
        var added: [InstalledApp] = []
        for url in urls where url.pathExtension == "app" {
            let path = url.standardizedFileURL.path
            if let existing = apps.first(where: { $0.url.standardizedFileURL.path == path }) {
                ids.append(existing.id)
            } else if let app = await Task.detached(operation: { AppScanner.makeApp(at: url) }).value,
                      !AppScanner.isSelf(app) {
                apps.append(app)
                added.append(app)
                ids.append(app.id)
            }
        }
        if !added.isEmpty {
            apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let items = added.map { (id: $0.id, url: $0.url) }
            Task.detached(priority: .userInitiated) { [weak self] in
                for item in items {
                    let size = AppScanner.diskSize(of: item.url)
                    await self?.setSize(size, for: item.id)
                }
            }
        }
        return ids
    }

    /// Drops an app from the list after it was uninstalled.
    func remove(appID: InstalledApp.ID) {
        apps.removeAll { $0.id == appID }
    }

    func remove(appIDs: Set<InstalledApp.ID>) {
        apps.removeAll { appIDs.contains($0.id) }
    }

    var totalSize: Int64 {
        apps.compactMap(\.size).reduce(0, +)
    }

    private func startSizeCalculation(for items: [(id: String, url: URL)]) {
        sizeTask = Task.detached(priority: .utility) { [weak self] in
            await withTaskGroup(of: (String, Int64).self) { group in
                var iterator = items.makeIterator()

                func addNext() -> Bool {
                    guard let next = iterator.next() else { return false }
                    group.addTask { (next.id, AppScanner.diskSize(of: next.url)) }
                    return true
                }

                for _ in 0..<Self.sizeConcurrency { _ = addNext() }

                for await (id, size) in group {
                    if Task.isCancelled { group.cancelAll(); return }
                    await self?.setSize(size, for: id)
                    _ = addNext()
                }
            }
        }
    }

    private func setSize(_ size: Int64, for id: String) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        apps[index].size = size
    }
}
