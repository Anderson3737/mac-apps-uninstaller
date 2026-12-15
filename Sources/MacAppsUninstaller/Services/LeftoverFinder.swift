import Foundation

/// Finds the files an app leaves outside its bundle (preferences, caches, containers…).
/// It only reads the disk; nothing is deleted here.
enum LeftoverFinder {
    /// One folder to look in, and what its matches are.
    private struct Location {
        let directory: URL
        let category: LeftoverCategory
        /// Also look one level down inside a vendor folder (e.g. Application Support/Google/Chrome).
        var vendorFolders = false
        /// Read each .plist and match it when it launches something inside the app.
        var launchPlists = false
    }

    static func find(for app: InstalledApp, otherApps: [InstalledApp], hasFullDiskAccess: Bool) -> [LeftoverItem] {
        guard !app.isProtected else { return [] }

        let matcher = Matcher(app: app, otherApps: otherApps)
        var found: [String: (url: URL, category: LeftoverCategory, strength: Matcher.Strength)] = [:]

        func add(_ url: URL, _ category: LeftoverCategory, _ strength: Matcher.Strength) {
            let path = url.standardizedFileURL.path
            guard path != app.url.standardizedFileURL.path else { return }
            if let existing = found[path], existing.strength >= strength { return }
            found[path] = (url, category, strength)
        }

        for location in locations {
            for item in contents(of: location.directory) {
                let name = item.lastPathComponent
                if let strength = matcher.match(name) {
                    add(item, location.category, strength)
                } else if location.vendorFolders, matcher.isVendorFolder(name), isDirectory(item) {
                    for child in contents(of: item) {
                        if let strength = matcher.matchInsideVendorFolder(child.lastPathComponent) {
                            add(child, location.category, strength)
                        }
                    }
                } else if location.launchPlists, item.pathExtension == "plist", matcher.launchPlistBelongsToApp(item) {
                    add(item, location.category, .strong)
                }
            }
        }

        // Crash reports are named "<App>-<date>.ips" / "<App>_<date>.crash".
        let reports = home.appendingPathComponent("Library/Logs/DiagnosticReports")
        for item in contents(of: reports) where matcher.isCrashReport(item.lastPathComponent) {
            add(item, .logs, .strong)
        }

        // Installer packages: their receipts, and files they put outside the app.
        for found in packageLeftovers(for: app, matcher: matcher) {
            add(found.url, found.category, found.strength)
        }

        // Hidden folders in your home folder, like ~/.docker. Often shared with
        // command-line tools, so they are only ever possible matches.
        for item in contents(of: home) where item.lastPathComponent.hasPrefix(".") {
            if matcher.matchesHomeDotfile(item.lastPathComponent) {
                add(item, .homeFolder, .possible)
            }
        }

        let fm = FileManager.default
        return found.values
            .map { url, category, strength in
                let measurable = hasFullDiskAccess || !isInsideOtherAppsContainers(url)
                return LeftoverItem(
                    url: url,
                    category: category,
                    size: measurable ? size(of: url) : nil,
                    requiresAdmin: !fm.isWritableFile(atPath: url.deletingLastPathComponent().path),
                    isPossibleMatch: strength == .possible
                )
            }
            .sorted {
                if $0.category != $1.category { return $0.category.sortIndex < $1.category.sortIndex }
                return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
            }
    }

    // MARK: - Where to look

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private static var locations: [Location] {
        let lib = home.appendingPathComponent("Library")
        let sys = URL(fileURLWithPath: "/Library")
        var list: [Location] = [
            Location(directory: lib.appendingPathComponent("Application Support"), category: .applicationSupport, vendorFolders: true),
            Location(directory: lib.appendingPathComponent("Caches"), category: .caches, vendorFolders: true),
            Location(directory: lib.appendingPathComponent("Preferences"), category: .preferences),
            Location(directory: lib.appendingPathComponent("Preferences/ByHost"), category: .preferences),
            Location(directory: lib.appendingPathComponent("Containers"), category: .containers),
            Location(directory: lib.appendingPathComponent("Group Containers"), category: .groupContainers),
            Location(directory: lib.appendingPathComponent("Saved Application State"), category: .savedState),
            Location(directory: lib.appendingPathComponent("HTTPStorages"), category: .webData),
            Location(directory: lib.appendingPathComponent("WebKit"), category: .webData),
            Location(directory: lib.appendingPathComponent("Cookies"), category: .webData),
            Location(directory: lib.appendingPathComponent("Logs"), category: .logs, vendorFolders: true),
            Location(directory: lib.appendingPathComponent("LaunchAgents"), category: .launchItems, launchPlists: true),
            Location(directory: lib.appendingPathComponent("Application Scripts"), category: .applicationScripts),

            Location(directory: sys.appendingPathComponent("Application Support"), category: .applicationSupport, vendorFolders: true),
            Location(directory: sys.appendingPathComponent("Caches"), category: .caches),
            Location(directory: sys.appendingPathComponent("Preferences"), category: .preferences),
            Location(directory: sys.appendingPathComponent("Logs"), category: .logs),
            Location(directory: sys.appendingPathComponent("LaunchAgents"), category: .launchItems, launchPlists: true),
            Location(directory: sys.appendingPathComponent("LaunchDaemons"), category: .launchItems, launchPlists: true),
            Location(directory: sys.appendingPathComponent("PrivilegedHelperTools"), category: .privilegedHelpers),

        ]
        // Per-user temporary and cache folders under /private/var/folders.
        for name in [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR] {
            if let path = systemPath(name) {
                list.append(Location(directory: URL(fileURLWithPath: path), category: .temporaryFiles))
            }
        }
        return list
    }

