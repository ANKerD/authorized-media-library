import SwiftUI
import Sparkle
import Foundation
import Darwin
import Network

enum BjornRuntime {
    static var directory: URL {
        let fileManager = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("runtime"), fileManager.fileExists(atPath: bundled.path) {
            return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Bjorn Server/runtime", isDirectory: true)
        }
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

enum LibraryAuthorization {
    private static let bookmarkURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Bjorn Server/library.bookmark")
    private static var activeURL: URL?

    static func save(_ url: URL) throws {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        try FileManager.default.createDirectory(at: bookmarkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: bookmarkURL, options: .atomic)
        activate(url)
    }

    static func restore() throws {
        guard FileManager.default.fileExists(atPath: bookmarkURL.path) else { return }
        var stale = false
        let url = try URL(resolvingBookmarkData: Data(contentsOf: bookmarkURL), options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        activate(url)
        if stale { try save(url) }
    }

    private static func activate(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() || FileManager.default.isReadableFile(atPath: url.path) else { return }
        activeURL?.stopAccessingSecurityScopedResource()
        activeURL = url
    }
}

@main
struct BjornServerApp: App {
    @NSApplicationDelegateAdaptor(ServerAppDelegate.self) private var appDelegate
    private let networkPolicy = ServerNetworkPolicy()
    private let updater: SPUStandardUpdaterController
    init() {
        if CommandLine.arguments.contains("--daemon") { DaemonLauncher.run() }
        ServerInterface.acquire()
        updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: networkPolicy, userDriverDelegate: nil)
    }

    var body: some Scene {
        Window("Bjorn Server", id: "server") { ContentView() }
            .defaultSize(width: 1280, height: 820)
            .windowResizability(.contentSize)
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("Buscar atualizações…") { updater.checkForUpdates(nil) }
                }
            }
    }
}

private final class ServerAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

private final class ServerNetworkPolicy: NSObject, SPUUpdaterDelegate {
    private let monitor = NWPathMonitor()
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "bjorn.network-state"))
    private let stateURL: URL?
    private var blocked: Bool {
        let path = monitor.currentPath
        return path.status != .satisfied || path.isExpensive || path.isConstrained
    }

    init(stateURL: URL? = nil) {
        self.stateURL = stateURL
        super.init()
        monitor.pathUpdateHandler = { [weak self] _ in self?.writeState() }
        monitor.start(queue: DispatchQueue(label: "bjorn.network-path"))
        timer.schedule(deadline: .now(), repeating: 1)
        timer.setEventHandler { [weak self] in self?.writeState() }
        timer.resume()
    }

    private func writeState() {
        guard let stateURL else { return }
        // A fresh heartbeat prevents an orphaned daemon from trusting an old Wi-Fi state.
        let value: [String: Any] = ["blocked": blocked, "updated": Date().timeIntervalSince1970]
        if let data = try? JSONSerialization.data(withJSONObject: value) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if blocked {
            throw NSError(domain: "Bjorn Network", code: 1, userInfo: [NSLocalizedDescriptionKey: "Atualizações pausadas: rede tarifada, economia de dados ou conexão indisponível."])
        }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        request.allowsExpensiveNetworkAccess = false
        request.allowsConstrainedNetworkAccess = false
    }
}

private enum ServerInterface {
    // Keep the descriptor open: the OS releases ownership even after a crash.
    private static var descriptor: Int32 = -1
    private struct Owner: Codable {
        let pid: Int32
        let builtAt: TimeInterval
    }

    static func acquire() {
        do {
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Bjorn Server")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let lock = directory.appendingPathComponent("interface.lock")
            descriptor = Darwin.open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            let executable = Bundle.main.executableURL!
            let builtAt = try executable.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!.timeIntervalSince1970
            if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                // The incumbent records its build time before any bundle is updated in place.
                let deadline = Date().addingTimeInterval(3)
                while (try? JSONDecoder().decode(Owner.self, from: Data(contentsOf: lock))) == nil {
                    guard Date() < deadline else { throw CocoaError(.fileLocking) }
                    Thread.sleep(forTimeInterval: 0.05)
                }
                let owner = try JSONDecoder().decode(Owner.self, from: Data(contentsOf: lock))
                if let application = NSRunningApplication(processIdentifier: owner.pid), application.bundleIdentifier == Bundle.main.bundleIdentifier {
                    // Copies of the same bundle can differ in sub-second timestamp precision.
                    if builtAt <= owner.builtAt + 1 {
                        application.activate(options: [.activateAllWindows])
                        exit(0)
                    }
                    guard application.terminate() else { throw CocoaError(.fileLocking) }
                }
                while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                    guard Date() < deadline else { throw CocoaError(.fileLocking) }
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
            try JSONEncoder().encode(Owner(pid: getpid(), builtAt: builtAt)).write(to: lock)
            // Legacy builds do not hold our lock; close their windows, never the daemon.
            let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let windowOwners = Set(windows.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
            for application in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
                where application.processIdentifier != getpid() && application.activationPolicy == .regular && windowOwners.contains(application.processIdentifier) {
                application.terminate()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Não foi possível abrir uma única interface do Bjorn Server."
            alert.informativeText = error.localizedDescription
            alert.runModal()
            exit(1)
        }
    }
}

private enum DaemonLauncher {
    static func run() -> Never {
        let runtime = BjornRuntime.directory
        let stateURL = runtime.appendingPathComponent("network-state.json")
        try? FileManager.default.removeItem(at: stateURL)
        let networkPolicy = ServerNetworkPolicy(stateURL: stateURL)
        let bundledPython = runtime.appendingPathComponent("python/bin/python3")
        let python = FileManager.default.isExecutableFile(atPath: bundledPython.path) ? bundledPython : runtime.appendingPathComponent(".venv/bin/python")
        let daemon = runtime.appendingPathComponent("daemon.py")
        let process = Process()
        process.executableURL = python
        process.arguments = [daemon.path]
        process.currentDirectoryURL = runtime
        process.environment = ProcessInfo.processInfo.environment.merging([
            "PATH": runtime.appendingPathComponent("python/bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "PYTHONNOUSERSITE": "1",
            "BJORN_NETWORK_STATE": stateURL.path
        ], uniquingKeysWith: { _, new in new })
        do {
            // Keep the folder grant in the native parent for the lifetime of its child.
            do { try LibraryAuthorization.restore() }
            catch { fputs("Não foi possível restaurar a autorização da biblioteca: \(error.localizedDescription)\n", stderr) }
            try process.run()
            withExtendedLifetime(networkPolicy) { process.waitUntilExit() }
            exit(process.terminationStatus)
        } catch {
            exit(1)
        }
    }
}
