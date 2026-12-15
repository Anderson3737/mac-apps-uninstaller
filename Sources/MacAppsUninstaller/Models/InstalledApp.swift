import Foundation

/// An application bundle found on disk.
struct InstalledApp: Identifiable, Hashable, Sendable {
    enum Source: String, Sendable {
        case appStore = "App Store"
        case downloaded = "Downloaded"
        case system = "Apple (Protected)"
    }

    /// Absolute path of the .app bundle; unique per app.
    var id: String { url.path }

    let url: URL
    let name: String
    let bundleID: String?
    /// CFBundleName, which can differ from the name shown in Finder.
    let bundleName: String?
    /// CFBundleExecutable, the binary name inside Contents/MacOS.
    let executableName: String?
    let version: String?
    let source: Source
    /// Apps macOS protects (SIP / Apple system apps). They can't be uninstalled.
    let isProtected: Bool
    /// Size on disk in bytes. `nil` while it is still being calculated.
    var size: Int64?
}
