import Foundation
import SwiftUI
import Combine
import Network
import CryptoKit

struct MediaItem: Codable, Identifiable, Equatable {
    let id: String
    let server_id: String
    let title: String
    let content_type: String
    let folder_id: String?
    let sort_key: String
    let thumbnail_id: String?
    let size: Int64?
    var isAvailable: Bool?
    var missingFromServer: Bool? = nil
    var processing_state: String? = nil
    var processing_error: String? = nil
    var processing_retryable: Bool? = nil
    var revision: String? = nil
    var visual_languages: [String]? = nil
    var isReady: Bool { processing_state == nil || processing_state == "ready" }
}

struct Folder: Codable, Identifiable, Equatable { let id: String; let name: String; let parent_id: String?; let media_kind: String?; var server_id: String? = nil }
enum LibraryConnection: Equatable { case unknown, offline, local, web }
struct DownloadStatus: Equatable {
    enum State: Equatable { case notDownloaded, queued, downloading, downloaded, failed }
    var state: State
    var downloaded: Int64 = 0
    var expected: Int64 = 0
    var fractionCompleted: Double { expected > 0 ? min(1, max(0, Double(downloaded) / Double(expected))) : 0 }
}

struct LocalMediaStorage {
    var items: [String: Int64] = [:]
    var cache: Int64 = 0
    var temporary: Int64 = 0
    var untracked: Int64 = 0
    var other: Int64 = 0
    var complete = true
    var downloads: Int64 { items.values.reduce(0, +) }
    var total: Int64 { downloads + cache + temporary + untracked + other }
}

private struct LibraryResponse: Codable { let server_id: String; let media: [MediaItem]; var folders: [Folder]; var airplay_base: String? = nil; var library_name: String? = nil }
private struct ServerRoute { let base: String; let isRemote: Bool; let controlBase: String?; var airPlayBase: String? = nil }
private struct OrderRequest: Encodable { let folder_id: String?; let media_ids: [String] }
private struct PlaybackProgress: Codable { let seconds: Double }
private struct PlaybackProgressInput: Encodable { let owner_id: String; let seconds: Double }
private struct DeviceDownloads: Codable { let media_ids: [String]; let configured: Bool }
private struct DeviceDownloadsInput: Encodable { let owner_id: String; let media_ids: [String] }
private struct DownloadRequest { let item: MediaItem; let allowsCellular: Bool; var task: URLSessionDownloadTask? = nil }
private struct CachedFile: Codable { let id: String; let server_id: String?; let path: String; var accessedAt: Date; var completedAt: Date?; var size: Int64; var revision: String? = nil; var pendingRevision: String? = nil }

private enum SubtitleDelta {
    struct Plan: Decodable {
        let revision: String
        let base_sha256: String
        let sha256: String
        let size: Int64
        let operations: [Operation]
        struct Operation: Decodable { let copy: [Int64]?; let data: String? }
    }
    nonisolated static func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty { try Task.checkCancellation(); hash.update(data: block) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    nonisolated static func apply(_ plan: Plan, to sourceURL: URL, baseSize: Int64) throws -> URL? {
        guard plan.size > 0, plan.sha256.count == 64 else { throw URLError(.cannotDecodeContentData) }
        if plan.operations.isEmpty {
            guard plan.sha256 == plan.base_sha256, plan.size == baseSize else { throw URLError(.cannotDecodeContentData) }
            return nil
        }
        let available = try FileManager.default.attributesOfFileSystem(forPath: sourceURL.deletingLastPathComponent().path)[.systemFreeSize] as? NSNumber
        guard let available, available.int64Value >= plan.size else { throw CocoaError(.fileWriteOutOfSpace) }
        let outputURL = sourceURL.deletingLastPathComponent().appendingPathComponent(".subtitle-\(UUID().uuidString).mp4")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: outputURL) } }
        let source = try FileHandle(forReadingFrom: sourceURL), output = try FileHandle(forWritingTo: outputURL)
        defer { try? source.close(); try? output.close() }
        var hash = SHA256(), written: Int64 = 0
        func append(_ data: Data) throws {
            written += Int64(data.count)
            guard written <= plan.size else { throw URLError(.cannotDecodeContentData) }
            hash.update(data: data)
            try output.write(contentsOf: data)
        }
        for operation in plan.operations {
            try Task.checkCancellation()
            if let range = operation.copy {
                guard operation.data == nil, range.count == 2, range[0] >= 0, range[1] > 0, range[0] <= baseSize, range[1] <= baseSize - range[0] else { throw URLError(.cannotDecodeContentData) }
                try source.seek(toOffset: UInt64(range[0]))
                var remaining = range[1]
                while remaining > 0 {
                    try Task.checkCancellation()
                    guard let data = try source.read(upToCount: Int(min(remaining, 1_048_576))), !data.isEmpty else { throw URLError(.cannotDecodeContentData) }
                    try append(data); remaining -= Int64(data.count)
                }
            } else if let encoded = operation.data, let data = Data(base64Encoded: encoded) { try append(data) }
            else { throw URLError(.cannotDecodeContentData) }
        }
        guard written == plan.size, hash.finalize().map({ String(format: "%02x", $0) }).joined() == plan.sha256 else { throw URLError(.cannotDecodeContentData) }
        try output.synchronize()
        completed = true
        return outputURL
    }
}

private struct DiscoveredServer { let id: String; let endpoint: String }

private final class LocalNetworkPermission {
    static let shared = LocalNetworkPermission()
    private var browser: NWBrowser?

    func request() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_bjorn._tcp", domain: "local."), using: .tcp)
        self.browser = browser
        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.browser?.cancel()
            self?.browser = nil
        }
    }
}

@MainActor private final class LocalServerDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var continuation: CheckedContinuation<[DiscoveredServer], Never>?
    private var timeout: Task<Void, Never>?
    private var services: [NetService] = []
    private var endpoints: [String: String] = [:]

    func servers() async -> [DiscoveredServer] {
        LocalNetworkPermission.shared.request()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation; browser.delegate = self
                browser.searchForServices(ofType: "_bjorn._tcp.", inDomain: "local.")
                timeout = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { return }
                    self?.finish()
                }
            }
        } onCancel: { [weak self] in
            DispatchQueue.main.async { self?.finish() }
        }
    }

    func netServiceBrowser(_: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self; service.resolve(withTimeout: 2)
    }
    func netServiceDidResolveAddress(_ service: NetService) {
        let txt = NetService.dictionary(fromTXTRecord: service.txtRecordData() ?? Data())
        guard let data = txt["node_id"], let id = String(data: data, encoding: .utf8), !id.isEmpty, let host = service.hostName else { return }
        endpoints[id] = "http://\(host):\(service.port)"
    }
    func netService(_: NetService, didNotResolve errorDict: [String : NSNumber]) {}

    private func finish() {
        guard let continuation else { return }
        self.continuation = nil; timeout?.cancel(); timeout = nil; browser.stop()
        services.forEach { $0.stop() }; services.removeAll()
        continuation.resume(returning: endpoints.map { DiscoveredServer(id: $0.key, endpoint: $0.value) })
    }
}

