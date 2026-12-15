import AppKit
import Testing
@testable import MacAppsUninstaller

/// Runs the administrator script as a normal user on throwaway files, so its
/// logic and quoting are checked without needing a password.
@Suite struct PrivilegedRemoverTests {
    let root: URL
    let trash: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uninstaller-tests-\(UUID().uuidString)")
        trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    private func makeFile(_ name: String, in dir: String = "lib") throws -> URL {
        let folder = root.appendingPathComponent(dir)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try "x".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func item(_ url: URL, _ category: LeftoverCategory = .applicationSupport) -> LeftoverItem {
        LeftoverItem(url: url, category: category, size: 1, requiresAdmin: true, isPossibleMatch: false)
    }

    private func run(_ request: PrivilegedRemover.Request) -> (removed: Set<String>, failed: [String: String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", PrivilegedRemover.makeScript(request)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try! process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return PrivilegedRemover.parse(String(decoding: data, as: UTF8.self))
    }

    @Test func movesToTrashAndHandlesTrickyNames() throws {
        let app = try makeFile("Weird 'Name' \"App\".app", in: "Applications")
        let a = try makeFile("plain")
        let b = try makeFile("with space & $dollar `tick`")
        _ = try makeFile("plain", in: "Trash") // name collision in the Trash
        let missing = root.appendingPathComponent("lib/already-gone")

        let result = run(.init(app: app, items: [item(a), item(b), item(missing)], mode: .moveToTrash,
                               trashDirectory: trash, userID: getuid()))

        #expect(result.failed.isEmpty)
        #expect(result.removed == [app.path, a.path, b.path, missing.path])
        for url in [app, a, b] { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        let trashed = try FileManager.default.contentsOfDirectory(atPath: trash.path)
        #expect(trashed.count == 4) // 3 moved + the pre-existing "plain"
        #expect(trashed.contains { $0.hasPrefix("plain ") }) // renamed instead of overwritten
    }

    @Test func deletesPermanently() throws {
        let folder = root.appendingPathComponent("lib/Folder")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let result = run(.init(app: nil, items: [item(folder)], mode: .deletePermanently,
                               trashDirectory: trash, userID: getuid()))
        #expect(result.removed == [folder.path])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    @Test func stopsWhenTheAppCannotBeRemoved() throws {
        let locked = root.appendingPathComponent("Locked")
        let app = try makeFile("Stuck.app", in: "Locked")
        let other = try makeFile("leftover")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let result = run(.init(app: app, items: [item(other)], mode: .deletePermanently,
                               trashDirectory: trash, userID: getuid()))

        #expect(result.failed[app.path] != nil)
        #expect(!result.removed.contains(other.path))
        #expect(FileManager.default.fileExists(atPath: other.path)) // untouched
    }

    @Test func survivesAppleScriptEscaping() throws {
        // Same text the password dialog runs, minus "with administrator privileges".
        let a = try makeFile("quote\" back\\slash 'single'")
        let script = PrivilegedRemover.makeScript(.init(app: nil, items: [item(a)], mode: .moveToTrash,
                                                        trashDirectory: trash, userID: getuid()))
        let source = "do shell script \"\(PrivilegedRemover.escapeForAppleScript(script))\" without altering line endings"
        var error: NSDictionary?
        let output = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? ""
        #expect(error == nil)
        #expect(PrivilegedRemover.parse(output).removed == [a.path])
        #expect(!FileManager.default.fileExists(atPath: a.path))
    }

    @Test func receiptsAreForgottenNotTrashed() throws {
        let receipt = try makeFile("local.fake.pkg.bom", in: "receipts")
        let script = PrivilegedRemover.makeScript(.init(app: nil, items: [item(receipt, .receipts)], mode: .moveToTrash,
                                                        trashDirectory: trash, userID: getuid()))
        #expect(script.contains("forget 'local.fake.pkg' '\(receipt.path)'"))
        let result = run(.init(app: nil, items: [item(receipt, .receipts)], mode: .moveToTrash,
                               trashDirectory: trash, userID: getuid()))
        #expect(result.removed == [receipt.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    @Test func stopsSystemLaunchItemsFirst() {
        let daemon = LeftoverItem(url: URL(fileURLWithPath: "/Library/LaunchDaemons/com.x.helper.plist"),
                                  category: .launchItems, size: 1, requiresAdmin: true, isPossibleMatch: false)
        let agent = LeftoverItem(url: URL(fileURLWithPath: "/Library/LaunchAgents/com.x.agent.plist"),
                                 category: .launchItems, size: 1, requiresAdmin: true, isPossibleMatch: false)
        let script = PrivilegedRemover.makeScript(.init(app: URL(fileURLWithPath: "/Applications/X.app"),
                                                        items: [daemon, agent], mode: .moveToTrash,
                                                        trashDirectory: trash, userID: 501))
        let bootDaemon = script.range(of: "launchctl bootout system '/Library/LaunchDaemons/com.x.helper.plist'")
        let bootAgent = script.range(of: "launchctl bootout gui/501 '/Library/LaunchAgents/com.x.agent.plist'")
        let removeApp = script.range(of: "remove '/Applications/X.app'")
        #expect(bootDaemon != nil && bootAgent != nil && removeApp != nil)
        #expect(bootDaemon!.lowerBound < removeApp!.lowerBound)
    }
}
