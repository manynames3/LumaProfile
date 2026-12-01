@preconcurrency import ColorSync
import CoreGraphics
import Foundation

/// Undoes LumaProfile 0.1.9's profile conversion, once.
///
/// 0.1.9 rewrote installed profiles in place without their vcgt calibration
/// curve and kept each original in "Profiles Before Conversion". Those
/// rewritten profiles cannot move the white point on macOS and show blotchy,
/// yellow near-whites. For each kept original this:
///   1. checks it with `VideoCurveSafety` (an unsafe original is left alone),
///   2. installs it under a new name (never over a file macOS has loaded),
///   3. switches any active display that uses the 0.1.9 copy to it, and
///      reads the display back; if it reads dark, the 0.1.9 copy is put back,
///   4. moves the 0.1.9 copy and the kept original to
///      "Retired 0.1.9 Profiles", so this runs only once.
public enum Profile019Restore {
    public struct Report: Sendable {
        public var restored: [URL] = []
        public var problems: [String] = []
    }

    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/LumaProfile", directoryHint: .isDirectory)
    }

    public static var backupDirectory: URL {
        supportDirectory.appending(path: "Profiles Before Conversion", directoryHint: .isDirectory)
    }

    public static var retiredDirectory: URL {
        supportDirectory.appending(path: "Retired 0.1.9 Profiles", directoryHint: .isDirectory)
    }

    @discardableResult
    public static func run(
        backupDirectory: URL = backupDirectory,
        profileDirectory: URL = ExistingProfileSecurity.profileDirectory,
        retiredDirectory: URL = retiredDirectory,
        switchDisplays: Bool = true
    ) -> Report {
        let fileManager = FileManager.default
        var report = Report()
        guard let names = try? fileManager.contentsOfDirectory(atPath: backupDirectory.path) else { return report }
        for name in names.sorted() where ["icc", "icm"].contains((name as NSString).pathExtension.lowercased()) {
            let original = backupDirectory.appending(path: name)
            let converted = profileDirectory.appending(path: name)
            guard let data = try? Data(contentsOf: original) else {
                report.problems.append("\(name): the kept original could not be read")
                continue
            }
            guard VideoCurveSafety.validate(data).isSafe else {
                report.problems.append("\(name): the kept original failed the safety check")
                continue
            }
            let stem = (name as NSString).deletingPathExtension
            let restored = profileDirectory.appending(path: "\(stem)-r\(UUID().uuidString.prefix(8)).icc")
            do {
                try fileManager.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
                try data.write(to: restored, options: .withoutOverwriting)
                try? fileManager.setAttributes([.immutable: true], ofItemAtPath: restored.path)
            } catch {
                report.problems.append("\(name): could not be installed again (\(error.localizedDescription))")
                continue
            }
            if switchDisplays {
                for display in displays(using: converted) {
                    let darkBefore = MacProfileInstaller.darkDisplayIDs()
                    guard MacProfileInstaller.assign(restored, to: display) else {
                        report.problems.append("\(name): a display could not be switched back")
                        continue
                    }
                    CGDisplayRestoreColorSyncSettings()
                    if !waitUntilNotDark(display, ignoring: darkBefore) {
                        _ = MacProfileInstaller.assign(converted, to: display)
                        CGDisplayRestoreColorSyncSettings()
                        report.problems.append("\(name): the restored profile darkened its screen, so the 0.1.9 version was kept")
                    }
                }
            }
            if !displays(using: converted).isEmpty {
                // Still in use (switch failed or was undone): keep it in place.
                continue
            }
            try? fileManager.createDirectory(at: retiredDirectory, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: converted.path) {
                try? fileManager.setAttributes([.immutable: false], ofItemAtPath: converted.path)
                try? fileManager.moveItem(at: converted, to: uniqueURL(retiredDirectory.appending(path: "\(stem)-0.1.9-converted.icc")))
            }
            try? fileManager.moveItem(at: original, to: uniqueURL(retiredDirectory.appending(path: "\(stem)-original.icc")))
            report.restored.append(restored)
        }
        return report
    }

    private static func displays(using profile: URL) -> [CGDirectDisplayID] {
        let target = profile.resolvingSymlinksInPath().standardizedFileURL.path
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { id in
            guard let colorProfile = ColorSyncProfileCreateWithDisplayID(id)?.takeRetainedValue(),
                  let url = ColorSyncProfileGetURL(colorProfile, nil)?.takeUnretainedValue() as URL?
            else { return false }
            return url.resolvingSymlinksInPath().standardizedFileURL.path == target
        }
    }

    private static func waitUntilNotDark(_ display: CGDirectDisplayID, ignoring before: Set<CGDirectDisplayID>) -> Bool {
        for attempt in 0..<10 {
            if attempt > 0 { usleep(200_000) }
            if !MacProfileInstaller.darkDisplayIDs().subtracting(before).contains(display) { return true }
        }
        return false
    }

    private static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appending(path: "\(url.deletingPathExtension().lastPathComponent)-\(suffix).\(url.pathExtension)")
            suffix += 1
        }
        return candidate
    }
}
