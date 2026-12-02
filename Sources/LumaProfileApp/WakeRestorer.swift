import AppKit
import CoreGraphics
import Foundation
import LumaCore

/// The wake restorer: a small background agent that waits for macOS to
/// report a wake, unlock or display change, lets things settle, and re-applies
/// a LumaProfile profile on any display macOS left black (see `WakeRepair`).
///
/// It never polls: it sleeps until a system notification arrives, takes three
/// readings 2 s apart starting 10 s after the last event (and again after
/// 60 s), and only acts on a display that is black on all three. Sleep
/// notifications cancel everything, so it never acts during macOS's fades.
/// It only ever re-applies the profile the display already uses.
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
    private var pending: [DispatchWorkItem] = []
    private var candidates: [Set<WakeRepair.Display>] = []
    private var attemptsThisWake: [CGDirectDisplayID: Int] = [:]
    private var recentAttempts: [Date] = []
    private var asleep = false
    private let log = WakeRestorerLog()

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.disarm() }
            }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            let reason = name.rawValue
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.arm(reason) }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.arm("unlocked") }
        }
        CGDisplayRegisterReconfigurationCallback({ _, flags, context in
            guard let context, !flags.contains(.beginConfigurationFlag) else { return }
            let restorer = Unmanaged<Restorer>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { restorer.displaysChanged() } }
        }, Unmanaged.passUnretained(self).toOpaque())
        log.write("started")
        arm("start")
    }

    private func disarm() {
        asleep = true
        pending.forEach { $0.cancel() }
        pending = []
    }

    /// Displays come and go while the Mac sleeps; only a change while awake
    /// restarts the wait. Waking itself is reported separately.
    func displaysChanged() {
        guard !asleep else { return }
        arm("display change")
    }

    /// Every event restarts the wait, so checks run only once things settle.
    fileprivate func arm(_ reason: String) {
        if asleep { attemptsThisWake = [:] }
        asleep = false
        pending.forEach { $0.cancel() }
        pending = []
        candidates = []
        for (round, start) in [10.0, 60.0].enumerated() {
            for sample in 0..<3 {
                let item = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.sample(round: round, index: sample) }
                }
                pending.append(item)
                DispatchQueue.main.asyncAfter(deadline: .now() + start + Double(sample) * 2, execute: item)
            }
        }
    }

    private func sample(round: Int, index: Int) {
        guard !asleep else { return }
        let stuck = Set(WakeRepair.stuckDisplays())
        if index == 0 { candidates = [stuck] } else { candidates.append(stuck) }
        guard index == 2 else { return }
        let confirmed = candidates.dropFirst().reduce(candidates.first ?? []) { $0.intersection($1) }
        for display in confirmed { repair(display) }
    }

    private func repair(_ display: WakeRepair.Display) {
        let now = Date()
        recentAttempts = recentAttempts.filter { now.timeIntervalSince($0) < 3600 }
        let name = display.profile.lastPathComponent
        guard attemptsThisWake[display.id, default: 0] < 3, recentAttempts.count < 6 else {
            log.write("display \(display.id) is black on \(name); repair limit reached, leaving it")
            return
        }
        attemptsThisWake[display.id, default: 0] += 1
        recentAttempts.append(now)
        log.write("display \(display.id) black after wake on \(name); re-applying it")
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
