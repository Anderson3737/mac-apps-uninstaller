import Foundation

/// Finds installed applications and reads their metadata.
enum AppScanner {
    /// Folders scanned for apps. Subfolders (e.g. /Applications/Utilities) are scanned too.
    static var searchDirectories: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    /// Maximum subfolder depth to look into (e.g. /Applications/Vendor/Suite/App.app).
    private static let maxDepth = 2

    /// True for this app itself (any copy of it), so it never offers to uninstall itself.
    static func isSelf(_ app: InstalledApp) -> Bool {
        if let ownID = Bundle.main.bundleIdentifier, app.bundleID == ownID { return true }
        return app.url.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path
    }

    static func scanInstalledApps() -> [InstalledApp] {
        var seen = Set<String>()
        var result: [InstalledApp] = []
        for dir in searchDirectories {
            collect(in: dir, depth: 0, into: &result, seen: &seen)
        }
        result.removeAll(where: isSelf)
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func collect(in dir: URL, depth: Int, into result: inout [InstalledApp], seen: inout Set<String>) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return }

        for item in items {
            if item.pathExtension == "app" {
                let resolved = item.resolvingSymlinksInPath().path
                guard seen.insert(resolved).inserted, let app = makeApp(at: item) else { continue }
                result.append(app)
            } else if depth < maxDepth {
                let values = try? item.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true, values?.isSymbolicLink != true {
                    collect(in: item, depth: depth + 1, into: &result, seen: &seen)
                }
            }
        }
    }

    static func makeApp(at url: URL) -> InstalledApp? {
        let fm = FileManager.default
        // Regular Mac apps keep Info.plist in Contents/. iPhone/iPad apps installed
        // on Apple silicon are wrapped and expose it through "WrappedBundle".
        let plistCandidates = [
            url.appendingPathComponent("Contents/Info.plist"),
            url.appendingPathComponent("WrappedBundle/Info.plist"),
        ]
        guard let plistURL = plistCandidates.first(where: { fm.fileExists(atPath: $0.path) }),
              let info = NSDictionary(contentsOf: plistURL) as? [String: Any]
        else { return nil }

        let bundleID = info["CFBundleIdentifier"] as? String
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String)
        let name = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")

        let isAppStore = fm.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
            || fm.fileExists(atPath: url.appendingPathComponent("Wrapper/iTunesMetadata.plist").path)

        let isProtected = isSystemProtected(url: url, bundleID: bundleID, isAppStore: isAppStore)

        let source: InstalledApp.Source = isProtected ? .system : (isAppStore ? .appStore : .downloaded)

        return InstalledApp(
            url: url, name: name, bundleID: bundleID,
            bundleName: info["CFBundleName"] as? String,
            executableName: info["CFBundleExecutable"] as? String,
            version: version,
            source: source, isProtected: isProtected, size: nil
        )
    }

    /// Apple's built-in apps (Safari, etc.) and anything flagged as restricted by SIP.
    private static func isSystemProtected(url: URL, bundleID: String?, isAppStore: Bool) -> Bool {
        let resolved = url.resolvingSymlinksInPath().path
        if resolved.hasPrefix("/System/") { return true }

        var st = stat()
        if lstat(url.path, &st) == 0, st.st_flags & UInt32(SF_RESTRICTED) != 0 { return true }

        // Apple apps that didn't come from the App Store ship with macOS.
        if let bundleID, bundleID.hasPrefix("com.apple."), !isAppStore { return true }
        return false
    }

    /// Total allocated size of a file or folder, in bytes.
    static func diskSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
