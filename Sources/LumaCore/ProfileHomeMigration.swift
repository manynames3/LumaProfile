@preconcurrency import ColorSync
import CoreGraphics
import Foundation

/// Moves profiles made by 0.1.12 and earlier out of
/// ~/Library/ColorSync/Profiles/LumaProfile (where they were also locked) into
/// ~/Library/ColorSync/Profiles as ordinary unlocked files, the way System
/// Settings and other calibration apps keep them. Runs at launch and does
/// nothing once the old folder is empty.
///
/// For each profile: copy it to the new folder (never over an existing file),
/// switch any display using the old file to the copy and read it back (if it
/// reads dark, switch back and keep the old file), then delete the old file.
/// Damaged profiles are quarantined first by `ExistingProfileSecurity`.
public enum ProfileHomeMigration {
    public struct Report: Sendable {
        public var moved: [URL] = []
        public var problems: [String] = []
    }

    @discardableResult
    public static func run(
        from legacy: URL = ExistingProfileSecurity.legacyProfileDirectory,
        to home: URL = ExistingProfileSecurity.profileDirectory,
        switchDisplays: Bool = true
    ) -> Report {
        let fileManager = FileManager.default
        var report = Report()
        guard let names = try? fileManager.contentsOfDirectory(atPath: legacy.path) else { return report }
        for name in names.sorted() where ["icc", "icm"].contains((name as NSString).pathExtension.lowercased()) {
            let old = legacy.appending(path: name)
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: old.path)
            let destination = Profile019Restore.uniqueURL(home.appending(path: newName(for: name)))
            do {
                try fileManager.copyItem(at: old, to: destination)
                try? fileManager.setAttributes([.immutable: false], ofItemAtPath: destination.path)
            } catch {
                report.problems.append("\(name): could not be copied (\(error.localizedDescription))")
                continue
            }
            if switchDisplays {
                for display in Profile019Restore.displays(using: old) {
                    let darkBefore = MacProfileInstaller.darkDisplayIDs()
                    guard MacProfileInstaller.assign(destination, to: display) else {
                        report.problems.append("\(name): a display could not be switched to the moved copy")
                        continue
                    }
                    CGDisplayRestoreColorSyncSettings()
                    if !Profile019Restore.waitUntilNotDark(display, ignoring: darkBefore) {
                        _ = MacProfileInstaller.assign(old, to: display)
                        CGDisplayRestoreColorSyncSettings()
                        report.problems.append("\(name): the moved copy darkened its screen, so the old file was kept")
                    }
                }
                if !Profile019Restore.displays(using: old).isEmpty {
                    try? fileManager.removeItem(at: destination)
                    continue
                }
            }
            try? fileManager.removeItem(at: old)
            report.moved.append(destination)
        }
        if (try? fileManager.contentsOfDirectory(atPath: legacy.path))?.allSatisfy({ $0 == ".DS_Store" }) == true {
            try? fileManager.removeItem(at: legacy)
        }
        return report
    }

    /// Drops 0.1.10's "-r<8 hex>" restore suffix, so the file keeps the
    /// "<name>-<8 hex>.icc" shape LumaProfile recognises as its own.
    static func newName(for name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        if let range = stem.range(of: #"-r[0-9A-Fa-f]{8}$"#, options: .regularExpression) {
            return "\(stem[..<range.lowerBound]).\(ext)"
        }
        return name
    }
}
