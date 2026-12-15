import Foundation

/// A file or folder an app left outside its own bundle.
struct LeftoverItem: Identifiable, Hashable, Sendable {
    var id: String { url.path }

    let url: URL
    let category: LeftoverCategory
    /// Bytes on disk. `nil` when it couldn't be measured (e.g. no Full Disk Access).
    let size: Int64?
    /// Deleting it needs the administrator password (it lives outside your user folder).
    let requiresAdmin: Bool
    /// Matched by a looser rule (similar name, vendor folder, hidden home folder).
    /// Shown unchecked so shared files aren't removed by accident.
    let isPossibleMatch: Bool
}

enum LeftoverCategory: String, CaseIterable, Sendable {
    case applicationSupport
    case caches
    case preferences
    case containers
    case groupContainers
    case savedState
    case webData
    case logs
    case launchItems
    case privilegedHelpers
    case applicationScripts
    case temporaryFiles
    case receipts
    case packageFiles
    case homeFolder

    var title: String {
        switch self {
        case .applicationSupport: "Application Support"
        case .caches: "Caches"
        case .preferences: "Preferences"
        case .containers: "Containers"
        case .groupContainers: "Group Containers"
        case .savedState: "Saved Application State"
        case .webData: "Web Data & Cookies"
        case .logs: "Logs & Crash Reports"
        case .launchItems: "Launch Agents & Daemons"
        case .privilegedHelpers: "Privileged Helper Tools"
        case .applicationScripts: "Application Scripts"
        case .temporaryFiles: "Temporary Files"
        case .receipts: "Install Receipts"
        case .packageFiles: "Installed by Package"
        case .homeFolder: "Hidden Files in Home Folder"
        }
    }

    var systemImage: String {
        switch self {
        case .applicationSupport: "folder"
        case .caches: "internaldrive"
        case .preferences: "gearshape"
        case .containers: "shippingbox"
        case .groupContainers: "shippingbox.fill"
        case .savedState: "macwindow"
        case .webData: "globe"
        case .logs: "doc.text"
        case .launchItems: "power"
        case .privilegedHelpers: "lock.shield"
        case .applicationScripts: "applescript"
        case .temporaryFiles: "clock.arrow.circlepath"
        case .receipts: "doc.badge.gearshape"
        case .packageFiles: "archivebox"
        case .homeFolder: "house"
        }
    }

    var sortIndex: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}
