import Foundation

/// Installs or removes the wake restorer's LaunchAgent. This is the only
/// background process LumaProfile runs (see `WakeRestorer`).
enum WakeRestorerAgent {
    static let label = "com.lumaprofile.wake-restorer"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents/\(label).plist")
    }

    /// Installs it, or restarts it on the new build after an update. Does nothing
    /// when run from a build folder or a mounted disk image.
    static func install() throws {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
              executable.path.contains(".app/Contents/MacOS/"),
              !executable.path.hasPrefix("/Volumes/")
        else { return }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable.path, WakeRestorer.argument],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Background",
            "LowPriorityIO": true,
            "ThrottleInterval": 30,
            // The build number makes the plist differ after every update, so the
            // running helper is restarted on the new code instead of kept alive.
            "EnvironmentVariables": ["LUMAPROFILE_BUILD": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        if (try? Data(contentsOf: plistURL)) == data, isLoaded { return }
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plistURL, options: .atomic)
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        let status = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
        guard status == 0 else {
            throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "launchctl bootstrap exited with \(status)."])
        }
    }

    static func uninstall() {
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    static var isLoaded: Bool { launchctl(["print", "gui/\(getuid())/\(label)"]) == 0 }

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
