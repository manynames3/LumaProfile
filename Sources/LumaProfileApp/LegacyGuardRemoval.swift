import Foundation

/// LumaProfile 0.1.7–0.1.9 could install a background "black-screen guard"
/// (a LaunchAgent running this app with --display-guard). It switched display
/// profiles when a curve read black, including during macOS's normal fade to
/// black at display sleep, so it was removed in 0.1.10. This takes it off
/// the Mac for good; it is not a setting.
enum LegacyGuardRemoval {
    static let label = "com.lumaprofile.display-guard"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents/\(label).plist")
    }

    /// Returns true if an old guard was found and removed.
    @discardableResult
    static func run() -> Bool {
        let wasLoaded = launchctl(["print", "gui/\(getuid())/\(label)"]) == 0
        let hadPlist = FileManager.default.fileExists(atPath: plistURL.path)
        guard wasLoaded || hadPlist else { return false }
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
        return true
    }

    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