    private static func systemPath(_ name: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(name, &buffer, buffer.count) > 0 else { return nil }
        return String(cString: buffer)
    }

    // MARK: - Installer packages

    private static let receiptsDirectory = URL(fileURLWithPath: "/private/var/db/receipts")

    /// Never offered for removal even if a package lists them.
    private static let protectedPrefixes = [
        "/System/", "/usr/bin/", "/usr/sbin/", "/usr/lib/", "/usr/libexec/", "/bin/", "/sbin/",
        "/private/var/db/", "/Library/Apple/", "/Library/Frameworks/", "/Library/Extensions/",
    ]

    private static let maxPackageFilesPerReceipt = 100

    /// Receipts live in /private/var/db/receipts as "<package id>.plist" + ".bom".
    /// - The package that installed this exact app → its receipt is a strong match.
    /// - A package whose id looks like the app's → possible match.
    /// Files those packages put outside the app (e.g. /usr/local/bin tools) are possible matches.
    private static func packageLeftovers(for app: InstalledApp, matcher: Matcher)
        -> [(url: URL, category: LeftoverCategory, strength: Matcher.Strength)]
    {
        let appPath = app.url.standardizedFileURL.path
        let packageIDs = contents(of: receiptsDirectory)
            .filter { $0.pathExtension == "plist" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { !$0.hasPrefix("com.apple.") }

        var results: [(URL, LeftoverCategory, Matcher.Strength)] = []
        let fm = FileManager.default

        for id in packageIDs {
            let files = packageFiles(id)
            let installedThisApp = files.contains { $0 == appPath || $0.hasPrefix(appPath + "/") }
            let strength: Matcher.Strength
            if installedThisApp {
                strength = .strong
            } else if let byName = matcher.match(id) {
                strength = byName
            } else {
                continue
            }

            for ext in ["plist", "bom"] {
                let receipt = receiptsDirectory.appendingPathComponent("\(id).\(ext)")
                if fm.fileExists(atPath: receipt.path) { results.append((receipt, .receipts, strength)) }
            }

            var outside = 0
            for path in files where outside < maxPackageFilesPerReceipt {
                guard path != appPath, !path.hasPrefix(appPath + "/"),
                      !protectedPrefixes.contains(where: { path.hasPrefix($0) })
                else { continue }
                var isDir: ObjCBool = false
                // Only files: folders like /Library or /usr/local/bin are shared with everything else.
                guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
                results.append((URL(fileURLWithPath: path), .packageFiles, .possible))
                outside += 1
            }
        }
        return results
    }

    /// Absolute paths of everything a package installed (`pkgutil --files`).
    private static func packageFiles(_ id: String) -> [String] {
        let info = runTool("/usr/sbin/pkgutil", ["--pkg-info", id])
        let location = info.split(separator: "\n")
            .first { $0.hasPrefix("location: ") }
            .map { String($0.dropFirst("location: ".count)) } ?? ""
        let volume = info.split(separator: "\n")
            .first { $0.hasPrefix("volume: ") }
            .map { String($0.dropFirst("volume: ".count)) } ?? "/"
        guard volume == "/" else { return [] }

        let base = "/" + location.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return runTool("/usr/sbin/pkgutil", ["--files", id])
            .split(separator: "\n")
            .map { line in
                let joined = (base == "/" ? "" : base) + "/" + line
                return (joined as NSString).standardizingPath
            }
    }

    static func runTool(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - File helpers

    private static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    /// Reading inside another app's container without Full Disk Access makes macOS
    /// show a permission prompt, so those sizes are skipped until access is granted.
    private static func isInsideOtherAppsContainers(_ url: URL) -> Bool {
        let lib = home.appendingPathComponent("Library").path
        return url.path.hasPrefix(lib + "/Containers/") || url.path.hasPrefix(lib + "/Group Containers/")
    }

    /// `nil` when macOS doesn't let us look inside (privacy-protected folders).
    static func size(of url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
        ])
        if values?.isSymbolicLink == true { return 0 }
        if values?.isDirectory == true {
            guard (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil else { return nil }
            return AppScanner.diskSize(of: url)
        }
        return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
    }
}

// MARK: - Matching rules

extension LeftoverFinder {
    /// Decides whether a file name belongs to the app.
    /// - strong: exact bundle ID or exact app name. Selected by default.
    /// - possible: similar names, vendor-wide folders. Shown unchecked.
    struct Matcher {
        enum Strength: Int, Comparable {
            case possible = 0
            case strong = 1
            static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }
        }

