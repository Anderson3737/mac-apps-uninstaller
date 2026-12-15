import SwiftUI

/// Shown when several apps are selected: uninstall them all at once.
/// Uses the safe defaults: exact matches only, possible matches are left alone.
struct BatchUninstallView: View {
    let apps: [InstalledApp]
    let onFinished: (_ removedIDs: Set<InstalledApp.ID>) -> Void

    @EnvironmentObject private var library: AppLibrary
    @EnvironmentObject private var permissions: PermissionsMonitor
    @EnvironmentObject private var history: HistoryStore

    @AppStorage("deletionMode") private var deletionMode: DeletionMode = .moveToTrash
    @State private var leftovers: [InstalledApp.ID: [LeftoverItem]] = [:]
    /// Worked out when scanning: once an app is removed its files can't be checked anymore.
    @State private var appNeedsAdmin: [InstalledApp.ID: Bool] = [:]
    @State private var isScanning = false
    @State private var showConfirmation = false
    @State private var showQuitPrompt = false
    @State private var progress: String?
    @State private var results: [BatchResult] = []
    @State private var showResults = false

    struct BatchResult: Identifiable {
        let id = UUID()
        let appName: String
        let result: UninstallResult?
        /// Set when the app was skipped before trying (e.g. it didn't quit).
        let note: String?
        var succeeded: Bool { result?.appRemoved == true }
    }

    private var removableApps: [InstalledApp] { apps.filter { !$0.isProtected } }

    private func bytes(for app: InstalledApp) -> Int64 {
        (app.size ?? 0) + (leftovers[app.id] ?? []).compactMap(\.size).reduce(0, +)
    }

    private var totalBytes: Int64 { removableApps.map(bytes(for:)).reduce(0, +) }
    private var totalFiles: Int { removableApps.map { 1 + (leftovers[$0.id]?.count ?? 0) }.reduce(0, +) }
    private var adminCount: Int {
        removableApps.map { app in
            (leftovers[app.id] ?? []).filter(\.requiresAdmin).count + (appNeedsAdmin[app.id] == true ? 1 : 0)
        }.reduce(0, +)
    }
    private var runningApps: [InstalledApp] {
        removableApps.filter { !Uninstaller.runningInstances(of: $0).isEmpty }
    }

    private var core: some View {
        VStack(spacing: 0) {
            header
            banner
            Divider()
            appList
            Divider()
            footer
        }
    }

    @ViewBuilder private var header: some View {
            HStack(spacing: 14) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(apps.count) Apps Selected")
                        .font(.title2)
                        .fontWeight(.semibold)
                    // No fixedSize here: it makes the window's minimum height explode.
                    Text("Only exact matches are removed. Possible matches are left alone; select one app to review them.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
            }
            .padding(20)

    }

    @ViewBuilder private var banner: some View {
            if !permissions.hasFullDiskAccess {
                FullDiskAccessBanner()
            }

    }

