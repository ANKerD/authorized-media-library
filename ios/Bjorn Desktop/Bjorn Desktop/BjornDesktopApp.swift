import SwiftUI

final class DesktopAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    var stopPlayback: (() async -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let stopPlayback else { return .terminateNow }
        Task { @MainActor in
            await stopPlayback()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct BjornDesktopApp: App {
    @NSApplicationDelegateAdaptor(DesktopAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { ContentView().environmentObject(appDelegate) }
            .windowLevel(.normal)
    }
}
