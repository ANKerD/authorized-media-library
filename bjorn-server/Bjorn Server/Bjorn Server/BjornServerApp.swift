import SwiftUI
import Foundation

@main
struct BjornServerApp: App {
    init() {
        if CommandLine.arguments.contains("--daemon") { DaemonLauncher.run() }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
            .defaultSize(width: 760, height: 760)
            .windowResizability(.contentSize)
    }
}

private enum DaemonLauncher {
    static func run() -> Never {
        let runtime = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bjorn Server/runtime", isDirectory: true)
        let python = runtime.appendingPathComponent(".venv/bin/python")
        let daemon = runtime.appendingPathComponent("daemon.py")
        let process = Process()
        process.executableURL = python
        process.arguments = [daemon.path]
        process.currentDirectoryURL = runtime
        do {
            try process.run()
            process.waitUntilExit()
            exit(process.terminationStatus)
        } catch {
            exit(1)
        }
    }
}
