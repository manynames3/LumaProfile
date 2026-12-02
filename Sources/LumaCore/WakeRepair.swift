@preconcurrency import ColorSync
import CoreGraphics
import Foundation

/// Repairs a display that macOS left black after waking.
///
/// Seen on a Mac mini with two external monitors: at wake macOS unplugs and
/// re-adds both, and if one is re-added while the reconfiguration is still in
/// progress, the wake fade-in never restores its calibration curve. The
/// display stays black (its loaded curve is all zeros) until its profile is
/// set again. `CGDisplayRestoreColorSyncSettings()` alone does not fix it;
/// choosing another profile and then the same one again does.
///
/// Callers must only check displays well after a wake has settled (the
/// wake-restorer agent waits 10–14 s): macOS's own fades are black for a few
/// seconds and must never be "repaired".
public enum WakeRepair {
    /// Every value of every channel must be at or below this for a display
    /// to count as stuck. A real calibration curve ends far above it.
    public static let stuckCeiling: Float = 0.02

    public static let systemSRGB = URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/sRGB Profile.icc")

    public struct Display: Hashable, Sendable {
        public let id: CGDirectDisplayID
        public let profile: URL
    }

    /// True when the whole loaded curve is black, not just its end.
    public static func isStuck(red: [Float], green: [Float], blue: [Float]) -> Bool {
        guard !red.isEmpty, red.count == green.count, red.count == blue.count else { return false }
        return (red + green + blue).allSatisfy { $0 <= stuckCeiling }
    }

    /// Online, awake displays whose loaded curve is entirely black while they
    /// use a LumaProfile profile with a safe calibration curve. Displays on
    /// any other profile are never touched.
    public static func stuckDisplays(
        profileDirectory: URL = ExistingProfileSecurity.profileDirectory
    ) -> [Display] {
        let root = profileDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).compactMap { id in
            guard CGDisplayIsActive(id) != 0, CGDisplayIsAsleep(id) == 0, isTableStuck(id),
                  let colorProfile = ColorSyncProfileCreateWithDisplayID(id)?.takeRetainedValue(),
                  let url = ColorSyncProfileGetURL(colorProfile, nil)?.takeUnretainedValue() as URL?,
                  url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root),
                  let data = try? Data(contentsOf: url),
                  (try? ICCProfileEditor.videoCardCurves(in: data)) != nil,
                  VideoCurveSafety.validate(data).isSafe
            else { return nil }
            return Display(id: id, profile: url)
        }
    }

    /// Re-applies the display's own profile. Returns the step that brought
    /// it back (1: set the same profile again; 2: sRGB for a moment, then the
    /// same profile — the fix that worked by hand), or nil if neither did.
    /// The display always ends on `display.profile`.
    public static func repair(_ display: Display, settle: TimeInterval = 1.5) -> Int? {
        _ = MacProfileInstaller.assign(display.profile, to: display.id)
        CGDisplayRestoreColorSyncSettings()
        Thread.sleep(forTimeInterval: settle)
        if !isTableStuck(display.id) { return 1 }

        _ = MacProfileInstaller.assign(systemSRGB, to: display.id)
        CGDisplayRestoreColorSyncSettings()
        Thread.sleep(forTimeInterval: 0.5)
        _ = MacProfileInstaller.assign(display.profile, to: display.id)
        CGDisplayRestoreColorSyncSettings()
        Thread.sleep(forTimeInterval: settle)
        return isTableStuck(display.id) ? nil : 2
    }

    static func isTableStuck(_ id: CGDirectDisplayID) -> Bool {
        var red = [CGGammaValue](repeating: 0, count: 1024), green = red, blue = red
        var samples: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, 1024, &red, &green, &blue, &samples) == .success,
              samples > 1 else { return false }
        let n = Int(samples)
        return isStuck(red: Array(red.prefix(n)), green: Array(green.prefix(n)), blue: Array(blue.prefix(n)))
    }
}
