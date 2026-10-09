import SwiftUI

@main
struct BjornServerApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .defaultSize(width: 720, height: 660)
            .windowResizability(.contentSize)
    }
}
