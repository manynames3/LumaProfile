import CoreGraphics
import Foundation
import LumaCore

/// The wake restorer: a small background agent that re-applies a LumaProfile
/// profile on any display macOS left black (see `WakeRepair`).
///
/// 0.1.11 waited for wake notifications and missed a blackout on 3 Dec 2026:
/// after a display-only wake at 14:31 both screens stayed black and nothing
/// was repaired until a later display change at 14:44. So it no longer depends
/// on notifications. Every 2 s it reads each awake display's loaded curve (a
/// few microseconds of work) and repairs a display only after it has read as
/// fully black for 3 checks in a row (4–6 s). macOS's own fades last about a
/// second, so a fade is never "repaired". It only ever re-applies the profile
/// the display already uses.
enum WakeRestorer {
    static let argument = "--wake-restorer"

    @MainActor static func runForever() -> Never {
        let restorer = Restorer()
        restorer.start()
        withExtendedLifetime(restorer) { RunLoop.main.run() }
        exit(0)
    }
}

@MainActor
private final class Restorer {
    static let interval: TimeInterval = 2
    static let checksBeforeRepair = 3

    private var stuckChecks: [CGDirectDisplayID: Int] = [:]
    private var attemptsSinceRecovery: [CGDirectDisplayID: Int] = [:]
    private var recentAttempts: [Date] = []
    private var timer: Timer?
    private let log = WakeRestorerLog()

    func start() {
        log.write("started (checks every \(Int(Self.interval)) s)")
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        let stuck = Dictionary(WakeRepair.stuckDisplays().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in stuckChecks.keys where stuck[id] == nil {
            log.write("display \(id) is showing a picture again")
            stuckChecks[id] = nil
            attemptsSinceRecovery[id] = nil
        }
        for (id, display) in stuck {
            let count = stuckChecks[id, default: 0] + 1
            stuckChecks[id] = count
            if count == 1 { log.write("display \(id) reads black on \(display.profile.lastPathComponent)") }
            if count >= Self.checksBeforeRepair, (count - Self.checksBeforeRepair) % 5 == 0 { repair(display) }
        }
    }

    private func repair(_ display: WakeRepair.Display) {
        let now = Date()
        recentAttempts = recentAttempts.filter { now.timeIntervalSince($0) < 3600 }
        let name = display.profile.lastPathComponent
        guard attemptsSinceRecovery[display.id, default: 0] < 3, recentAttempts.count < 12 else {
            log.write("display \(display.id) still black on \(name); repair limit reached, leaving it")
            return
        }
        attemptsSinceRecovery[display.id, default: 0] += 1
        recentAttempts.append(now)
        log.write("display \(display.id) black for \(Self.checksBeforeRepair) checks on \(name); re-applying it")
        if let step = WakeRepair.repair(display) {
            log.write("display \(display.id) repaired at step \(step)")
        } else {
            log.write("display \(display.id) still black after both steps")
        }
    }
}

private struct WakeRestorerLog {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/LumaProfile/wake-restorer.log")

    func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