    @ViewBuilder private var appList: some View {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(apps, id: \.url) { app in
                        HStack(spacing: 10) {
                            AppIconView(url: app.url, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                Group {
                                    if app.isProtected {
                                        Text("Protected by macOS — will be skipped")
                                    } else if let items = leftovers[app.id] {
                                        Text("App + \(items.count) leftover item\(items.count == 1 ? "" : "s")"
                                             + (items.contains(where: \.requiresAdmin) || appNeedsAdmin[app.id] == true
                                                ? "  ·  needs password" : ""))
                                    } else {
                                        Text("Looking for leftover files…")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !app.isProtected {
                                Text(formatBytes(bytes(for: app)))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .opacity(app.isProtected ? 0.5 : 1)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                        Divider().padding(.leading, 62)
                    }
                }
                .padding(.vertical, 6)
            }

    }

    @ViewBuilder private var footer: some View {
            HStack {
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Total: \(formatBytes(totalBytes))")
                        .font(.headline)
                        .monospacedDigit()
                    Text("\(removableApps.count) apps · \(totalFiles) files")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Uninstall \(removableApps.count) Apps…", role: .destructive) { showConfirmation = true }
                    .controlSize(.large)
                    .disabled(removableApps.isEmpty || isScanning || progress != nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
    }

    var body: some View {
        core
        .disabled(progress != nil)
        .overlay {
            if let progress {
                ProgressView(progress)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task(id: apps.map(\.id)) { await scan() }
        .sheet(isPresented: $showConfirmation) { confirmationSheet }
        .sheet(isPresented: $showResults) { resultsSheet }
        .alert(runningPromptTitle, isPresented: $showQuitPrompt) {
            Button("Quit & Continue") { Task { await run(quitFirst: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(runningApps.count == 1
                 ? "Any unsaved work in it may be lost. If it doesn't quit, it will be skipped."
                 : "Any unsaved work in them may be lost. Apps that don't quit will be skipped.")
        }
    }

    private var runningPromptTitle: String {
        let names = runningApps.map(\.name)
        if names.count == 1 { return "\(names[0]) is running. Quit it to continue?" }
        return "\(names.formatted(.list(type: .and))) are running. Quit them to continue?"
    }

    // MARK: - Sheets

    private var confirmationSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Uninstall \(removableApps.count) apps?")
                .font(.title2)
                .fontWeight(.semibold)
            Text("\(totalFiles) files (\(formatBytes(totalBytes))) will be removed: "
                 + removableApps.map(\.name).formatted(.list(type: .and)) + ".")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("", selection: $deletionMode) {
                ForEach(DeletionMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if deletionMode == .deletePermanently {
                Label("Deleted files can't be recovered.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else {
                Label("You can restore everything from the Trash until you empty it.", systemImage: "trash")
                    .foregroundStyle(.secondary)
            }
            if adminCount > 0 {
                Label("\(adminCount) items belong to the system. macOS will ask for your administrator password.",
                      systemImage: "lock.shield")
                    .foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { showConfirmation = false }
                    .keyboardShortcut(.cancelAction)
                Button(deletionMode == .deletePermanently ? "Delete Permanently" : "Uninstall", role: .destructive) {
                    showConfirmation = false
                    if runningApps.isEmpty {
                        Task { await run(quitFirst: false) }
                    } else {
                        showQuitPrompt = true
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 500)
    }

    private var resultsSheet: some View {
        let succeeded = results.filter(\.succeeded)
        let freed = results.compactMap(\.result).filter(\.appRemoved).map(\.freedBytes).reduce(0, +)
        return VStack(alignment: .leading, spacing: 16) {
            Text("Uninstalled \(succeeded.count) of \(results.count) apps")
                .font(.title2)
                .fontWeight(.semibold)
            Text(deletionMode == .moveToTrash
                 ? "\(formatBytes(freed)) moved to the Trash."
                 : "\(formatBytes(freed)) freed.")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(results) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(entry.succeeded ? .green : .red)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.appName)
                            if let detail = detail(for: entry) {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Text("Details are in Window → Uninstall History (⌘Y).")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Done") {
                    showResults = false
                    let removedIDs = Set(zip(removableAppsSnapshot, results)
                        .filter { $0.1.succeeded }
                        .map { $0.0.id })
                    onFinished(removedIDs)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func detail(for entry: BatchResult) -> String? {
        if let note = entry.note { return note }
        guard let result = entry.result else { return nil }
        var parts: [String] = []
        if result.appRemoved {
            parts.append("\(result.removed.count) items, \(formatBytes(result.freedBytes))")
        } else if result.adminCancelled {
            parts.append("Password not entered — nothing removed")
        } else if let reason = result.failures.first?.reason {
            parts.append(reason)
        }
        if result.appRemoved && !result.failures.isEmpty {
            parts.append("\(result.failures.count) couldn't be removed")
        }
        if !result.skippedNeedsAdmin.isEmpty {
            parts.append("\(result.skippedNeedsAdmin.count) skipped")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Work

    @State private var removableAppsSnapshot: [InstalledApp] = []

    private func scan() async {
        isScanning = true
        let targets = removableApps
        let others = library.apps
        let fda = permissions.hasFullDiskAccess
        let found = await Task.detached(priority: .userInitiated) {
            var map: [InstalledApp.ID: [LeftoverItem]] = [:]
            for app in targets {
                map[app.id] = LeftoverFinder.find(for: app, otherApps: others, hasFullDiskAccess: fda)
                    .filter { !$0.isPossibleMatch }
            }
            return map
        }.value
        guard !Task.isCancelled else { return }
        leftovers = found
        appNeedsAdmin = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, !Uninstaller.canRemoveWithoutAdmin($0)) })
        isScanning = false
    }

    private func run(quitFirst: Bool) async {
        let targets = removableApps
        removableAppsSnapshot = targets
        results = []
        let mode = deletionMode

        for (index, app) in targets.enumerated() {
            if quitFirst, !Uninstaller.runningInstances(of: app).isEmpty {
                progress = "Quitting \(app.name)…"
                guard await Uninstaller.quit(app, force: false) else {
                    results.append(.init(appName: app.name, result: nil, note: "Didn't quit — skipped"))
                    continue
                }
            }
            progress = "Uninstalling \(app.name) (\(index + 1) of \(targets.count))…"
            let items = leftovers[app.id] ?? []
            // macOS remembers the administrator password for a few minutes,
            // so several apps normally need just one prompt.
            let outcome = await Task.detached(priority: .userInitiated) {
                await Uninstaller.uninstall(app: app, leftovers: items, mode: mode)
            }.value
            history.record(outcome, app: app)
            results.append(.init(appName: app.name, result: outcome, note: nil))
        }

        progress = nil
        showResults = true
    }
}
