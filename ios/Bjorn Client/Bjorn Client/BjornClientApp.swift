import SwiftUI

@main
struct BjornMobileApp: App {
    var body: some Scene {
        WindowGroup {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            if #available(iOS 27, *) {
                ContentView().sceneAccessory { ExternalNonInteractiveAccessory { ExternalVideoScreen() } }
            } else {
                ContentView()
            }
            #else
            ContentView()
            #endif
        }
    }
}
