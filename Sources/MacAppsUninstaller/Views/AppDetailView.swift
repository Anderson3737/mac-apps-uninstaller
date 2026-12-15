import SwiftUI

struct AppDetailView: View {
    let app: InstalledApp

    @EnvironmentObject private var library: AppLibrary
    @EnvironmentObject private var permissions: PermissionsMonitor
    @EnvironmentObject private var history: HistoryStore

    @State private var leftovers: [LeftoverItem] = []
    @State private var isScanning = false
    /// Items the user unchecked. Everything else is selected.
    @State private var deselected: Set<LeftoverItem.ID> = []

    // Uninstall flow
    @AppStorage("deletionMode") private var deletionMode: DeletionMode = .moveToTrash
    @State private var showConfirmation = false
    @State private var showQuitPrompt = false
    @State private var showForceQuitPrompt = false
    @State private var isUninstalling = false
    @State private var result: UninstallResult?

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(20)

            if !permissions.hasFullDiskAccess && !app.isProtected {
                FullDiskAccessBanner()
            }

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .navigationTitle(app.name)
        .task(id: ScanKey(appID: app.id, fullDiskAccess: permissions.hasFullDiskAccess)) {
            await scan()
        }
        .disabled(isUninstalling)
        .overlay {
            if isUninstalling {
                ProgressView("Uninstalling \(app.name)…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .sheet(isPresented: $showConfirmation) {
            UninstallConfirmationSheet(
                app: app,
                leftovers: selectedLeftovers,
                mode: $deletionMode,
                onCancel: { showConfirmation = false },
                onConfirm: {
                    showConfirmation = false
                    confirmUninstall()
                }
            )
        }
        .sheet(item: $result) { result in
            UninstallResultSheet(
                result: result,
                hasFullDiskAccess: permissions.hasFullDiskAccess,
                onOpenAppManagement: { permissions.openAppManagementSettings() },
                onDone: {
                    let removedApp = result.appRemoved
                    self.result = nil
                    if removedApp { library.remove(appID: app.id) }
                }
            )
        }
        .alert("\(app.name) is running. Quit it to continue?", isPresented: $showQuitPrompt) {
            Button("Quit & Continue") { Task { await quitThenUninstall(force: false) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Any unsaved work in \(app.name) may be lost.")
        }
        .alert("\(app.name) didn't quit", isPresented: $showForceQuitPrompt) {
            Button("Force Quit & Continue", role: .destructive) { Task { await quitThenUninstall(force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It may be waiting for you to save something. You can switch to it, or force it to quit.")
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(url: app.url, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.title2)
                    .fontWeight(.semibold)
                Text([app.version.map { "Version \($0)" }, app.source.rawValue]
                    .compactMap { $0 }
                    .joined(separator: "  ·  "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let bundleID = app.bundleID {
                    Text(bundleID)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
            Button {
                Task { await scan() }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .disabled(isScanning || app.isProtected)
        }
    }

    @ViewBuilder
    private var content: some View {
        if app.isProtected {
            ContentUnavailableView(
                "Protected App",
                systemImage: "lock.fill",
                description: Text("This app is part of macOS and can't be uninstalled.")
            )
        } else if isScanning && leftovers.isEmpty {
            ProgressView("Looking for leftover files…")
        } else {
            List {
                Section("Application") {
                    FileRow(
                        url: app.url,
                        size: app.size,
                        requiresAdmin: false,
                        isPossibleMatch: false,
                        isSelected: .constant(true)
                    )
                    .disabled(true)
                }

                if leftovers.isEmpty {
                    Section("Leftover Files") {
                        Text("No leftover files found.")
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(groupedLeftovers, id: \.category) { group in
                    Section {
                        ForEach(group.items) { item in
                            FileRow(
                                url: item.url,
                                size: item.size,
                                requiresAdmin: item.requiresAdmin,
                                isPossibleMatch: item.isPossibleMatch,
                                isSelected: binding(for: item)
                            )
                        }
                    } header: {
                        HStack {
                            Label(group.category.title, systemImage: group.category.systemImage)
                            Spacer()
                            Text(formatted(group.items.compactMap(\.size).reduce(0, +)))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if !app.isProtected {
                Button("Select All") { deselected.removeAll() }
                    .disabled(deselected.isEmpty)
                Button("Select None") { deselected = Set(leftovers.map(\.id)) }
                    .disabled(leftovers.isEmpty || deselected.count == leftovers.count)

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("Total: \(formatted(selectedBytes))")
                        .font(.headline)
                        .monospacedDigit()
                    Text(footerDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Spacer()
            }

            Button("Uninstall…", role: .destructive) { showConfirmation = true }
                .controlSize(.large)
                .disabled(app.isProtected || isScanning || isUninstalling)
                .help(app.isProtected ? "Protected by macOS" : "Remove \(app.name) and the selected files")
        }
    }

    // MARK: - Data

    private struct ScanKey: Equatable {
        let appID: String
        let fullDiskAccess: Bool
    }

    private var groupedLeftovers: [(category: LeftoverCategory, items: [LeftoverItem])] {
        Dictionary(grouping: leftovers, by: \.category)
            .map { ($0.key, $0.value) }
            .sorted { $0.category.sortIndex < $1.category.sortIndex }
    }

    private var selectedLeftovers: [LeftoverItem] {
        leftovers.filter { !deselected.contains($0.id) }
    }

    private var footerDetail: String {
        var text = "App + \(selectedLeftovers.count) of \(leftovers.count) leftover items"
        let unknown = selectedLeftovers.filter { $0.size == nil }.count
        if unknown > 0 { text += " (\(unknown) not measured)" }
        return text
    }

    private var selectedBytes: Int64 {
        (app.size ?? 0) + selectedLeftovers.compactMap(\.size).reduce(0, +)
    }

    private func binding(for item: LeftoverItem) -> Binding<Bool> {
        Binding(
            get: { !deselected.contains(item.id) },
            set: { isOn in
                if isOn { deselected.remove(item.id) } else { deselected.insert(item.id) }
            }
        )
    }

    // MARK: - Uninstall

    private func confirmUninstall() {
        if Uninstaller.runningInstances(of: app).isEmpty {
            Task { await performUninstall() }
        } else {
            showQuitPrompt = true
        }
    }

    private func quitThenUninstall(force: Bool) async {
        isUninstalling = true
        let quit = await Uninstaller.quit(app, force: force)
        isUninstalling = false
        if quit {
            await performUninstall()
        } else if !force {
            showForceQuitPrompt = true
        }
    }

    private func performUninstall() async {
        isUninstalling = true
        let target = app
        let items = selectedLeftovers
        let mode = deletionMode
        let outcome = await Task.detached(priority: .userInitiated) {
            await Uninstaller.uninstall(app: target, leftovers: items, mode: mode)
        }.value
        isUninstalling = false
        history.record(outcome, app: target)
        result = outcome
    }

    private func scan() async {
        guard !app.isProtected else {
            leftovers = []
            return
        }
        isScanning = true
        let target = app
        let others = library.apps
        let fda = permissions.hasFullDiskAccess
        let result = await Task.detached(priority: .userInitiated) {
            LeftoverFinder.find(for: target, otherApps: others, hasFullDiskAccess: fda)
        }.value
        guard !Task.isCancelled else { return }
        leftovers = result
        // Possible matches start unchecked; you opt in to removing them.
        deselected = Set(result.filter(\.isPossibleMatch).map(\.id))
        isScanning = false
    }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Rows & banner

private struct FileRow: View {
    let url: URL
    let size: Int64?
    let requiresAdmin: Bool
    let isPossibleMatch: Bool
    @Binding var isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $isSelected)
                .toggleStyle(.checkbox)
                .labelsHidden()

            AppIconView(url: url, size: 20)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(url.lastPathComponent)
                        .lineLimit(1)
                    if isPossibleMatch {
                        Text("Possible match")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                            .help("Similar name. It may be shared with other apps or tools, so it's unchecked. Check it to remove it too.")
                    }
                }
                Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if requiresAdmin {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.secondary)
                    .help("Removing this needs your administrator password")
            }

            Group {
                if let size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                } else {
                    Text("—").help("macOS doesn't allow measuring this without Full Disk Access")
                }
            }
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(minWidth: 70, alignment: .trailing)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        }
    }
}

struct FullDiskAccessBanner: View {
    @EnvironmentObject private var permissions: PermissionsMonitor

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Full Disk Access required")
                    .fontWeight(.semibold)
                Text("Without it, some leftover files can't be found or measured.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open System Settings") { permissions.openFullDiskAccessSettings() }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color.yellow.opacity(0.12))
    }
}
