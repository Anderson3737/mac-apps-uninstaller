import SwiftUI

/// The "Uninstall History" window.
struct HistoryView: View {
    @EnvironmentObject private var history: HistoryStore
    @State private var confirmClear = false

    var body: some View {
        Group {
            if history.entries.isEmpty {
                ContentUnavailableView(
                    "No Uninstalls Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Apps you uninstall will be listed here.")
                )
            } else {
                List {
                    ForEach(history.entries) { entry in
                        HistoryRow(entry: entry)
                            .contextMenu {
                                Button("Remove from History", role: .destructive) { history.delete(entry) }
                            }
                    }
                }
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .navigationTitle("Uninstall History")
        .toolbar {
            ToolbarItem {
                Button("Clear History", role: .destructive) { confirmClear = true }
                    .disabled(history.entries.isEmpty)
            }
        }
        .confirmationDialog("Clear the uninstall history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { history.clear() }
        } message: {
            Text("This only removes the list. Nothing in the Trash is affected.")
        }
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 3) {
                PathGroup(title: "Removed", paths: entry.removedPaths)
                PathGroup(title: "Couldn't remove", paths: entry.failedPaths)
                PathGroup(title: "Skipped (password not entered)", paths: entry.skippedPaths)
            }
            .padding(.vertical, 4)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(entry.succeeded ? .green : .red)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.appName).fontWeight(.medium)
                        if let version = entry.version {
                            Text(version).foregroundStyle(.secondary)
                        }
                    }
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened)
                         + "  ·  " + entry.modeTitle
                         + "  ·  \(entry.removedPaths.count) items")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(formatBytes(entry.freedBytes))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct PathGroup: View {
    let title: String
    let paths: [String]

    var body: some View {
        if !paths.isEmpty {
            Text("\(title) (\(paths.count))")
                .font(.caption)
                .fontWeight(.semibold)
                .padding(.top, 4)
            ForEach(paths, id: \.self) { path in
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
