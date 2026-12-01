@preconcurrency import ColorSync
import CoreGraphics
import Foundation

/// Launch-time clean-up after ArgyllCMS, plus the "black curve" test used to
/// reject damaged profiles.
///
/// Nothing here runs in the background or changes a display's profile
/// association. (Before 0.1.10 this type also watched displays and switched
/// profiles when a curve read black. That watcher mistook macOS's normal
/// fade-to-black at display sleep for a blackout and switched profiles on
/// sleeping displays, so it was removed.)
public enum DisplayCurveGuard {
    /// A healthy curve ends near 1.0. Even a strong calibration stays far above this.
    static let blackCeiling: Float = 0.05

    static func isBlack(red: [Float], green: [Float], blue: [Float]) -> Bool {
        guard !red.isEmpty, red.count == green.count, red.count == blue.count else { return false }
        return (red.max() ?? 0) < blackCeiling
            && (green.max() ?? 0) < blackCeiling
            && (blue.max() ?? 0) < blackCeiling
    }

    /// Puts back any display profile that ArgyllCMS's `dispwin` left swapped.
    ///
    /// `dispwin` renames a display's current profile to `<name>.orig`, writes a
    /// "Dispwin Temp" copy in its place, and renames the original back when it
    /// finishes. If it is interrupted, the original is left as `.orig`. This
    /// restores any `.orig` whose rename is more than a minute old and whose
    /// sibling is missing or is a "Dispwin Temp" copy. Returns restored paths.
    @discardableResult
    public static func restoreArgyllLeftovers(
        in roots: [URL] = defaultProfileRoots,
        now: Date = Date()
    ) -> [URL] {
        let fileManager = FileManager.default
        var restored: [URL] = []
        for root in roots {
            guard let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let backup as URL in walker where backup.pathExtension == "orig" {
                let original = backup.deletingPathExtension()
                guard ["icc", "icm"].contains(original.pathExtension.lowercased()) else { continue }
                var info = stat()
                guard stat(backup.path, &info) == 0 else { continue }
                let changed = Date(timeIntervalSince1970: TimeInterval(info.st_ctimespec.tv_sec))
                guard now.timeIntervalSince(changed) > 60 else { continue }
                if fileManager.fileExists(atPath: original.path) {
                    guard let data = try? Data(contentsOf: original),
                          data.range(of: Data("Dispwin Temp".utf8)) != nil else { continue }
                    try? fileManager.setAttributes([.immutable: false], ofItemAtPath: original.path)
                    guard (try? fileManager.removeItem(at: original)) != nil else { continue }
                }
                if (try? fileManager.moveItem(at: backup, to: original)) != nil {
                    restored.append(original)
                }
            }
        }
        if !restored.isEmpty { CGDisplayRestoreColorSyncSettings() }
        return restored
    }

    public static var defaultProfileRoots: [URL] {
        [FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/ColorSync/Profiles", directoryHint: .isDirectory)]
    }
}
