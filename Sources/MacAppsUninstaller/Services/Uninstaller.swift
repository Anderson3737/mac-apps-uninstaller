import AppKit

enum DeletionMode: String, CaseIterable, Identifiable, Sendable {
    case moveToTrash
    case deletePermanently

    var id: String { rawValue }
    var title: String {
        switch self {
        case .moveToTrash: "Move to Trash"
        case .deletePermanently: "Delete Permanently"
        }
    }
}

struct UninstallResult: Sendable, Identifiable {
    let id = UUID()

    struct Failure: Sendable, Identifiable {
        var id: String { url.path }
        let url: URL
        let reason: String
    }

    let appName: String
    let mode: DeletionMode
    /// False when the app itself couldn't be removed. Leftovers are then left untouched.
    let appRemoved: Bool
    let removed: [URL]
    let freedBytes: Int64
    /// Items skipped because the administrator password wasn't entered.
    let skippedNeedsAdmin: [URL]
    let failures: [Failure]
    /// macOS "App Management" privacy setting blocked removing the app.
    let blockedByAppManagement: Bool
    /// You cancelled the password dialog.
    let adminCancelled: Bool
}

/// Removes an app and the leftovers you selected.
enum Uninstaller {
    /// Whether the app bundle can be removed without the administrator password.
    /// Apps installed by an installer package or the App Store are often owned by root.
    static func canRemoveWithoutAdmin(_ app: InstalledApp) -> Bool {
        let fm = FileManager.default
        return fm.isWritableFile(atPath: app.url.deletingLastPathComponent().path)
            && fm.isWritableFile(atPath: app.url.path)
    }

    /// Order:
    /// 1. Stop your own launch agents.
    /// 2. Remove the app (as you, or as administrator if needed). If that fails, stop.
    /// 3. Everything needing the password, in one prompt (system launch items are stopped first).
    /// 4. Your own leftovers.
    static func uninstall(app: InstalledApp, leftovers: [LeftoverItem], mode: DeletionMode) async -> UninstallResult {
        let appNeedsAdmin = !canRemoveWithoutAdmin(app)
        let adminItems = leftovers.filter(\.requiresAdmin)
        let userItems = leftovers.filter { !$0.requiresAdmin }

        var removed: [URL] = []
        var freed: Int64 = 0
        var skipped: [URL] = []
        var failures: [UninstallResult.Failure] = []
        var adminCancelled = false

        func finish(appRemoved: Bool, blocked: Bool = false) -> UninstallResult {
            UninstallResult(
                appName: app.name, mode: mode, appRemoved: appRemoved, removed: removed, freedBytes: freed,
                skippedNeedsAdmin: skipped, failures: failures, blockedByAppManagement: blocked,
                adminCancelled: adminCancelled
            )
        }

        // 1. Your launch agents (no password needed).
        for item in userItems where item.category == .launchItems {
            _ = LeftoverFinder.runTool("/bin/launchctl", ["bootout", "gui/\(getuid())", item.url.path])
        }

        // 2a. The app, when you own it.
        if !appNeedsAdmin {
            do {
                try remove(app.url, mode: mode)
                removed.append(app.url)
                freed += app.size ?? 0
            } catch {
                failures.append(.init(url: app.url, reason: describe(error)))
                return finish(appRemoved: false, blocked: isPermissionError(error))
            }
        }

        // 2b + 3. Administrator part.
        if appNeedsAdmin || !adminItems.isEmpty {
            let request = PrivilegedRemover.Request(
                app: appNeedsAdmin ? app.url : nil,
                items: adminItems,
                mode: mode,
                trashDirectory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
                userID: getuid()
            )
            let outcome = await MainActor.run { PrivilegedRemover.run(request, appName: app.name) }

            switch outcome {
            case .cancelled:
                adminCancelled = true
                if appNeedsAdmin { return finish(appRemoved: false) }
                skipped = adminItems.map(\.url)

            case .failed(let message):
                if appNeedsAdmin {
                    failures.append(.init(url: app.url, reason: message))
                    return finish(appRemoved: false)
                }
                failures += adminItems.map { .init(url: $0.url, reason: message) }

            case .finished(let done, let failed):
                if appNeedsAdmin {
                    if let reason = failed[app.url.path] {
                        failures.append(.init(url: app.url, reason: reason))
                        return finish(appRemoved: false, blocked: reason.localizedCaseInsensitiveContains("not permitted"))
                    }
                    guard done.contains(app.url.path) else {
                        failures.append(.init(url: app.url, reason: "The administrator step didn't finish."))
                        return finish(appRemoved: false)
                    }
                    removed.append(app.url)
                    freed += app.size ?? 0
                }
                for item in adminItems {
                    if done.contains(item.url.path) {
                        removed.append(item.url)
                        freed += item.size ?? 0
                    } else {
                        failures.append(.init(url: item.url, reason: failed[item.url.path] ?? "Not attempted."))
                    }
                }
            }
        }

        // 4. Your leftovers.
        for item in userItems {
            guard FileManager.default.fileExists(atPath: item.url.path) || isSymlink(item.url) else { continue }
            do {
                try remove(item.url, mode: mode)
                removed.append(item.url)
                freed += item.size ?? 0
            } catch {
                failures.append(.init(url: item.url, reason: describe(error)))
            }
        }

        return finish(appRemoved: true)
    }

    // MARK: - Running apps

    /// Running processes that belong to the app (main app and helpers inside it).
    static func runningInstances(of app: InstalledApp) -> [NSRunningApplication] {
        let appPath = app.url.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.filter { running in
            if let bundleID = app.bundleID, running.bundleIdentifier == bundleID { return true }
            if let url = running.bundleURL?.standardizedFileURL.path,
               url == appPath || url.hasPrefix(appPath + "/") { return true }
            return false
        }
    }

    /// Asks the app to quit and waits for it. Returns true when nothing is left running.
    static func quit(_ app: InstalledApp, force: Bool, timeout: TimeInterval = 8) async -> Bool {
        let instances = runningInstances(of: app)
        let pids = instances.map(\.processIdentifier)
        for running in instances {
            _ = force ? running.forceTerminate() : running.terminate()
        }
        // Ask the kernel directly: NSWorkspace's list only refreshes on the main run loop.
        func anyAlive() -> Bool {
            pids.contains { pid in kill(pid, 0) == 0 || errno == EPERM }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !anyAlive() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return !anyAlive()
    }

    // MARK: - Helpers

    private static func remove(_ url: URL, mode: DeletionMode) throws {
        switch mode {
        case .moveToTrash:
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        case .deletePermanently:
            try FileManager.default.removeItem(at: url)
        }
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain,
           [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(ns.code) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain,
           [Int(EPERM), Int(EACCES)].contains(underlying.code) { return true }
        return false
    }

    private static func describe(_ error: Error) -> String {
        if isPermissionError(error) { return "macOS didn't allow it (permission denied)." }
        return (error as NSError).localizedDescription
    }
}
