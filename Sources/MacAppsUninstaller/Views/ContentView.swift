import SwiftUI

enum AppSortOrder: String, CaseIterable, Identifiable {
    case name = "Name"
    case size = "Size"
    var id: String { rawValue }
}

struct ContentView: View {
    @EnvironmentObject private var library: AppLibrary

    @State private var selection: Set<InstalledApp.ID> = []
    @State private var isDropTargeted = false
    @State private var searchText = ""
    @AppStorage("sortOrder") private var sortOrder: AppSortOrder = .name
    @AppStorage("showProtected") private var showProtected = false

    private var visibleApps: [InstalledApp] {
        var list = library.apps
        if !showProtected { list.removeAll(where: \.isProtected) }

        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || ($0.bundleID?.localizedCaseInsensitiveContains(query) ?? false)
            }
        }

        switch sortOrder {
        case .name:
            break // already sorted by name
        case .size:
            list.sort { ($0.size ?? -1) > ($1.size ?? -1) }
        }
        return list
    }

    private var selectedApps: [InstalledApp] {
        library.apps.filter { selection.contains($0.id) }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 480)
        } detail: {
            let selected = selectedApps
            if selected.count == 1 {
                AppDetailView(app: selected[0])
            } else if selected.count > 1 {
                BatchUninstallView(apps: selected) { removedIDs in
                    library.remove(appIDs: removedIDs)
                    selection.subtract(removedIDs)
                }
            } else {
                ContentUnavailableView {
                    Label("Select an App", systemImage: "square.grid.2x2")
                } description: {
                    Text("Choose an app from the list, or drag one here from Finder.\nHold ⌘ or ⇧ to select several.")
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let apps = urls.filter { $0.pathExtension == "app" }
            guard !apps.isEmpty else { return false }
            Task {
                let ids = await library.addDropped(apps)
                if !ids.isEmpty {
                    searchText = ""
                    selection = Set(ids)
                }
            }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        Label("Drop apps to uninstall", systemImage: "arrow.down.app")
                            .font(.title2)
                            .padding(14)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .searchable(text: $searchText, placement: .sidebar, prompt: "Search apps…")
        .onChange(of: library.apps.count) {
            // Developer option: `--select "App Name"` opens with that app selected.
            let args = CommandLine.arguments
            // Several names separated by commas select several apps.
            if selection.isEmpty, let i = args.firstIndex(of: "--select"), i + 1 < args.count {
                let names = Set(args[i + 1].split(separator: ",").map(String.init))
                selection = Set(library.apps.filter { names.contains($0.name) }.map(\.id))
            }
        }
        .toolbar {
            ToolbarItemGroup {
                HistoryToolbarButton()

                Menu {
                    Picker("Sort by", selection: $sortOrder) {
                        ForEach(AppSortOrder.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Show Protected Apple Apps", isOn: $showProtected)
                } label: {
                    Label("Sort & Filter", systemImage: "line.3.horizontal.decrease.circle")
                }

                Button {
                    Task { await library.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(library.isScanning)
                .help("Rescan installed apps (⌘R)")
            }
        }
    }

    private var sidebar: some View {
        let apps = visibleApps
        return List(apps, selection: $selection) { app in
            AppRowView(app: app)
                .tag(app.id)
        }
        .overlay {
            if library.isScanning && library.apps.isEmpty {
                ProgressView("Scanning apps…")
            } else if apps.isEmpty && !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("\(apps.count) apps")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: library.totalSize, countStyle: .file) + " total")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }
}

private struct HistoryToolbarButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: "history")
        } label: {
            Label("History", systemImage: "clock.arrow.circlepath")
        }
        .help("Uninstall History (⌘Y)")
    }
}
