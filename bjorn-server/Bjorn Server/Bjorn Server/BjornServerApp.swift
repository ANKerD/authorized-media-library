import SwiftUI
import Foundation

enum BjornRuntime {
    static var directory: URL {
        let fileManager = FileManager.default
        let buildDirectory = Bundle.main.bundleURL.deletingLastPathComponent()
        if buildDirectory.lastPathComponent == "dist" {
            return buildDirectory.appendingPathComponent("bjorn-server/runtime", isDirectory: true)
        }
        let workspace = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("github/authorized-media-library", isDirectory: true)
        if fileManager.fileExists(atPath: workspace.appendingPathComponent(".git").path) {
            return workspace.appendingPathComponent("dist/bjorn-server/runtime", isDirectory: true)
        }
        return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bjorn Server/runtime", isDirectory: true)
    }
}

@main
struct BjornServerApp: App {
    init() {
        if CommandLine.arguments.contains("--daemon") { DaemonLauncher.run() }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
            .defaultSize(width: 1280, height: 820)
            .windowResizability(.contentSize)
    }
}

private enum DaemonLauncher {
    static func run() -> Never {
        let runtime = BjornRuntime.directory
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