        let bundleID: String?
        /// Lowercased app names (with and without spaces).
        let names: Set<String>
        /// e.g. "google" for com.google.Chrome.
        let vendor: String?
        /// e.g. "com.google", only if no other installed app shares it.
        let exclusiveVendorDomain: String?
        let bundleLastComponent: String?
        let appPath: String
        let otherBundleIDs: [String]
        let otherNames: Set<String>

        /// Names too generic to identify an app on their own.
        private static let genericNames: Set<String> = [
            "app", "main", "run", "launcher", "helper", "electron", "java", "python", "node",
            "wine", "start", "setup", "install", "installer", "update", "updater", "agent",
            "service", "daemon", "client", "server", "cache", "caches", "logs", "data",
            "config", "local", "share",
        ]

        /// Vendor segments that are too generic or belong to Apple.
        private static let genericVendors: Set<String> = ["apple", "app", "github", "electron"]

        /// Hidden home folders that never belong to a single app.
        private static let protectedDotfiles: Set<String> = [
            ".ssh", ".gnupg", ".config", ".local", ".cache", ".Trash", ".zshrc", ".bashrc",
            ".zprofile", ".bash_profile", ".profile", ".gitconfig", ".npm", ".cargo", ".rustup",
        ]

        init(app: InstalledApp, otherApps: [InstalledApp]) {
            let bundleID = app.bundleID?.lowercased()
            self.bundleID = bundleID
            let ownPath = app.url.standardizedFileURL.path
            appPath = ownPath

            var names = Set<String>()
            for candidate in [app.name, app.bundleName, app.executableName].compactMap({ $0 }) {
                let lower = candidate.lowercased()
                guard !lower.contains(".") else { continue } // e.g. executable "com.docker.backend"
                names.insert(lower)
                names.insert(lower.replacingOccurrences(of: " ", with: ""))
            }
            self.names = names.filter { $0.count >= 3 && !Self.genericNames.contains($0) }

            let parts = bundleID?.split(separator: ".").map(String.init) ?? []
            let vendorPart = parts.count >= 3 ? parts[1] : nil
            if let last = parts.last, parts.count >= 3, last.count >= 3, !Self.genericNames.contains(last) {
                bundleLastComponent = last
            } else {
                bundleLastComponent = nil
            }

            let others = otherApps.filter { $0.url.standardizedFileURL.path != ownPath }
            let otherIDs = others.compactMap { $0.bundleID?.lowercased() }.filter { $0 != bundleID }
            otherBundleIDs = otherIDs
            var otherNames = Set<String>()
            for other in others {
                for candidate in [other.name, other.bundleName].compactMap({ $0 }) {
                    otherNames.insert(candidate.lowercased())
                    otherNames.insert(candidate.lowercased().replacingOccurrences(of: " ", with: ""))
                }
            }
            self.otherNames = otherNames.subtracting(self.names)

            if let vendorPart, !Self.genericVendors.contains(vendorPart) {
                vendor = vendorPart
                let domain = parts[0] + "." + vendorPart
                let shared = otherIDs.contains { $0 == domain || $0.hasPrefix(domain + ".") }
                exclusiveVendorDomain = shared ? nil : domain
            } else {
                vendor = nil
                exclusiveVendorDomain = nil
            }
        }

        func match(_ fileName: String) -> Strength? {
            let lower = fileName.lowercased()

            if let bundleID, Self.contains(bundleID: bundleID, in: lower) {
                return claimedByAnotherApp(lower, ourID: bundleID) ? nil : .strong
            }

            let base = Self.strippingKnownExtensions(lower)
            if names.contains(base) {
                return otherNames.contains(base) ? nil : .strong
            }

            return possibleMatch(base)
        }

