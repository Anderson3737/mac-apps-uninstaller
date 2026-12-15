import SwiftUI

/// "Uninstall Docker?" — summary, Trash vs. permanent, and warnings.
struct UninstallConfirmationSheet: View {
    let app: InstalledApp
    let leftovers: [LeftoverItem]
    @Binding var mode: DeletionMode
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var appNeedsAdmin: Bool { !Uninstaller.canRemoveWithoutAdmin(app) }
    private var adminCount: Int { leftovers.filter(\.requiresAdmin).count + (appNeedsAdmin ? 1 : 0) }
    private var launchItemCount: Int { leftovers.filter { $0.category == .launchItems }.count }
    private var totalBytes: Int64 {
        (app.size ?? 0) + leftovers.compactMap(\.size).reduce(0, +)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                AppIconView(url: app.url, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Uninstall \(app.name)?")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text("\(leftovers.count + 1) files (\(formatBytes(totalBytes))) will be removed")
                        .foregroundStyle(.secondary)
                }
            }

            Picker("", selection: $mode) {
                ForEach(DeletionMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if mode == .deletePermanently {
                Notice(systemImage: "exclamationmark.triangle.fill", color: .red,
                       text: "Deleted files can't be recovered.")
            } else {
                Notice(systemImage: "trash", color: .secondary,
                       text: "You can restore everything from the Trash until you empty it.")
            }

            if adminCount > 0 {
                Notice(
                    systemImage: "lock.shield", color: .orange,
                    text: "\(adminCount) item\(adminCount == 1 ? "" : "s") belong\(adminCount == 1 ? "s" : "") to the system. macOS will ask for your administrator password once."
                )
            }

            if launchItemCount > 0 {
                Notice(
                    systemImage: "power", color: .secondary,
                    text: "\(launchItemCount) background item\(launchItemCount == 1 ? "" : "s") will be stopped before removal."
                )
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(mode == .deletePermanently ? "Delete Permanently" : "Uninstall", role: .destructive, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

/// What happened after an uninstall.
struct UninstallResultSheet: View {
    let result: UninstallResult
    let hasFullDiskAccess: Bool
    let onOpenAppManagement: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: result.appRemoved ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(result.appRemoved ? .green : .red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.appRemoved ? "\(result.appName) was uninstalled" : "\(result.appName) couldn't be uninstalled")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text(summary)
                        .foregroundStyle(.secondary)
                }
            }

            if result.blockedByAppManagement {
                Notice(
                    systemImage: "hand.raised.fill", color: .orange,
                    text: "macOS blocked removing the app. Turn on Mac Apps Uninstaller in Privacy & Security → App Management, then try again."
                )
                Button("Open App Management Settings", action: onOpenAppManagement)
            }

            if !result.skippedNeedsAdmin.isEmpty {
                FileList(
                    title: "Skipped — password not entered (\(result.skippedNeedsAdmin.count))",
                    systemImage: "lock.shield",
                    rows: result.skippedNeedsAdmin.map { ($0, nil) }
                )
            }

            if !result.failures.isEmpty {
                FileList(
                    title: "Couldn't remove (\(result.failures.count))",
                    systemImage: "exclamationmark.triangle",
                    rows: result.failures.map { ($0.url, $0.reason) }
                )
                if !hasFullDiskAccess {
                    Text("Granting Full Disk Access usually fixes these.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                if result.mode == .moveToTrash && !result.removed.isEmpty {
                    Button("Open Trash") {
                        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
                        NSWorkspace.shared.open(trash)
                    }
                }
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var summary: String {
        guard result.appRemoved else {
            return result.adminCancelled
                ? "The password wasn't entered, so nothing was removed."
                : "Nothing was removed."
        }
        let size = formatBytes(result.freedBytes)
        let count = result.removed.count
        let items = "\(count) item\(count == 1 ? "" : "s")"
        switch result.mode {
        case .moveToTrash: return "Moved \(items) (\(size)) to the Trash."
        case .deletePermanently: return "Deleted \(items) and freed \(size)."
        }
    }
}

// MARK: - Small pieces

private struct Notice: View {
    let systemImage: String
    let color: Color
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(color)
        }
        .font(.callout)
    }
}

private struct FileList: View {
    let title: String
    let systemImage: String
    let rows: [(URL, String?)]

    var body: some View {
        DisclosureGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows, id: \.0) { url, reason in
                        VStack(alignment: .leading, spacing: 1) {
                            Text((url.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let reason {
                                Text(reason).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
