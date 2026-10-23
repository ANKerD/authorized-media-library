import SwiftUI
import Sparkle

@main
struct BjornDesktopApp: App {
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        WindowGroup { ContentView() }
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("Buscar atualizações…") { updater.checkForUpdates(nil) }
                }
            }
    }
}