        func isVendorFolder(_ fileName: String) -> Bool {
            guard let vendor else { return false }
            return fileName.lowercased() == vendor
        }

        func matchInsideVendorFolder(_ fileName: String) -> Strength? {
            if let strength = match(fileName) { return strength }
            let base = Self.strippingKnownExtensions(fileName.lowercased())
            guard let bundleLastComponent, base == bundleLastComponent, !otherNames.contains(base) else { return nil }
            return .strong
        }

        func isCrashReport(_ fileName: String) -> Bool {
            let lower = fileName.lowercased()
            guard lower.hasSuffix(".ips") || lower.hasSuffix(".crash") || lower.hasSuffix(".diag") else { return false }
            return names.contains { name in
                (lower.hasPrefix(name + "-") || lower.hasPrefix(name + "_")) && !otherNames.contains(name)
            }
        }

        /// ~/.docker for Docker, ~/.vscode for "Code"… only exact names.
        func matchesHomeDotfile(_ fileName: String) -> Bool {
            guard !Self.protectedDotfiles.contains(fileName) else { return false }
            let base = String(fileName.dropFirst()).lowercased()
            return names.contains(base) && !otherNames.contains(base)
        }

        /// A launch agent/daemon belongs to the app when it runs a binary from
        /// inside the app or lists the app's bundle ID.
        func launchPlistBelongsToApp(_ url: URL) -> Bool {
            guard let plist = NSDictionary(contentsOf: url) as? [String: Any] else { return false }
            let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
            if let program, program.hasPrefix(appPath + "/") { return true }
            guard let bundleID else { return false }
            let associated: [String]
            if let list = plist["AssociatedBundleIdentifiers"] as? [String] {
                associated = list
            } else if let single = plist["AssociatedBundleIdentifiers"] as? String {
                associated = [single]
            } else {
                associated = []
            }
            return associated.contains { $0.lowercased() == bundleID }
        }

        // MARK: Looser rules

        private func possibleMatch(_ base: String) -> Strength? {
            guard !base.hasPrefix("com.apple."), !otherNames.contains(base) else { return nil }
            if otherBundleIDs.contains(where: { Self.contains(bundleID: $0, in: base) }) { return nil }

            // Vendor-wide group container or folder: "group.com.docker", "TEAMID.com.docker".
            if let domain = exclusiveVendorDomain,
               base == domain || base == "group." + domain || base.hasSuffix("." + domain) {
                return .possible
            }

            for name in names where name.count >= 4 {
                // "Docker Desktop", "docker-secrets-engine", "docker_data"
                for separator in [" ", "-", "_"] where base.hasPrefix(name + separator) {
                    // Skip if a longer installed app name explains it ("Claude Duet" vs "Claude").
                    let explainedByOther = otherNames.contains { $0.count > name.count && base.hasPrefix($0) }
                    if !explainedByOther { return .possible }
                }
                // Reverse-DNS names: "com.electron.dockerdesktop"
                let compact = name.replacingOccurrences(of: " ", with: "")
                let components = base.split(separator: ".")
                if components.count >= 3,
                   components.dropFirst().contains(where: { $0.hasPrefix(compact) }) {
                    let explainedByOther = otherNames.contains { other in
                        other.count > compact.count
                            && components.contains { $0.hasPrefix(other.replacingOccurrences(of: " ", with: "")) }
                    }
                    if !explainedByOther { return .possible }
                }
            }
            return nil
        }

        /// "com.foo.app", "com.foo.app.plist", "com.foo.app.helper",
        /// "group.com.foo.app", "TEAMID.com.foo.app.shared"…
        private static func contains(bundleID: String, in name: String) -> Bool {
            name == bundleID
                || name.hasPrefix(bundleID + ".")
                || name.hasSuffix("." + bundleID)
                || name.contains("." + bundleID + ".")
        }

        /// A file for "com.foo.app.pro" must not be taken for "com.foo.app"
        /// when "com.foo.app.pro" is installed as its own app.
        private func claimedByAnotherApp(_ name: String, ourID: String) -> Bool {
            otherBundleIDs.contains { other in
                other.count > ourID.count && Self.contains(bundleID: other, in: name)
            }
        }

        private static func strippingKnownExtensions(_ name: String) -> String {
            for ext in [".plist", ".savedstate", ".binarycookies", ".bom", ".log", ".sqlite"] where name.hasSuffix(ext) {
                return String(name.dropLast(ext.count))
            }
            return name
        }
    }
}
