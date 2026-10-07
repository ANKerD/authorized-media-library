import Foundation
import SwiftUI

struct MediaItem: Codable, Identifiable {
    let id: String
    let title: String
    let content_type: String
    let folder_id: String?
}

struct Playlist: Codable, Identifiable { let id: String; let name: String; let position: Int? }
struct Folder: Codable, Identifiable { let id: String; let name: String }
struct DownloadStatus {
    enum State: Equatable { case notDownloaded, queued, downloading, downloaded, failed }
    var state: State
    var downloaded: Int64 = 0
    var expected: Int64 = 0
}

private struct LibraryResponse: Codable { let media: [MediaItem]; let playlists: [Playlist]; let folders: [Folder] }
private struct SignedURL: Codable { let url: URL }
private struct PlaylistOrder: Encodable { let owner_id: String; let playlist_ids: [String] }
private struct PlaybackProgress: Codable { let seconds: Double }
private struct PlaybackProgressInput: Encodable { let owner_id: String; let seconds: Double }
private struct CachedFile: Codable { let id: String; let path: String; var accessedAt: Date; let size: Int64 }

@MainActor
final class MediaCache: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var items: [MediaItem] = []
    @Published var playlists: [Playlist] = []
    @Published var folders: [Folder] = []
    @Published var downloads: [String: DownloadStatus] = [:]
    @Published var status = ""
    private var apiBase = ""
    private var quotaBytes: Int64 = 1_024 * 1_024 * 1_024
    private let ownerID: String
    private var wifiSession: URLSession!
    private var cellularSession: URLSession!
    private let fm = FileManager.default
    private var files: [CachedFile] = []
    private let metadataKey = "authorized-media-cache"

    override init() {
        ownerID = UserDefaults.standard.string(forKey: "owner-id") ?? UUID().uuidString
        UserDefaults.standard.set(ownerID, forKey: "owner-id")
        super.init()
        let wifi = URLSessionConfiguration.background(withIdentifier: "com.example.authorized-media-library.wifi")
        wifi.allowsCellularAccess = false
        wifiSession = URLSession(configuration: wifi, delegate: self, delegateQueue: nil)
        let cellular = URLSessionConfiguration.background(withIdentifier: "com.example.authorized-media-library.cellular")
        cellular.allowsCellularAccess = true
        cellularSession = URLSession(configuration: cellular, delegate: self, delegateQueue: nil)
        files = (try? JSONDecoder().decode([CachedFile].self, from: UserDefaults.standard.data(forKey: metadataKey) ?? Data())) ?? []
        for file in files where fm.fileExists(atPath: file.path) { downloads[file.id] = DownloadStatus(state: .downloaded, downloaded: file.size, expected: file.size) }
        restoreDownloadStatus(from: wifiSession); restoreDownloadStatus(from: cellularSession)
    }

    func load(base: String, quotaMB: Int, syncOnWiFi: Bool) async {
        apiBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        quotaBytes = Int64(quotaMB) * 1_024 * 1_024
        do {
            let url = try endpoint("/api/library/\(ownerID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ownerID)")
            let (data, _) = try await URLSession.shared.data(from: url)
            let library = try JSONDecoder().decode(LibraryResponse.self, from: data)
            items = library.media; playlists = library.playlists; folders = library.folders
            status = "\(items.count) itens disponíveis"
            if syncOnWiFi { await download(items, allowsCellular: false) }
        } catch { status = "Não foi possível carregar: \(error.localizedDescription)" }
    }

    func download(_ item: MediaItem, allowsCellular: Bool) async {
        guard localURL(for: item) == nil, downloads[item.id]?.state != .queued, downloads[item.id]?.state != .downloading else { return }
        do {
            downloads[item.id] = DownloadStatus(state: .queued)
            let task = (allowsCellular ? cellularSession : wifiSession).downloadTask(with: try await signedURL(for: item))
            task.taskDescription = item.id
            downloads[item.id] = DownloadStatus(state: .downloading)
            task.resume()
        } catch { downloads[item.id] = DownloadStatus(state: .failed); status = "Não foi possível baixar \(item.title)" }
    }

    func download(_ items: [MediaItem], allowsCellular: Bool) async {
        for item in items { await download(item, allowsCellular: allowsCellular) }
    }

    func localURL(for item: MediaItem) -> URL? {
        guard let file = files.first(where: { $0.id == item.id }), fm.fileExists(atPath: file.path) else { return nil }
        return URL(fileURLWithPath: file.path)
    }

    func markPlayed(_ item: MediaItem) {
        guard let index = files.firstIndex(where: { $0.id == item.id }) else { return }
        files[index].accessedAt = .now; saveMetadata()
    }

    func downloadStatus(for item: MediaItem) -> DownloadStatus {
        localURL(for: item).map { _ in DownloadStatus(state: .downloaded) } ?? downloads[item.id] ?? DownloadStatus(state: .notDownloaded)
    }

    func resumePosition(for item: MediaItem) async throws -> Double {
        var components = URLComponents(url: try endpoint("/api/media/\(item.id)/progress"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "owner_id", value: ownerID)]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        return try JSONDecoder().decode(PlaybackProgress.self, from: data).seconds
    }

    func savePlaybackPosition(for item: MediaItem, seconds: Double) async {
        guard seconds.isFinite, seconds >= 0 else { return }
        do {
            var request = URLRequest(url: try endpoint("/api/media/\(item.id)/progress"))
            request.httpMethod = "PUT"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(PlaybackProgressInput(owner_id: ownerID, seconds: seconds))
            _ = try await URLSession.shared.data(for: request)
        } catch { status = "Não foi possível salvar o ponto de reprodução" }
    }

    func movePlaylists(from source: IndexSet, to destination: Int) {
        playlists.move(fromOffsets: source, toOffset: destination)
        Task { await savePlaylistOrder() }
    }

    private func savePlaylistOrder() async {
        do {
            let url = try endpoint("/api/playlists/order")
            let body = try JSONEncoder().encode(PlaylistOrder(owner_id: ownerID, playlist_ids: playlists.map(\.id)))
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"; request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = body
            _ = try await URLSession.shared.data(for: request)
            status = "Ordem das playlists salva"
        } catch { status = "Não foi possível salvar a ordem: \(error.localizedDescription)" }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor in downloads[id] = DownloadStatus(state: .downloading, downloaded: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo temporaryURL: URL) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor in
            do {
                let size = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
                try makeRoom(for: size)
                let destination = try cacheDirectory().appendingPathComponent(id)
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: temporaryURL, to: destination)
                files.removeAll { $0.id == id }
                files.append(CachedFile(id: id, path: destination.path, accessedAt: .now, size: size))
                downloads[id] = DownloadStatus(state: .downloaded, downloaded: size, expected: size)
                saveMetadata(); status = "Arquivo salvo offline"
            } catch { downloads[id] = DownloadStatus(state: .failed); status = "Sem espaço para salvar" }
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        Task { @MainActor in downloads[id] = DownloadStatus(state: .failed); status = "Download falhou: \(error.localizedDescription)" }
    }

    private func signedURL(for item: MediaItem) async throws -> URL {
        let url = try endpoint("/api/media/\(item.id)/signed-url")
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(SignedURL.self, from: data).url
    }

    private func restoreDownloadStatus(from session: URLSession) {
        session.getAllTasks { [weak self] tasks in Task { @MainActor in
            for task in tasks where task.state == .running || task.state == .suspended {
                if let id = task.taskDescription { self?.downloads[id] = DownloadStatus(state: .downloading) }
            }
        } }
    }

    private func endpoint(_ path: String) throws -> URL {
        guard let url = URL(string: apiBase + path), apiBase.hasPrefix("https://") || apiBase.hasPrefix("http://localhost") else { throw URLError(.badURL) }
        return url
    }
    private func cacheDirectory() throws -> URL {
        let url = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("AuthorizedMedia", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func makeRoom(for incoming: Int64) throws {
        var used = files.reduce(0) { $0 + $1.size }
        for file in files.sorted(by: { $0.accessedAt < $1.accessedAt }) where used + incoming > quotaBytes {
            try? fm.removeItem(atPath: file.path)
            files.removeAll { $0.id == file.id }; downloads[file.id] = DownloadStatus(state: .notDownloaded); used -= file.size
        }
        if incoming > quotaBytes { throw CocoaError(.fileWriteOutOfSpace) }
    }
    private func saveMetadata() { UserDefaults.standard.set(try? JSONEncoder().encode(files), forKey: metadataKey) }
}