@MainActor
final class MediaCache: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var items: [MediaItem] = [] { didSet { folderContentsCache.removeAll() } }
    @Published var folders: [Folder] = [] { didSet { folderContentsCache.removeAll() } }
    @Published var downloads: [String: DownloadStatus] = [:]
    @Published private(set) var watchedProgress: [String: Double] = [:]
    @Published private(set) var lastPlayed: [String: Double] = UserDefaults.standard.dictionary(forKey: "bjorn-last-played") as? [String: Double] ?? [:]
    @Published var status = ""
    @Published private(set) var isLoading = true
    @Published private(set) var connection: LibraryConnection = .unknown
    @Published private(set) var queuedDownloads: [MediaItem] = []
    @Published private(set) var wifiOnlyDownloads: Set<String> = []
    @Published private(set) var waitingForWiFi = true
    @Published private(set) var serverNames: [String: String] = UserDefaults.standard.dictionary(forKey: "bjorn-server-names") as? [String: String] ?? [:]
    @Published private(set) var connectedServerIDs: Set<String> = []
    @Published private(set) var visualTracks: [String: VisualSubtitleTrack] = [:]
    private var visualChecked: [String: Date] = [:]
    var serverIDs: [String] { Set(items.map(\.server_id)).union(serverNames.keys).sorted() }
    private var apiBase = ""
    private var homeBase = ""
    private var usingPrivateServer = false
    private var routes: [String: ServerRoute] = [:]
    private var quotaBytes: Int64?
    private var wifiSession: URLSession!
    private var cellularSession: URLSession!
    private let fm = FileManager.default
    private var files: [CachedFile] = []
    private var folderContentsCache: [String: [MediaItem]] = [:]
    private let metadataKey = "authorized-media-cache"
    private let itemsKey = "authorized-media-library-items"
    private let foldersKey = "authorized-media-library-folders"
    private let manuallyRemovedKey = "authorized-media-manually-removed"
    private let progressKey = "authorized-media-progress"
    private let playbackDurationKey = "authorized-media-playback-durations"
    private let desiredDownloadsKey = "authorized-media-desired-downloads"
    private let wifiOnlyDownloadsKey = "bjorn-wifi-only-downloads"
    private let networkMonitor = NWPathMonitor()
    private let dirtyDownloadsKey = "bjorn-pending-download-sync"
    private let pendingProgressKey = "bjorn-pending-progress"
    private let deviceID: String
    private var manuallyRemoved: Set<String> = []
    private var desiredDownloads: Set<String> = []
    private var dirtyDownloads: Set<String> = []
    private var downloadQueue: [DownloadRequest] = []
    private var downloadRetryAfter: [String: Date] = [:]
    private var libraryLoadID = UUID()
    private var activeDownloadIDs: Set<String> = []
    private var activeRequests: [String: DownloadRequest] = [:]
    private var subtitleSyncTask: Task<Void, Never>?
    private var visualSyncTask: Task<Void, Never>?
    private var subtitleAttempts: [String: Date] = [:]
    private var subtitleDigests: [String: (path: String, size: Int64, modified: Date, digest: String)] = [:]
    private let maxConcurrentDownloads = 6

    var activeDownloads: [MediaItem] { items.filter { activeDownloadIDs.contains($0.id) && downloads[$0.id]?.state == .downloading && localURL(for: $0) == nil } }
    var visibleItems: [MediaItem] { items }

    func folderContents(in folder: Folder) -> [MediaItem] {
        if let cached = folderContentsCache[folder.id] { return cached }
        var folderIDs = Set([folder.id]), pending = [folder.id]
        while let parentID = pending.popLast() {
            for child in folders where child.parent_id == parentID && folderIDs.insert(child.id).inserted {
                pending.append(child.id)
            }
        }
        let result = items.filter { $0.folder_id.map(folderIDs.contains) ?? false }
        folderContentsCache[folder.id] = result
        return result
    }

    override init() {
        deviceID = UserDefaults.standard.string(forKey: "authorized-media-device-id") ?? UUID().uuidString
        UserDefaults.standard.set(deviceID, forKey: "authorized-media-device-id")
        super.init()
        let wifi: URLSessionConfiguration
        let cellular: URLSessionConfiguration
        #if targetEnvironment(simulator)
        wifi = .default; cellular = .default
        #else
        wifi = URLSessionConfiguration.background(withIdentifier: "com.example.authorized-media-library.wifi")
        cellular = URLSessionConfiguration.background(withIdentifier: "com.example.authorized-media-library.cellular")
        #endif
        wifi.waitsForConnectivity = true
        wifi.allowsCellularAccess = false
        wifi.allowsExpensiveNetworkAccess = false
        wifi.allowsConstrainedNetworkAccess = false
        wifiSession = URLSession(configuration: wifi, delegate: self, delegateQueue: nil)
        cellular.allowsCellularAccess = true
        cellularSession = URLSession(configuration: cellular, delegate: self, delegateQueue: nil)
        files = (try? JSONDecoder().decode([CachedFile].self, from: UserDefaults.standard.data(forKey: metadataKey) ?? Data())) ?? []
        // iOS can change the sandbox's absolute path when updating the app.
        if let directory = try? cacheDirectory() {
            files = files.map { file in
                CachedFile(id: file.id, server_id: file.server_id, path: directory.appendingPathComponent(URL(fileURLWithPath: file.path).lastPathComponent).path, accessedAt: file.accessedAt, completedAt: file.completedAt, size: file.size, revision: file.revision, pendingRevision: file.pendingRevision)
            }
            saveMetadata()
        }
        items = (try? JSONDecoder().decode([MediaItem].self, from: UserDefaults.standard.data(forKey: itemsKey) ?? Data())) ?? []
        folders = (try? JSONDecoder().decode([Folder].self, from: UserDefaults.standard.data(forKey: foldersKey) ?? Data())) ?? []
        manuallyRemoved = Set(UserDefaults.standard.stringArray(forKey: manuallyRemovedKey) ?? [])
        desiredDownloads = Set(UserDefaults.standard.stringArray(forKey: desiredDownloadsKey) ?? [])
        wifiOnlyDownloads = Set(UserDefaults.standard.stringArray(forKey: wifiOnlyDownloadsKey) ?? [])
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let waiting = path.status != .satisfied || path.isExpensive || path.isConstrained || path.usesInterfaceType(.cellular)
            Task { @MainActor [weak self] in self?.waitingForWiFi = waiting }
        }
        networkMonitor.start(queue: DispatchQueue(label: "bjorn.download-network"))
        dirtyDownloads = Set(UserDefaults.standard.stringArray(forKey: dirtyDownloadsKey) ?? [])
        let positions = UserDefaults.standard.dictionary(forKey: progressKey) ?? [:]
        let durations = UserDefaults.standard.dictionary(forKey: playbackDurationKey) ?? [:]
        watchedProgress = Dictionary(uniqueKeysWithValues: positions.compactMap { id, seconds in
            guard let seconds = seconds as? Double, let duration = durations[id] as? Double, duration > 0 else { return nil }
            return (id, min(seconds / duration, 1))
        })
        for file in files where file.completedAt != nil { watchedProgress[file.id] = 1 }
        for file in files where fm.fileExists(atPath: file.path) { downloads[file.id] = DownloadStatus(state: .downloaded, downloaded: file.size, expected: file.size) }
        restoreDownloadStatus(from: wifiSession); restoreDownloadStatus(from: cellularSession)
    }

    func load(base: String, privateURLs: String, quotaMB: Int, syncOnWiFi: Bool, syncOnCellular: Bool) async -> Bool {
        let loadID = UUID()
        libraryLoadID = loadID
        if items.isEmpty && !isLoading { isLoading = true }
        defer { if libraryLoadID == loadID && isLoading { isLoading = false } }
        apiBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        quotaBytes = quotaMB > 0 ? Int64(quotaMB) * 1_024 * 1_024 : nil
        do {
            let discovered = await discoverLocalServers()
            var remembered = UserDefaults.standard.dictionary(forKey: "bjorn-local-servers") as? [String: String] ?? [:]
            let local = discovered + remembered.filter { id, _ in !discovered.contains { $0.id == id } }.map { DiscoveredServer(id: $0.key, endpoint: $0.value) }
            var catalogues: [LibraryResponse] = [], nextRoutes: [String: ServerRoute] = [:]
            #if os(macOS) || targetEnvironment(macCatalyst)
            let loopback = "http://127.0.0.1:8081"
            if let library = try? await fetchLibrary(at: loopback, isRemote: false) {
                catalogues.append(library)
                nextRoutes[library.server_id] = .init(base: loopback, isRemote: false, controlBase: loopback, airPlayBase: library.airplay_base)
            }
            #endif
            for server in local {
                if let library = try? await fetchLibrary(at: server.endpoint, isRemote: false), library.server_id == server.id, nextRoutes[library.server_id] == nil {
                    remembered[server.id] = server.endpoint
                    catalogues.append(library); nextRoutes[library.server_id] = .init(base: server.endpoint, isRemote: false, controlBase: server.endpoint, airPlayBase: library.airplay_base)
                }
            }
            UserDefaults.standard.set(remembered, forKey: "bjorn-local-servers")
            // A missed Bonjour advertisement must not discard a reachable server already in use.
            for (serverID, route) in routes where nextRoutes[serverID] == nil && !route.isRemote {
                for endpoint in Set([route.base, route.airPlayBase].compactMap { $0 }) {
                    if let library = try? await fetchLibrary(at: endpoint, isRemote: false), library.server_id == serverID {
                        catalogues.append(library)
                        nextRoutes[serverID] = .init(base: endpoint, isRemote: false, controlBase: endpoint, airPlayBase: library.airplay_base)
                        break
                    }
                }
            }
            for endpoint in (apiBase + "\n" + privateURLs).split(whereSeparator: { $0.isWhitespace || $0 == "," }).map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }) {
                guard let url = URL(string: endpoint), ["http", "https"].contains(url.scheme ?? ""), url.host != nil else { continue }
                if let library = try? await fetchLibrary(at: endpoint, isRemote: true), nextRoutes[library.server_id] == nil {
                    catalogues.append(library)
                    nextRoutes[library.server_id] = .init(base: endpoint, isRemote: true, controlBase: endpoint, airPlayBase: library.airplay_base)
                }
            }
            guard !Task.isCancelled, libraryLoadID == loadID else { return false }
            guard !catalogues.isEmpty else { throw URLError(.cannotFindHost) }
            let connected = Set(nextRoutes.keys)
            if connectedServerIDs != connected { connectedServerIDs = connected }
            routes = nextRoutes
            homeBase = nextRoutes.values.first?.base ?? ""; usingPrivateServer = nextRoutes.values.allSatisfy(\.isRemote)
            let library = LibraryResponse(server_id: "", media: catalogues.flatMap(\.media), folders: catalogues.flatMap(\.folders))
            if mergeServerLibrary(library, connectedServerIDs: connected) { saveLibrary() }
            if visualSyncTask == nil {
                visualSyncTask = Task {
                    defer { visualSyncTask = nil }
                    for item in items where localURL(for: item) != nil {
                        guard !Task.isCancelled else { return }
                        for language in item.visual_languages ?? [] {
                            guard !Task.isCancelled else { return }
                            _ = await visualSubtitles(for: item, language: language)
                        }
                    }
                }
            }
            syncSubtitleUpdates(allowsCellular: syncOnCellular)
            let nextConnection: LibraryConnection = usingPrivateServer ? .web : .local
            if connection != nextConnection { connection = nextConnection }
            let nextStatus = "\(library.media.count) itens disponíveis"
            if status != nextStatus { status = nextStatus }
            #if os(iOS)
            do {
                let previousEndpoint = try SharedImports.server()
                let preferred = UserDefaults.standard.string(forKey: "bjorn-import-server-id") ?? ""
                let importServerID = preferred.isEmpty
                    ? (nextRoutes.first(where: { $0.value.base == previousEndpoint })?.key ?? (nextRoutes.count == 1 ? nextRoutes.keys.first : nil))
                    : preferred
                if let serverID = importServerID, let route = nextRoutes[serverID] { _ = try SharedImports.server(route.base) }
                else { _ = try SharedImports.server("") }
                for var shared in try SharedImports.pending() {
                    if shared.serverID == nil {
                        shared.serverID = importServerID
                        try SharedImports.save(shared)
                    }
                    guard let serverID = shared.serverID, let route = nextRoutes[serverID], let url = URL(string: route.base + "/api/import") else { continue }
                    var request = URLRequest(url: url, timeoutInterval: 15)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    var payload: [String: Any] = ["id": shared.id, "url": shared.url, "media_kind": shared.media_kind ?? "video"]
                    if let height = shared.max_height { payload["max_height"] = height }
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    do {
                        let (data, response) = try await URLSession.shared.data(for: request)
                        let acknowledgement = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                        if (response as? HTTPURLResponse)?.statusCode == 202, let acceptedID = acknowledgement?["id"] as? String, acceptedID.caseInsensitiveCompare(shared.id) == .orderedSame { try SharedImports.remove(shared) }
                        else { status = "Link compartilhado pendente de envio ao servidor." }
                    } catch { status = "Link compartilhado salvo; aguardando conexão com o servidor." }
                }
            } catch { status = "Não foi possível acessar os links compartilhados: \(error.localizedDescription)" }
            #endif
            let previousDesired = desiredDownloads, previousDirty = dirtyDownloads
            for serverID in nextRoutes.keys {
                if dirtyDownloads.contains(serverID) { continue }
                if let serverDownloads = await fetchDesiredDownloads(for: serverID) {
                    if dirtyDownloads.contains(serverID) { continue }
                    if serverDownloads.configured { desiredDownloads.formUnion(serverDownloads.media_ids.filter { !manuallyRemoved.contains($0) }) }
                    let local = Set(items.filter { $0.server_id == serverID && desiredDownloads.contains($0.id) }.map(\.id))
                    if !serverDownloads.configured || local != Set(serverDownloads.media_ids) { dirtyDownloads.insert(serverID) }
                }
            }
            if desiredDownloads != previousDesired { UserDefaults.standard.set(Array(desiredDownloads), forKey: desiredDownloadsKey) }
            if dirtyDownloads != previousDirty { UserDefaults.standard.set(Array(dirtyDownloads), forKey: dirtyDownloadsKey) }
            await saveDesiredDownloadsToServer()
            let pending = Set(UserDefaults.standard.stringArray(forKey: pendingProgressKey) ?? [])
            for item in items where pending.contains(item.id) {
                let seconds = UserDefaults.standard.dictionary(forKey: progressKey)?[item.id] as? Double ?? 0
                await savePlaybackPosition(for: item, seconds: seconds)
            }
            if syncOnWiFi || syncOnCellular { syncDesiredDownloads(allowsCellular: syncOnCellular) }
            else { enqueue(items.filter { wifiOnlyDownloads.contains($0.id) }, allowsCellular: false) }
            startNextDownloads()
            return true
        } catch {
            guard !Task.isCancelled, libraryLoadID == loadID else { return false }
            connectedServerIDs = []; connection = .offline; status = "Não foi possível carregar: \(error.localizedDescription)"; return false
        }
    }

    private func discoverLocalServers() async -> [DiscoveredServer] {
        let discovery = LocalServerDiscovery()
        return await discovery.servers()
    }

    func download(_ item: MediaItem, allowsCellular: Bool, overrideManualRemoval: Bool = false, priority: Bool = false) async {
        guard item.isReady else { return }
        guard !manuallyRemoved.contains(item.id) || overrideManualRemoval else { return }
        if priority { downloadRetryAfter.removeValue(forKey: item.id) }
        if overrideManualRemoval { manuallyRemoved.remove(item.id); saveManualRemovals() }
        desiredDownloads.insert(item.id); saveDesiredDownloads()
        if allowsCellular {
            wifiOnlyDownloads.remove(item.id)
            UserDefaults.standard.set(Array(wifiOnlyDownloads), forKey: wifiOnlyDownloadsKey)
            if let request = activeRequests[item.id], !request.allowsCellular {
                activeRequests.removeValue(forKey: item.id); activeDownloadIDs.remove(item.id)
                request.task?.cancel(); downloads[item.id] = DownloadStatus(state: .queued)
            }
            if let index = downloadQueue.firstIndex(where: { $0.item.id == item.id && !$0.allowsCellular }) {
                downloadQueue.remove(at: index).task?.cancel()
            }
        }
        enqueue([item], allowsCellular: allowsCellular, priority: priority)
        await saveDesiredDownloadsToServer()
    }

    func reorder(_ mediaIDs: [String], folderID: String?) async {
        let original = items
        guard let serverID = items.first(where: { $0.id == mediaIDs.first })?.server_id else { return }
        let scoped = items.filter { $0.folder_id == folderID && $0.server_id == serverID }
        guard Set(mediaIDs) == Set(scoped.map(\.id)), mediaIDs.count == scoped.count, let url = endpointURL("/api/library/order", serverID: serverID) else { return }
        let reordered = Dictionary(uniqueKeysWithValues: scoped.map { ($0.id, $0) })
        var iterator = mediaIDs.makeIterator()
        items = items.map { $0.folder_id == folderID && $0.server_id == serverID ? reordered[iterator.next()!]! : $0 }
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(OrderRequest(folder_id: folderID, media_ids: mediaIDs))
            guard let response = try await URLSession.shared.data(for: request).1 as? HTTPURLResponse, response.statusCode == 200 else { throw URLError(.badServerResponse) }
        } catch { items = original; status = "Não foi possível salvar a ordem" }
    }

    func download(_ items: [MediaItem], allowsCellular: Bool) async {
        let available = items.filter { $0.isReady }
        guard !available.isEmpty else { return }
        manuallyRemoved.subtract(available.map(\.id)); saveManualRemovals()
        desiredDownloads.formUnion(available.map(\.id)); saveDesiredDownloads()
        if !allowsCellular {
            wifiOnlyDownloads.formUnion(available.filter { localURL(for: $0) == nil && downloads[$0.id]?.state != .downloading }.map(\.id))
            UserDefaults.standard.set(Array(wifiOnlyDownloads), forKey: wifiOnlyDownloadsKey)
        }
        enqueue(available, allowsCellular: allowsCellular)
        await saveDesiredDownloadsToServer()
    }

    func syncDesiredDownloads(allowsCellular: Bool) {
        let desired = items.filter { $0.isAvailable != false && desiredDownloads.contains($0.id) }
        enqueue(desired.filter { wifiOnlyDownloads.contains($0.id) }, allowsCellular: false)
        enqueue(desired.filter { !wifiOnlyDownloads.contains($0.id) }, allowsCellular: allowsCellular)
    }

    func storageUsage() async throws -> LocalMediaStorage {
        let media = try cacheDirectory()
        let tracked = files.map { (URL(fileURLWithPath: $0.path).lastPathComponent, $0.id) }
        return await Task.detached(priority: .utility) {
            Self.measureStorage(media: media, tracked: tracked)
        }.value
    }

    private nonisolated static func measureStorage(media: URL, tracked: [(String, String)]) -> LocalMediaStorage {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        func canonical(_ url: URL) -> URL {
            url.withUnsafeFileSystemRepresentation { path in
                guard let path, let resolved = realpath(path, nil) else { return url.standardizedFileURL }
                defer { free(resolved) }
                return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            }
        }
        let media = canonical(media)
        let names = Dictionary(tracked, uniquingKeysWith: { first, _ in first })
        var usage = LocalMediaStorage()
        func scan(_ root: URL, skipping: Set<String> = [], count: (URL, Int64) -> Void) {
            guard fm.fileExists(atPath: root.path) else { return }
            guard let entries = fm.enumerator(at: canonical(root), includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in
                usage.complete = false
                return true
            }) else { usage.complete = false; return }
            for case let file as URL in entries {
                if skipping.contains(file.path) {
                    entries.skipDescendants()
                    continue
                }
                guard let values = try? file.resourceValues(forKeys: keys) else { usage.complete = false; continue }
                guard values.isRegularFile == true else { continue }
                count(file, Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0))
            }
        }

        scan(media) { file, bytes in
            let name = file.lastPathComponent
            if file.deletingLastPathComponent().path == media.path, let id = names[name] {
                usage.items[id, default: 0] += bytes
            } else if name.contains(".visual."), file.pathExtension == "json" {
                usage.cache += bytes
            } else if name.hasPrefix(".subtitle-") || name.hasSuffix(".part") {
                usage.temporary += bytes
            } else {
                usage.untracked += bytes
            }
        }
        #if os(iOS)
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        if let cache { scan(cache) { _, bytes in usage.cache += bytes } }
        scan(fm.temporaryDirectory) { _, bytes in usage.temporary += bytes }
        let skipped = Set([media, cache].compactMap { $0.map { canonical($0).path } })
        for location in [FileManager.SearchPathDirectory.libraryDirectory, .documentDirectory] {
            if let directory = fm.urls(for: location, in: .userDomainMask).first {
                scan(directory, skipping: skipped) { _, bytes in usage.other += bytes }
            }
        }
        #else
        usage.cache += Int64(URLCache.shared.currentDiskUsage)
        scan(fm.temporaryDirectory) { file, bytes in
            if file.lastPathComponent.hasPrefix("bjorn-airplay-") || file.lastPathComponent.hasPrefix("bjorn-download-") { usage.temporary += bytes }
        }
        #endif
        return usage
    }

    func downloadBytes(for item: MediaItem) -> Int64? {
        guard let file = localURL(for: item),
              let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) else { return nil }
        return (values.totalFileAllocatedSize ?? values.fileSize).map(Int64.init)
    }

    func localURL(for item: MediaItem) -> URL? {
        guard let file = files.first(where: { $0.id == item.id }), file.size > 0,
              let actualSize = try? fm.attributesOfItem(atPath: file.path)[.size] as? Int64,
              actualSize == file.size || (item.revision != nil && file.pendingRevision == item.revision && actualSize == item.size) else { return nil }
        return URL(fileURLWithPath: file.path)
    }

    func localRevision(for item: MediaItem) -> String? {
        guard localURL(for: item) != nil else { return nil }
        return files.first(where: { $0.id == item.id })?.revision
    }

    func streamingURL(for item: MediaItem) throws -> URL {
        guard item.isReady else { throw URLError(.resourceUnavailable) }
        return try mediaURL(for: item)
    }
    func airPlayURL(for item: MediaItem) throws -> URL {
        guard item.isReady else { throw URLError(.resourceUnavailable) }
        let route = routes[item.server_id]
        // shortcut: remote AirPlay keeps MP4 until relay authentication supports HLS segments.
        if item.content_type.hasPrefix("video/"), !(route?.isRemote ?? usingPrivateServer),
           let url = URL(string: (route?.airPlayBase ?? route?.base ?? homeBase) + "/api/airplay/\(item.id)/index.m3u8"),
           ["http", "https"].contains(url.scheme), url.host != nil { return url }
        return try streamingURL(for: item)
    }
    func playbackURL(for item: MediaItem) -> URL? { localURL(for: item) ?? (try? streamingURL(for: item)) }

    struct NetworkTV: Decodable, Identifiable { let id: String; let name: String }

    func networkTVs(for item: MediaItem) async throws -> [NetworkTV] {
        guard let url = endpointURL("/api/tv", serverID: item.server_id) else { throw URLError(.notConnectedToInternet) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([NetworkTV].self, from: data)
    }

    struct NetworkTVStatus: Decodable { let state: String; let position: Double?; let duration: Double?; let resume_from_stop: Bool? }

    func networkTVStatus(_ device: String, item: MediaItem) async throws -> NetworkTVStatus {
        guard let url = endpointURL("/api/tv/status", serverID: item.server_id),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw URLError(.notConnectedToInternet) }
        components.queryItems = [URLQueryItem(name: "device_id", value: device)]
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: components.url!, timeoutInterval: 5))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(NetworkTVStatus.self, from: data)
    }

    func commandTV(_ action: String, device: String, item: MediaItem, position: Double = 0) async throws {
        guard let url = endpointURL("/api/tv", serverID: item.server_id) else { throw URLError(.notConnectedToInternet) }
        var request = URLRequest(url: url, timeoutInterval: action == "stop" ? 3 : action == "start" || action == "play" ? 240 : 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["device_id": device, "action": action, "media_id": item.id, "position": position])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
            throw NSError(domain: "Bjorn", code: 1, userInfo: [NSLocalizedDescriptionKey: detail ?? "A TV não confirmou o comando."])
        }
    }

    func requestSubtitles(for item: MediaItem, target: String, source: String, mode: String) async throws {
        guard let url = endpointURL("/api/media/\(item.id)/subtitles", serverID: item.server_id) else { throw URLError(.notConnectedToInternet) }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["target": target, "source": source, "mode": mode])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 202 else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
            throw NSError(domain: "Bjorn", code: 1, userInfo: [NSLocalizedDescriptionKey: detail ?? "O servidor não aceitou o pedido de legendas."])
        }
    }

    func subtitleStatus(for item: MediaItem) async throws -> SubtitleJobStatus {
        guard let url = endpointURL("/api/media/\(item.id)/subtitles", serverID: item.server_id) else { throw URLError(.notConnectedToInternet) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(SubtitleJobStatus.self, from: data)
    }

    func visualSubtitles(for item: MediaItem, language: String, refresh: Bool = false) async -> VisualSubtitleTrack? {
        guard language.range(of: "^[a-z]{2,3}$", options: .regularExpression) != nil, let local = try? cacheDirectory().appendingPathComponent(item.id + ".visual." + language + ".json") else { return nil }
        let key = item.id + ":" + language
        let current = items.first(where: { $0.id == item.id }) ?? item
        let revision = localURL(for: current) == nil ? current.revision : files.first(where: { $0.id == current.id })?.revision ?? current.revision
        if let track = visualTracks[key], track.source_revision != revision { visualTracks.removeValue(forKey: key) }
        if visualTracks[key] == nil {
            let saved = await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: local) else { return nil as VisualSubtitleTrack? }
                return try? JSONDecoder().decode(VisualSubtitleTrack.self, from: data)
            }.value
            guard !Task.isCancelled else { return visualTracks[key] }
            let latest = items.first(where: { $0.id == item.id }) ?? item
            let latestRevision = localURL(for: latest) == nil ? latest.revision : files.first(where: { $0.id == latest.id })?.revision ?? latest.revision
            guard latestRevision == revision else { return visualTracks[key] }
            if visualTracks[key] == nil, let saved, saved.source_revision == revision { visualTracks[key] = saved }
        }
        guard refresh || Date().timeIntervalSince(visualChecked[key] ?? .distantPast) > 60,
              let url = endpointURL("/api/media/\(item.id)/visual-subtitles/\(language)", serverID: item.server_id), connection != .offline else { return visualTracks[key] }
        visualChecked[key] = .now
        do {
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.allowsCellularAccess = UserDefaults.standard.bool(forKey: "sync-on-cellular")
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 16 * 1024 * 1024 else { return visualTracks[key] }
            let track = try await Task.detached(priority: .utility) { try JSONDecoder().decode(VisualSubtitleTrack.self, from: data) }.value
            guard track.version == 1, track.language == language, track.source_revision == revision, track.width > 0, track.height > 0,
                  track.width <= 32768, track.height <= 32768,
                  track.cues.allSatisfy({ $0.start >= 0 && $0.end > $0.start && $0.box.count == 4 && $0.box.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) }) else { return visualTracks[key] }
            try data.write(to: local, options: .atomic)
            visualTracks[key] = track
        } catch {
            if Task.isCancelled { visualChecked.removeValue(forKey: key) }
            return visualTracks[key]
        }
        return visualTracks[key]
    }

    func thumbnailURL(for item: MediaItem) -> URL? {
        if item.content_type.hasPrefix("video/"), var components = endpointURL("/api/media/\(item.id)/thumbnail", serverID: item.server_id).flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) {
            components.queryItems = [URLQueryItem(name: "revision", value: item.revision)]
            return components.url
        }
        return item.thumbnail_id.flatMap { endpointURL("/api/media/\($0)", serverID: item.server_id) }
    }
    func previewURL(for item: MediaItem) -> URL? { item.isReady ? localURL(for: item) ?? endpointURL("/api/media/\(item.id)", serverID: item.server_id) : nil }

    func markPlayed(_ item: MediaItem) {
        lastPlayed[item.id] = Date().timeIntervalSince1970
        UserDefaults.standard.set(lastPlayed, forKey: "bjorn-last-played")
        guard let index = files.firstIndex(where: { $0.id == item.id }) else { return }
        files[index].accessedAt = .now; saveMetadata()
    }

    func markCompleted(_ item: MediaItem, duration: Double? = nil) {
        if let duration, duration.isFinite, duration > 0 {
            var progress = UserDefaults.standard.dictionary(forKey: progressKey) ?? [:]
            progress[item.id] = duration
            UserDefaults.standard.set(progress, forKey: progressKey)
            var durations = UserDefaults.standard.dictionary(forKey: playbackDurationKey) ?? [:]
            durations[item.id] = duration
            UserDefaults.standard.set(durations, forKey: playbackDurationKey)
        }
        watchedProgress[item.id] = 1
        guard let index = files.firstIndex(where: { $0.id == item.id }) else { return }
        files[index].completedAt = .now; files[index].accessedAt = .now
        saveMetadata()
    }

    func removeDownload(_ item: MediaItem) {
        downloadRetryAfter.removeValue(forKey: item.id)
        manuallyRemoved.insert(item.id); saveManualRemovals()
        desiredDownloads.remove(item.id); saveDesiredDownloads()
        wifiOnlyDownloads.remove(item.id)
        UserDefaults.standard.set(Array(wifiOnlyDownloads), forKey: wifiOnlyDownloadsKey)
        Task { await saveDesiredDownloadsToServer() }
        downloadQueue.removeAll { $0.item.id == item.id }
        refreshQueuedDownloads()
        [wifiSession, cellularSession].forEach { session in session?.getAllTasks { tasks in tasks.filter { $0.taskDescription == item.id }.forEach { $0.cancel() } } }
        removeCachedFile(item.id); saveMetadata()
    }

    func cancelDownloads(_ items: [MediaItem]) {
        for item in items {
            switch downloadStatus(for: item).state {
            case .queued, .downloading: removeDownload(item)
            default: continue
            }
        }
    }

    func downloadStatus(for item: MediaItem) -> DownloadStatus {
        if localURL(for: item) != nil { return DownloadStatus(state: .downloaded) }
        let status = downloads[item.id] ?? DownloadStatus(state: .notDownloaded)
        return status.state == .downloaded ? DownloadStatus(state: .notDownloaded) : status
    }

    func prioritize(_ item: MediaItem) {
        if let index = downloadQueue.firstIndex(where: { $0.item.id == item.id }) {
            let request = downloadQueue.remove(at: index)
            downloadQueue.append(request)
            refreshQueuedDownloads()
            startPriorityDownload()
        }
        guard let task = activeRequests[item.id]?.task else { return }
        for request in activeRequests.values { request.task?.priority = URLSessionTask.defaultPriority }
        task.priority = URLSessionTask.highPriority
    }

    func resumePosition(for item: MediaItem) async -> Double {
        let local = UserDefaults.standard.dictionary(forKey: progressKey)?[item.id] as? Double ?? 0
        if UserDefaults.standard.stringArray(forKey: pendingProgressKey)?.contains(item.id) == true { return local }
        guard connection != .offline, let url = progressURL(for: item) else { return local }
        do {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "owner_id", value: item.server_id)]
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: components.url!, timeoutInterval: 2))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return local }
            if UserDefaults.standard.stringArray(forKey: pendingProgressKey)?.contains(item.id) == true { return UserDefaults.standard.dictionary(forKey: progressKey)?[item.id] as? Double ?? local }
            let seconds = try JSONDecoder().decode(PlaybackProgress.self, from: data).seconds
            var progress = UserDefaults.standard.dictionary(forKey: progressKey) ?? [:]
            progress[item.id] = seconds; UserDefaults.standard.set(progress, forKey: progressKey)
            if let duration = UserDefaults.standard.dictionary(forKey: playbackDurationKey)?[item.id] as? Double, duration > 0 {
                watchedProgress[item.id] = min(seconds / duration, 1)
            }
            return seconds
        } catch { return local }
    }

    func savePlaybackPosition(for item: MediaItem, seconds: Double, duration: Double? = nil) async {
        guard seconds.isFinite, seconds >= 0 else { return }
        var progress = UserDefaults.standard.dictionary(forKey: progressKey) ?? [:]
        let value = seconds
        progress[item.id] = value; UserDefaults.standard.set(progress, forKey: progressKey)
        var pending = Set(UserDefaults.standard.stringArray(forKey: pendingProgressKey) ?? [])
        pending.insert(item.id); UserDefaults.standard.set(Array(pending), forKey: pendingProgressKey)
        if let duration, duration.isFinite, duration > 0 {
            var durations = UserDefaults.standard.dictionary(forKey: playbackDurationKey) ?? [:]
            durations[item.id] = duration; UserDefaults.standard.set(durations, forKey: playbackDurationKey)
            watchedProgress[item.id] = min(value / duration, 1)
        }
        guard let url = progressURL(for: item) else { return }
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(PlaybackProgressInput(owner_id: item.server_id, seconds: value))
            guard (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode == 200 else { return }
            if (UserDefaults.standard.dictionary(forKey: progressKey)?[item.id] as? Double ?? 0) == value {
                var remaining = Set(UserDefaults.standard.stringArray(forKey: pendingProgressKey) ?? [])
                remaining.remove(item.id); UserDefaults.standard.set(Array(remaining), forKey: pendingProgressKey)
            }
        } catch { return }
    }

    func watchedProgress(for item: MediaItem) -> Double { watchedProgress[item.id] ?? 0 }
    var savedPositions: [String: Double] { UserDefaults.standard.dictionary(forKey: progressKey) as? [String: Double] ?? [:] }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor in
            guard activeRequests[id]?.task === downloadTask, downloads[id]?.state == .downloading else { return }
            downloads[id] = DownloadStatus(state: .downloading, downloaded: totalBytesWritten, expected: totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : downloads[id]?.expected ?? 0)
        }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo temporaryURL: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let stagedURL = FileManager.default.temporaryDirectory.appendingPathComponent("bjorn-download-\(UUID().uuidString)")
        do { try FileManager.default.moveItem(at: temporaryURL, to: stagedURL) }
        catch { Task { @MainActor in downloads[id] = DownloadStatus(state: .failed); status = "Não foi possível salvar o download" }; return }
        Task { @MainActor in
            defer { try? fm.removeItem(at: stagedURL) }
            guard activeRequests[id]?.task === downloadTask else { return }
            do {
                guard desiredDownloads.contains(id), !manuallyRemoved.contains(id) else { try? fm.removeItem(at: stagedURL); downloads[id] = DownloadStatus(state: .notDownloaded); return }
                let size = try stagedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
                guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200, size > 0 else { throw URLError(.badServerResponse) }
                let expected = response.value(forHTTPHeaderField: "x-bjorn-total-length").flatMap(Int64.init) ?? items.first(where: { $0.id == id })?.size ?? response.expectedContentLength
                guard expected <= 0 || size == expected else { throw URLError(.cannotDecodeContentData) }
                try makeRoom(for: size)
                var destination = try cacheDirectory().appendingPathComponent(cacheFilename(for: id))
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: stagedURL, to: destination)
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                try? destination.setResourceValues(resourceValues)
                files.removeAll { $0.id == id }
                files.append(CachedFile(id: id, server_id: items.first(where: { $0.id == id })?.server_id, path: destination.path, accessedAt: .now, completedAt: nil, size: size, revision: items.first(where: { $0.id == id })?.revision))
                downloads[id] = DownloadStatus(state: .downloaded, downloaded: size, expected: size)
                wifiOnlyDownloads.remove(id)
                UserDefaults.standard.set(Array(wifiOnlyDownloads), forKey: wifiOnlyDownloadsKey)
                saveMetadata(); status = "Arquivo salvo offline"
            } catch let error as CocoaError where error.code == .fileWriteOutOfSpace { downloads[id] = DownloadStatus(state: .failed); status = "Cota atingida — remova downloads antes de baixar outro arquivo" }
            catch { downloads[id] = DownloadStatus(state: .failed); status = "Download inválido: \(error.localizedDescription)" }
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        Task { @MainActor in
            guard activeRequests[id]?.task === task else { return }
            if let error {
                let networkError = error as? URLError
                if desiredDownloads.contains(id), let networkError,
                   [.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .timedOut, .dnsLookupFailed].contains(networkError.code),
                   var request = activeRequests[id] {
                    request.task = nil
                    downloadQueue.append(request)
                    downloadRetryAfter[id] = Date().addingTimeInterval(15)
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(15))
                        self.startNextDownloads()
                    }
                    refreshQueuedDownloads()
                    downloads[id] = DownloadStatus(state: .queued)
                    status = "Falha temporária no download — nova tentativa automática"
                } else {
                    downloads[id] = DownloadStatus(state: desiredDownloads.contains(id) ? .failed : .notDownloaded)
                    if desiredDownloads.contains(id) { status = "Download falhou: \(error.localizedDescription)" }
                }
            }
            activeDownloadIDs.remove(id)
            activeRequests.removeValue(forKey: id)
            startNextDownloads()
        }
    }

    private func enqueue(_ items: [MediaItem], allowsCellular: Bool, priority: Bool = false) {
        for item in items where item.isReady && localURL(for: item) == nil && downloads[item.id]?.state != .downloading {
            if let index = downloadQueue.firstIndex(where: { $0.item.id == item.id }) {
                if priority {
                    let request = downloadQueue.remove(at: index)
                    downloadQueue.append(request)
                }
                continue
            }
            downloads[item.id] = DownloadStatus(state: .queued)
            downloadQueue.append(DownloadRequest(item: item, allowsCellular: allowsCellular))
        }
        refreshQueuedDownloads()
        if priority, let item = items.last, downloadQueue.last?.item.id == item.id { startPriorityDownload() }
        else { startNextDownloads() }
    }

    private func startPriorityDownload() {
        guard connection != .offline, connection != .unknown, !downloadQueue.isEmpty else { return }
        if activeDownloadIDs.count >= maxConcurrentDownloads,
           let request = activeRequests.values.min(by: {
               (downloads[$0.item.id]?.downloaded ?? 0) < (downloads[$1.item.id]?.downloaded ?? 0)
           }), let task = request.task {
            task.suspend()
            activeDownloadIDs.remove(request.item.id)
            activeRequests.removeValue(forKey: request.item.id)
            downloadQueue.insert(request, at: 0)
            downloads[request.item.id]?.state = .queued
        }
        startNextDownloads()
    }

    private func refreshQueuedDownloads() {
        let next = downloadQueue.reversed().map(\.item)
        if queuedDownloads != next { queuedDownloads = next }
    }

    private func startNextDownloads() {
        guard connection != .offline, connection != .unknown else { return }
        while activeDownloadIDs.count < maxConcurrentDownloads,
              let index = downloadQueue.lastIndex(where: { request in
                  (downloadRetryAfter[request.item.id] ?? .distantPast) <= Date() && items.contains { $0.id == request.item.id && $0.isAvailable != false && $0.isReady }
              }) {
            var request = downloadQueue.remove(at: index)
            downloadRetryAfter.removeValue(forKey: request.item.id)
            refreshQueuedDownloads()
            if localURL(for: request.item) != nil { request.task?.cancel(); continue }
            do {
                let task: URLSessionDownloadTask
                if let suspended = request.task { task = suspended }
                else { task = (request.allowsCellular ? cellularSession : wifiSession).downloadTask(with: try mediaURL(for: request.item)) }
                request.task = task
                task.taskDescription = request.item.id
                activeDownloadIDs.insert(request.item.id)
                activeRequests[request.item.id] = request
                downloads[request.item.id] = DownloadStatus(state: .downloading, downloaded: downloads[request.item.id]?.downloaded ?? 0, expected: request.item.size ?? 0)
                task.resume()
            } catch {
                downloads[request.item.id] = DownloadStatus(state: .failed)
                status = "Não foi possível baixar \(request.item.title)"
            }
        }
    }

    private func mediaURL(for item: MediaItem) throws -> URL {
        guard let url = endpointURL("/api/media/\(item.id)", serverID: item.server_id) else { throw URLError(.badURL) }
        return url
    }

    private func fetchLibrary(at base: String, isRemote: Bool) async throws -> LibraryResponse {
        guard let components = URLComponents(string: base + "/api/library") else { throw URLError(.badURL) }
        #if DEBUG
        print("Bjorn discovery: requesting \(base); remote=\(isRemote)")
        defer { print("Bjorn discovery: finished \(base)") }
        #endif
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: components.url!, timeoutInterval: isRemote ? 10 : 3))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            var library = try await Task.detached(priority: .utility) { try JSONDecoder().decode(LibraryResponse.self, from: data) }.value
            guard !library.server_id.isEmpty, library.media.allSatisfy({ $0.server_id == library.server_id }) else { throw URLError(.badServerResponse) }
            library.folders = library.folders.map { folder in
                var folder = folder; folder.server_id = library.server_id; return folder
            }
            let name = library.library_name ?? serverNames[library.server_id] ?? library.server_id
            if serverNames[library.server_id] != name {
                serverNames[library.server_id] = name
                UserDefaults.standard.set(serverNames, forKey: "bjorn-server-names")
            }
            #if DEBUG
            print("Bjorn discovery: connected \(library.server_id); items=\(library.media.count)")
            #endif
            return library
        } catch {
            #if DEBUG
            print("Bjorn discovery: failed \(base): \(error)")
            #endif
            throw error
        }
    }

    private func endpointURL(_ path: String, serverID: String? = nil) -> URL? {
        let route = serverID.flatMap { routes[$0] }
        guard let components = URLComponents(string: (route?.base ?? homeBase) + path),
              ["http", "https"].contains(components.scheme), components.host != nil else { return nil }
        return components.url
    }

    private func progressURL(for item: MediaItem) -> URL? {
        guard let controlBase = routes[item.server_id]?.controlBase else { return nil }
        return URL(string: controlBase + "/api/media/\(item.id)/progress")
    }

    private func fetchDesiredDownloads(for serverID: String) async -> DeviceDownloads? {
        guard let url = desiredDownloadsURL(for: serverID) else { return nil }
        do {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "owner_id", value: serverID)]
            let (data, response) = try await URLSession.shared.data(from: components.url!)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(DeviceDownloads.self, from: data)
        } catch { return nil }
    }

    private func saveDesiredDownloadsToServer() async {
        for serverID in dirtyDownloads {
            guard let url = desiredDownloadsURL(for: serverID) else { continue }
            do {
                let ids = desiredDownloads.filter { id in items.first(where: { $0.id == id })?.server_id == serverID }.sorted()
                var request = URLRequest(url: url)
                request.httpMethod = "PUT"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(DeviceDownloadsInput(owner_id: serverID, media_ids: ids))
                guard (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode == 200 else { continue }
                if ids == desiredDownloads.filter({ id in items.first(where: { $0.id == id })?.server_id == serverID }).sorted() {
                    dirtyDownloads.remove(serverID)
                    UserDefaults.standard.set(Array(dirtyDownloads), forKey: dirtyDownloadsKey)
                }
            } catch { continue }
        }
    }

    private func desiredDownloadsURL(for serverID: String) -> URL? {
        guard let controlBase = routes[serverID]?.controlBase else { return nil }
        return URL(string: controlBase + "/api/devices/\(deviceID)/downloads")
    }

    private func restoreDownloadStatus(from session: URLSession) {
        session.getAllTasks { [weak self] tasks in Task { @MainActor in
            for task in tasks where task.state == .running || task.state == .suspended {
                if let self, let id = task.taskDescription,
                   let item = self.items.first(where: { $0.id == id }),
                   let task = task as? URLSessionDownloadTask {
                    if self.localURL(for: item) != nil { task.cancel(); continue }
                    let request = DownloadRequest(item: item, allowsCellular: session === self.cellularSession, task: task)
                    if task.state == .suspended {
                        self.downloadQueue.insert(request, at: 0)
                        self.downloads[id] = DownloadStatus(state: .queued)
                    } else {
                        self.downloads[id] = DownloadStatus(state: .downloading)
                        self.activeDownloadIDs.insert(id)
                        self.activeRequests[id] = request
                    }
                }
            }
            self?.startNextDownloads()
        } }
    }

    private func cacheDirectory() throws -> URL {
        var url = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("AuthorizedMedia", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? url.setResourceValues(resourceValues)
        return url
    }
    private func cacheFilename(for id: String) -> String {
        guard let ext = items.first(where: { $0.id == id }).map({ URL(fileURLWithPath: $0.sort_key).pathExtension }), !ext.isEmpty else { return id }
        return "\(id).\(ext)"
    }
    private func makeRoom(for incoming: Int64) throws {
        guard let quotaBytes, files.reduce(0, { $0 + $1.size }) + incoming > quotaBytes else { return }
        throw CocoaError(.fileWriteOutOfSpace)
    }
    func pauseLibraryWork() { subtitleSyncTask?.cancel(); visualSyncTask?.cancel() }

    private func syncSubtitleUpdates(allowsCellular: Bool) {
        var metadataChanged = false
        let pending = items.filter { item in
            guard item.isReady, item.isAvailable != false, item.content_type.hasPrefix("video/"), ["mp4", "mov", "m4v"].contains(URL(fileURLWithPath: item.sort_key).pathExtension.lowercased()), let revision = item.revision,
                  let index = files.firstIndex(where: { $0.id == item.id }), files[index].revision != revision,
                  !activeDownloadIDs.contains(item.id), fm.fileExists(atPath: files[index].path) else { return false }
            if files[index].pendingRevision != revision { files[index].pendingRevision = revision; metadataChanged = true }
            return Date().timeIntervalSince(subtitleAttempts[item.id] ?? .distantPast) > 60
        }
        if metadataChanged { saveMetadata() }
        guard subtitleSyncTask == nil, !pending.isEmpty else { return }
        subtitleSyncTask = Task { [weak self] in
            guard let self else { return }
            defer { subtitleSyncTask = nil }
            for item in pending {
                guard !Task.isCancelled else { return }
                guard let file = files.first(where: { $0.id == item.id }), let endpoint = endpointURL("/api/media/\(item.id)/subtitle-patch", serverID: item.server_id) else { continue }
                subtitleAttempts[item.id] = .now
                let local = URL(fileURLWithPath: file.path)
                do {
                    let sourceValues = try local.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    guard let sourceSize = sourceValues.fileSize.map(Int64.init), sourceSize == file.size || sourceSize == item.size else { throw URLError(.cannotDecodeContentData) }
                    let digest: String
                    if let modified = sourceValues.contentModificationDate, let cached = subtitleDigests[item.id],
                       cached.path == file.path, cached.size == sourceSize, cached.modified == modified {
                        digest = cached.digest
                    } else {
                        let hashing = Task.detached(priority: .utility) { try SubtitleDelta.digest(local) }
                        digest = try await withTaskCancellationHandler { try await hashing.value } onCancel: { hashing.cancel() }
                        let current = try local.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                        guard current.fileSize == sourceValues.fileSize, current.contentModificationDate == sourceValues.contentModificationDate else { continue }
                        if let modified = sourceValues.contentModificationDate { subtitleDigests[item.id] = (file.path, sourceSize, modified, digest) }
                    }
                    var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
                    components.queryItems = [URLQueryItem(name: "base", value: digest), URLQueryItem(name: "size", value: String(sourceSize))]
                    var request = URLRequest(url: components.url!, timeoutInterval: 300)
                    request.allowsCellularAccess = allowsCellular
                    let (data, response) = try await URLSession.shared.data(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 64 * 1024 * 1024 else { throw URLError(.badServerResponse) }
                    let plan = try await Task.detached(priority: .utility) { try JSONDecoder().decode(SubtitleDelta.Plan.self, from: data) }.value
                    guard plan.base_sha256 == digest, plan.revision == item.revision, plan.size == item.size else { throw URLError(.cannotDecodeContentData) }
                    try makeRoom(for: max(0, plan.size - file.size))
                    let applying = Task.detached(priority: .utility) { try SubtitleDelta.apply(plan, to: local, baseSize: sourceSize) }
                    let staged = try await withTaskCancellationHandler { try await applying.value } onCancel: { applying.cancel() }
                    defer { if let staged { try? fm.removeItem(at: staged) } }
                    guard let index = files.firstIndex(where: { $0.id == item.id && $0.path == file.path && $0.size == file.size }),
                          let currentValues = try? local.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), currentValues.fileSize == sourceValues.fileSize, currentValues.contentModificationDate == sourceValues.contentModificationDate else { continue }
                    if let staged { _ = try fm.replaceItemAt(local, withItemAt: staged) }
                    files[index].size = plan.size; files[index].revision = plan.revision; files[index].pendingRevision = nil
                    saveMetadata()
                    downloads[item.id] = DownloadStatus(state: .downloaded, downloaded: plan.size, expected: plan.size)
                    for language in item.visual_languages ?? [] { _ = await visualSubtitles(for: item, language: language, refresh: true) }
                } catch {
                    if Task.isCancelled { subtitleAttempts.removeValue(forKey: item.id); return }
                    status = "Não foi possível atualizar as legendas de \(item.title). O vídeo local foi preservado."
                }
            }
        }
    }

    private func mergeServerLibrary(_ library: LibraryResponse, connectedServerIDs: Set<String>) -> Bool {
        let availableIDs = Set(library.media.map(\.id))
        var available = library.media
        for index in available.indices { available[index].isAvailable = true; available[index].missingFromServer = false }
        let unavailable = items.filter { !availableIDs.contains($0.id) && (!connectedServerIDs.contains($0.server_id) || localURL(for: $0) != nil) }.map { item in
            var item = item
            item.isAvailable = false
            if connectedServerIDs.contains(item.server_id) { item.missingFromServer = true }
            return item
        }
        let folderIDs = Set(library.folders.map(\.id))
        var offlineFolderIDs = Set(unavailable.compactMap(\.folder_id))
        var pending = Array(offlineFolderIDs)
        while let id = pending.popLast() {
            if let parent = folders.first(where: { $0.id == id })?.parent_id,
               offlineFolderIDs.insert(parent).inserted { pending.append(parent) }
        }
        let nextItems = available + unavailable
        let nextFolders = library.folders + folders.filter { offlineFolderIDs.contains($0.id) && !folderIDs.contains($0.id) }
        let changed = items != nextItems || folders != nextFolders
        if items != nextItems { items = nextItems }
        if folders != nextFolders { folders = nextFolders }
        return changed
    }
    private func removeCachedFile(_ id: String) {
        if let file = files.first(where: { $0.id == id }) { try? fm.removeItem(atPath: file.path) }
        files.removeAll { $0.id == id }; downloads[id] = DownloadStatus(state: .notDownloaded)
    }
    private func saveMetadata() { UserDefaults.standard.set(try? JSONEncoder().encode(files), forKey: metadataKey) }
    private func saveLibrary() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: itemsKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: foldersKey)
    }
    private func saveManualRemovals() { UserDefaults.standard.set(Array(manuallyRemoved), forKey: manuallyRemovedKey) }
    private func saveDesiredDownloads() {
        UserDefaults.standard.set(Array(desiredDownloads), forKey: desiredDownloadsKey)
        dirtyDownloads.formUnion(items.map(\.server_id))
        UserDefaults.standard.set(Array(dirtyDownloads), forKey: dirtyDownloadsKey)
    }
}
