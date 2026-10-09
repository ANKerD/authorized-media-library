import SwiftUI

@main
struct BjornServerApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .defaultSize(width: 760, height: 760)
            .windowResizability(.contentSize)
    }
}
