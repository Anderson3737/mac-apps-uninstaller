import Foundation

/// Removes items that need the administrator password, all in one password prompt.
///
/// It builds a small shell script and runs it with macOS's standard
/// "wants to make changes" password dialog (AppleScript `with administrator privileges`).
/// The script reports each path as "OK<tab>path" or "FAIL<tab>path<tab>reason".
enum PrivilegedRemover {
    struct Request {
        /// Removed first. If it fails, the script stops and nothing else is touched.
        var app: URL?
        var items: [LeftoverItem]
        var mode: DeletionMode
        /// The user's Trash (~/.Trash), used in Trash mode.
        var trashDirectory: URL
        var userID: uid_t
    }

    enum Outcome {
        /// Per-path results; paths missing from the dictionary weren't attempted.
        case finished(removed: Set<String>, failed: [String: String])
        case cancelled
        case failed(String)
    }

    // MARK: - Script

    static func makeScript(_ request: Request) -> String {
        var lines: [String] = [
            "TRASH=\(quote(request.trashDirectory.path))",
            "MODE=\(request.mode == .moveToTrash ? "trash" : "delete")",
            #"ok() { printf 'OK\t%s\n' "$1"; }"#,
            #"fail() { printf 'FAIL\t%s\t%s\n' "$1" "$(printf '%s' "$2" | tr '\t\n' '  ')"; }"#,
            // Moves to the Trash like Finder does (keeping ownership), or deletes.
            #"remove() {"#,
            #"  p="$1""#,
            #"  if [ ! -e "$p" ] && [ ! -L "$p" ]; then ok "$p"; return 0; fi"#,
            #"  if [ "$MODE" = trash ]; then"#,
            #"    n=$(basename "$p"); d="$TRASH/$n""#,
            #"    if [ -e "$d" ] || [ -L "$d" ]; then d="$TRASH/$n $(date +%H.%M.%S)"; fi"#,
            #"    if err=$(mv "$p" "$d" 2>&1); then ok "$p"; else fail "$p" "$err"; return 1; fi"#,
            #"  else"#,
            #"    if err=$(rm -rf "$p" 2>&1) && [ ! -e "$p" ]; then ok "$p"; else fail "$p" "${err:-could not delete}"; return 1; fi"#,
            #"  fi"#,
            #"}"#,
            // Receipts are bookkeeping: tell the package database to forget them.
            #"forget() {"#,
            #"  /usr/sbin/pkgutil --forget "$1" >/dev/null 2>&1"#,
            #"  if [ -e "$2" ]; then rm -f "$2"; fi"#,
            #"  if [ -e "$2" ]; then fail "$2" "could not remove receipt"; else ok "$2"; fi"#,
            #"}"#,
        ]

        // 1. Stop launch agents/daemons so nothing keeps running or relaunches.
        for item in request.items where item.category == .launchItems {
            let path = quote(item.url.path)
            if item.url.path.hasPrefix("/Library/LaunchDaemons/") {
                lines.append("/bin/launchctl bootout system \(path) >/dev/null 2>&1")
            } else {
                lines.append("/bin/launchctl bootout gui/\(request.userID) \(path) >/dev/null 2>&1")
            }
        }

        // 2. The app. Stop everything if it can't be removed.
        if let app = request.app {
            lines.append("remove \(quote(app.path)) || exit 0")
        }

        // 3. Everything else.
        for item in request.items {
            if item.category == .receipts {
                let id = item.url.deletingPathExtension().lastPathComponent
                lines.append("forget \(quote(id)) \(quote(item.url.path))")
            } else {
                lines.append("remove \(quote(item.url.path))")
            }
        }
        lines.append("exit 0")
        return lines.joined(separator: "\n")
    }

    static func parse(_ output: String) -> (removed: Set<String>, failed: [String: String]) {
        var removed = Set<String>()
        var failed: [String: String] = [:]
        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            if parts[0] == "OK" {
                removed.insert(parts[1])
            } else if parts[0] == "FAIL" {
                failed[parts[1]] = parts.count > 2 && !parts[2].isEmpty ? parts[2] : "Unknown error"
            }
        }
        return (removed, failed)
    }

    // MARK: - Running

    /// Shows the password dialog and runs the script as administrator.
    @MainActor
    static func run(_ request: Request, appName: String) -> Outcome {
        let script = makeScript(request)
        let prompt = "Mac Apps Uninstaller needs your administrator password to remove \(appName) and its system files."
        let source = """
        do shell script "\(escapeForAppleScript(script))" with prompt "\(escapeForAppleScript(prompt))" \
        with administrator privileges without altering line endings
        """
        guard let appleScript = NSAppleScript(source: source) else {
            return .failed("Couldn't prepare the administrator request.")
        }
        var error: NSDictionary?
        let result = appleScript.executeAndReturnError(&error)
        if let error {
            if (error[NSAppleScript.errorNumber] as? Int) == -128 { return .cancelled }
            return .failed(error[NSAppleScript.errorMessage] as? String ?? "Unknown error")
        }
        let parsed = parse(result.stringValue ?? "")
        return .finished(removed: parsed.removed, failed: parsed.failed)
    }

    // MARK: - Quoting

    /// Single-quotes a value for the shell: it' s → 'it'\''s'.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
