import SwiftUI

@main
enum LumaProfileLauncher {
    static func main() {
        // A LaunchAgent left by 0.1.7–0.1.9 still starts this binary with
        // --display-guard. Remove that agent and exit instead of opening the UI.
        if CommandLine.arguments.contains("--display-guard") {
            LegacyGuardRemoval.run()
            exit(0)
        }
        if CommandLine.arguments.contains(WakeRestorer.argument) {
            MainActor.assumeIsolated { WakeRestorer.runForever() }
        }
        MainActor.assumeIsolated {
            LumaProfileApp.main()
        }
    }
}

@MainActor
struct LumaProfileApp: App {
    @NSApplicationDelegateAdaptor(LumaProfileAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("LumaProfile", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
