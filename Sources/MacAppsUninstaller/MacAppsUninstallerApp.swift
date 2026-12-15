import SwiftUI

/// Entry point. With `--leftovers <path to .app>` it prints what it would find
/// and exits (handy for testing); otherwise it opens the normal window.
@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--leftovers"), index + 1 < args.count {
            CommandLineTools.printLeftovers(appPath: args[index + 1])
            return
        }
        if let index = args.firstIndex(of: "--uninstall"), index + 1 < args.count {
            CommandLineTools.uninstall(
                appPath: args[index + 1], permanent: args.contains("--permanent"), dryRun: args.contains("--dry-run")
            )
            return
        }
        MacAppsUninstallerApp.main()
    }
}

struct MacAppsUninstallerApp: App {
    @StateObject private var library = AppLibrary()
    @StateObject private var permissions = PermissionsMonitor()
    @StateObject private var history = HistoryStore()

    var body: some Scene {
        Window("Mac Apps Uninstaller", id: "main") {
            ContentView()
                .environmentObject(library)
                .environmentObject(permissions)
                .environmentObject(history)
                .frame(minWidth: 860, minHeight: 560)
                .task {
                    if library.apps.isEmpty { await library.refresh() }
                }
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandGroup(before: .windowList) {
                HistoryMenuButton()
                Divider()
            }
        }

        Window("Uninstall History", id: "history") {
            HistoryView()
                .environmentObject(history)
        }
        .defaultSize(width: 640, height: 480)
    }
}

private struct HistoryMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Uninstall History") { openWindow(id: "history") }
            .keyboardShortcut("y", modifiers: .command)
    }
}

enum CommandLineTools {
    static func printLeftovers(appPath: String) {
        guard let app = AppScanner.makeApp(at: URL(fileURLWithPath: appPath)) else {
            print("Not an app: \(appPath)")
            return
        }
        let fda = PermissionsMonitor.checkFullDiskAccess()
        let items = LeftoverFinder.find(
            for: app, otherApps: AppScanner.scanInstalledApps(), hasFullDiskAccess: fda
        )
        print("\(app.name)  [\(app.bundleID ?? "no bundle id")]  Full Disk Access: \(fda ? "yes" : "no")")
        if app.isProtected { print("Protected by macOS — not scanned.") }
        for item in items {
            let size = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            let flags = (item.requiresAdmin ? " [admin]" : "") + (item.isPossibleMatch ? " [possible]" : "")
            let category = item.category.title.padding(toLength: 28, withPad: " ", startingAt: 0)
            let sizeColumn = String(repeating: " ", count: max(0, 10 - size.count)) + size
            print("\(category)\(sizeColumn)  \(item.url.path)\(flags)")
        }
        let total = items.compactMap(\.size).reduce(0, +)
        print("\(items.count) items, \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
    }

    /// Same as the Uninstall button with default choices: exact matches only,
    /// quits the app first if it's running. `--dry-run` only prints the plan.
    static func uninstall(appPath: String, permanent: Bool, dryRun: Bool) {
        guard let app = AppScanner.makeApp(at: URL(fileURLWithPath: appPath)) else {
            print("Not an app: \(appPath)")
            return
        }
        let mode: DeletionMode = permanent ? .deletePermanently : .moveToTrash
        let items = LeftoverFinder.find(
            for: app, otherApps: AppScanner.scanInstalledApps(),
            hasFullDiskAccess: PermissionsMonitor.checkFullDiskAccess()
        ).filter { !$0.isPossibleMatch }

        if dryRun {
            let appNeedsAdmin = !Uninstaller.canRemoveWithoutAdmin(app)
            print("\(app.name): app needs admin = \(appNeedsAdmin)")
            for item in items { print("  \(item.requiresAdmin ? "[admin]" : "[user] ") \(item.url.path)") }
            let admin = items.filter(\.requiresAdmin)
            if appNeedsAdmin || !admin.isEmpty {
                print("--- administrator script ---")
                print(PrivilegedRemover.makeScript(.init(
                    app: appNeedsAdmin ? app.url : nil, items: admin, mode: mode,
                    trashDirectory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
                    userID: getuid()
                )))
            }
            return
        }

        if !Uninstaller.runningInstances(of: app).isEmpty {
            print("\(app.name) is running — asking it to quit…")
            guard runBlocking({ await Uninstaller.quit(app, force: false) }) else {
                print("It didn't quit. Nothing was removed.")
                return
            }
            print("Quit.")
        }

        let result = runBlocking { await Uninstaller.uninstall(app: app, leftovers: items, mode: mode) }
        print(result.appRemoved ? "Uninstalled \(app.name) (\(result.mode.title))." : "Couldn't uninstall \(app.name).")
        for url in result.removed { print("  removed  \(url.path)") }
        for url in result.skippedNeedsAdmin { print("  skipped (password not entered)  \(url.path)") }
        for failure in result.failures { print("  failed  \(failure.url.path): \(failure.reason)") }
        if result.blockedByAppManagement { print("  Blocked by App Management privacy setting.") }
    }

    /// Waits for async work while keeping the main thread free (the password dialog needs it).
    private static func runBlocking<T>(_ work: @escaping () async -> T) -> T {
        var value: T?
        Task.detached { value = await work() }
        while value == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return value!
    }
}
