import Foundation
import SwiftUI

struct MediaItem: Codable, Identifiable {
    let id: String
    let title: String
    let content_type: String
}

struct Playlist: Codable, Identifiable { let id: String; let name: String; let position: Int? }
private struct LibraryResponse: Codable { let media: [MediaItem]; let playlists: [Playlist] }
private struct SignedURL: Codable { let url: URL }
private struct PlaylistOrder: Encodable { let owner_id: String; let playlist_ids: [String] }
private struct PlaybackProgress: Codable { let seconds: Double }
private struct PlaybackProgressInput: Encodable { let owner_id: String; let seconds: Double }
private struct CachedFile: Codable { let id: String; let path: String; var accessedAt: Date; let size: Int64 }

@MainActor
final class MediaCache: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var items: [MediaItem] = []
    @Published var playlists: [Playlist] = []
    @Published var status = ""
    private var apiBase = ""
    private var quotaBytes: Int64 = 1_024 * 1_024 * 1_024
    private let ownerID: String
    private var session: URLSession!
    private let fm = FileManager.default
    private var files: [CachedFile] = []
    private let metadataKey = "authorized-media-cache"

    override init() {
        ownerID = UserDefaults.standard.string(forKey: "owner-id") ?? UUID().uuidString
        UserDefaults.standard.set(ownerID, forKey: "owner-id")
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: "com.example.authorized-media-library.downloads")
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        files = (try? JSONDecoder().decode([CachedFile].self, from: UserDefaults.standard.data(forKey: metadataKey) ?? Data())) ?? []
    }

    func load(base: String, quotaMB: Int) async {
        apiBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        quotaBytes = Int64(quotaMB) * 1_024 * 1_024
        do {
            let url = try endpoint("/api/library/\(ownerID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ownerID)")
            let (data, _) = try await URLSession.shared.data(from: url)
            let library = try JSONDecoder().decode(LibraryResponse.self, from: data)
            items = library.media
            playlists = library.playlists
            status = "\(items.count) itens disponíveis"
        } catch { status = "Não foi possível carregar: \(error.localizedDescription)" }
    }

    func sync(_ item: MediaItem) async {
        do {
            let signed = try await signedURL(for: item)
            let task = session.downloadTask(with: signed.url)
            task.taskDescription = item.id
            task.resume()
            status = "Sincronização iniciada: \(item.title)"
        } catch { status = "Não foi possível sincronizar: \(error.localizedDescription)" }
    }

    func signedURL(for item: MediaItem) async throws -> URL {
        let url = try endpoint("/api/media/\(item.id)/signed-url")
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(SignedURL.self, from: data).url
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

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo temporaryURL: URL) {
        Task { @MainActor in
            do {
                let size = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
                try makeRoom(for: size)
                let id = downloadTask.taskDescription ?? UUID().uuidString
                let destination = try cacheDirectory().appendingPathComponent(id)
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: temporaryURL, to: destination)
                files.removeAll { $0.id == id }
                files.append(CachedFile(id: id, path: destination.path, accessedAt: .now, size: size))
                saveMetadata()
                status = "Arquivo salvo offline"
            } catch { status = "Sem espaço para salvar: \(error.localizedDescription)" }
        }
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
            files.removeAll { $0.id == file.id }; used -= file.size
        }
        if incoming > quotaBytes { throw CocoaError(.fileWriteOutOfSpace) }
    }
    private func saveMetadata() { UserDefaults.standard.set(try? JSONEncoder().encode(files), forKey: metadataKey) }
}
