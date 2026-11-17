import AppKit
import SwiftUI

private struct Configuration: Codable, Equatable {
    var root_path = ""
    var library_name = "Bjorn"
    var server_id = UUID().uuidString.lowercased()
    var chrome_profile = ""
    var lmstudio_model = ""
}

private struct Status: Decodable {
    let subtitles: SubtitleRuntime?
    let imports: [SharedImportJob]?
    let network_paused: Bool?
    let running: Bool
    let pid: Int?
    let download_status: String
    let download: DownloadState?
    let playlist_queue: [PlaylistJob]?
    let active_conversion: ActiveConversion?
    let config: SavedConfiguration
}

private struct ActiveConversion: Decodable, Equatable {
    let path: String
    let status: String
}

private struct SubtitleRuntime: Decodable, Equatable {
    var available = false
    var generation_available: Bool? = false
    var dependencies = false
    var models: [String] = []
    var status = "Desativado"
}

private struct SharedImportJob: Decodable, Identifiable, Equatable {
    let id: String
    let url: String
    let state: String
    let attempts: Int
    let error: String
    let processing_state: String?
}

private struct SavedConfiguration: Decodable {
    let lmstudio_model: String?
    let root_path: String
    let library_name: String
    let server_id: String
    let chrome_profile: String?
}

private struct DownloadState: Decodable, Equatable {
    let state: String
    let url: String
    let message: String
    let progress: Double?
    let folder: String?
    let playlist_index: Int?
    let playlist_count: Int?
    let completed_count: Int?
    let playlist_title: String?
    let item_title: String?
    let file_progress: Double?
    let logs: [String]?
    let items: [DownloadQueueItem]?
    let media_kind: String?
    let include_video: Bool?
}

private struct DownloadRequest: Encodable {
    let url: String
    let media_kind: String
    let include_video: Bool
    var max_height: Int? = nil
    var allow_metered_metadata = false
}

private struct ImportPreview: Decodable {
    let title: String
    let count: Int
    let resolutions: [Resolution]
    struct Resolution: Decodable, Identifiable {
        var id: Int { height }
        let height: Int
        let estimated_bytes: Int64?
        var label: String { "\(height)p · " + (estimated_bytes.map { "≈ " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "tamanho indisponível") }
    }
}

private struct DownloadQueueItem: Decodable, Identifiable, Equatable {
    let index: Int
    let title: String
    let state: String
    let progress: Double
    var id: Int { index }
}

private struct PlaylistJob: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let state: String
    let error: String
    let approved: Int
    let items: [PlaylistItem]
}

private struct PlaylistItem: Decodable, Identifiable, Equatable {
    let index: Int
    let title: String
    let state: String
    let progress: Double
    let approved: Int
    let error: String
    let retryable: Int
    let processing_state: String?
    var id: Int { index }
    var errorMessage: String {
        if error.localizedCaseInsensitiveContains("page needs to be reloaded") { return "O YouTube recusou este download. Tente novamente." }
        if error.localizedCaseInsensitiveContains("confirm you’re not a bot") || error.localizedCaseInsensitiveContains("confirm you're not a bot") { return "O YouTube exige verificação da conta ou da conexão para este vídeo." }
        return error
    }
}

private struct PlaylistSelection: Identifiable {
    let jobID: String
    let item: PlaylistItem
    var id: String { "\(jobID):\(item.index)" }
}

private struct ChromeProfile: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
}

private struct ChromeProfiles: Decodable { let profiles: [ChromeProfile] }
private struct OperationResult: Decodable { let path: String }
private struct TrashResult: Decodable { let paths: [String] }
private struct LibraryItem: Decodable, Identifiable, Equatable {
    let name: String
    let path: String
    let kind: String
    let size: Int64?
    let processing_state: String?
    var id: String { path }
    var isFolder: Bool { kind == "folder" }
}
private struct FolderNode: Decodable, Identifiable, Equatable {
    let name: String
    let path: String
    let children: [FolderNode]?
    var id: String { path }
}
private struct LibraryRequest: Encodable {
    let path: String
    let include_tree: Bool
}
private struct VisibleLibraryItem: Identifiable {
    let item: LibraryItem
    let depth: Int
    var id: String { item.path }
}
private struct LibraryState: Decodable {
    let items: [LibraryItem]
    let tree: [FolderNode]
}
private struct DiskAccess: Decodable { let granted: Bool }

@MainActor
private final class ServerModel: ObservableObject {
    @Published var configuration = Configuration()
    @Published var youtubeURL = UserDefaults.standard.string(forKey: "download-draft-url") ?? "" {
        didSet { UserDefaults.standard.set(youtubeURL, forKey: "download-draft-url") }
    }
    @Published var importPreview: ImportPreview?
    @Published var isLoadingPreview = false
    @Published var previewError: String?
    private var previewRequest = UUID()
    @Published var selectedHeight: Int?
    @Published var mediaKind = UserDefaults.standard.string(forKey: "download-draft-media-kind") ?? "video" {
        didSet { UserDefaults.standard.set(mediaKind, forKey: "download-draft-media-kind") }
    }
    @Published var includeVideo = false
    @Published var status = "Procurando o daemon local…"
    @Published var download: DownloadState?
    @Published var playlistQueue: [PlaylistJob] = []
    @Published var networkPaused = false
    @Published var sharedImports: [SharedImportJob] = []
    @Published var activeConversion: ActiveConversion?
    @Published var subtitles = SubtitleRuntime()
    @Published var chromeProfiles: [ChromeProfile] = []
    @Published var libraryItems: [LibraryItem] = []
    @Published var folderTree: [FolderNode] = []
    @Published var expandedFolders = Set<String>()
    @Published var folderContents: [String: [LibraryItem]] = [:]
    @Published var folderErrors: [String: String] = [:]
    @Published var selectedFolder = "."
    @Published var libraryError: String?
    @Published var diskAccess: Bool?
    @Published var isRunning = false
    @Published var isWorking = false
    @Published var error: String?

    private let baseURL = URL(string: "http://127.0.0.1:8082/api/admin")!
    private let runtimeFiles = ["daemon.py", "core.py", "subtitles.py", "requirements.txt", "requirements-subtitles.txt", "install-daemon.sh"]
    private let installedBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    init() {
        Task {
            do { try LibraryAuthorization.restore() }
            catch { self.error = "Autorize novamente a pasta da biblioteca: \(error.localizedDescription)" }
            let settings = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Bjorn Server/settings.json")
            if let data = try? Data(contentsOf: settings), let saved = try? JSONDecoder().decode(SavedConfiguration.self, from: data), !saved.root_path.isEmpty {
                configuration.root_path = saved.root_path
            }
            let runtime = BjornRuntime.directory
            let agent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/com.andisodantas.bjorn-server.plist")
            let outdated = runtimeFiles.contains { file in
                guard let source = Bundle.main.url(forResource: file, withExtension: nil),
                      let bundled = try? Data(contentsOf: source),
                      let installed = try? Data(contentsOf: runtime.appendingPathComponent(file)) else { return true }
                return bundled != installed
            }
            let previousBuild = try? String(contentsOf: runtime.appendingPathComponent("installed-build.txt"), encoding: .utf8)
            if outdated || previousBuild != installedBuild || !FileManager.default.fileExists(atPath: agent.path) { await install() }
            else { await refresh() }
        }
    }

    func refresh() async {
        do {
            let state: Status = try await request("status")
            networkPaused = state.network_paused == true
            playlistQueue = state.playlist_queue ?? []
            if isRunning != state.running { isRunning = state.running }
            var updatedConfiguration = configuration
            if !state.config.root_path.isEmpty {
                updatedConfiguration.root_path = state.config.root_path
                updatedConfiguration.library_name = state.config.library_name
                updatedConfiguration.server_id = state.config.server_id
                updatedConfiguration.chrome_profile = state.config.chrome_profile ?? ""
            }
            updatedConfiguration.lmstudio_model = state.config.lmstudio_model ?? ""
            if configuration.root_path != updatedConfiguration.root_path { diskAccess = nil }
            if configuration != updatedConfiguration { configuration = updatedConfiguration }
            await checkDiskAccess()
            if download != state.download { download = state.download }
            if sharedImports != (state.imports ?? []) { sharedImports = state.imports ?? [] }
            if activeConversion != state.active_conversion { activeConversion = state.active_conversion }
            if subtitles != (state.subtitles ?? SubtitleRuntime()) { subtitles = state.subtitles ?? SubtitleRuntime() }
            let updatedStatus = state.network_paused == true ? "Transferências pausadas: rede tarifada, economia de dados ou conexão indisponível." : state.download_status.isEmpty ? (state.running ? "Biblioteca online" : "Biblioteca parada") : state.download_status
            if status != updatedStatus { status = updatedStatus }
            let profiles: ChromeProfiles = try await request("chrome-profiles")
            if chromeProfiles != profiles.profiles { chromeProfiles = profiles.profiles }
            await refreshLibrary()
        } catch {
            guard !Task.isCancelled else { return }
            if status != "Daemon não instalado ou iniciando" { status = "Daemon não instalado ou iniciando" }
        }
    }

    func install() async {
        await work("Instalando daemon…") {
            let runtime = try runtimeDirectory()
            try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
            if let bundled = Bundle.main.resourceURL?.appendingPathComponent("runtime"), FileManager.default.fileExists(atPath: bundled.path) {
                // Runtime contains only replaceable code; user settings and media live elsewhere.
                try FileManager.default.removeItem(at: runtime)
                try FileManager.default.copyItem(at: bundled, to: runtime)
            }
            for file in runtimeFiles {
                guard let source = Bundle.main.url(forResource: file, withExtension: nil) else { throw NSError(domain: "Bjorn Server", code: 1, userInfo: [NSLocalizedDescriptionKey: "Recurso ausente: \(file)"]) }
                let target = runtime.appendingPathComponent(file)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: source, to: target)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [runtime.appendingPathComponent("install-daemon.sh").path]
            process.environment = ProcessInfo.processInfo.environment.merging(["BJORN_APP_EXECUTABLE": Bundle.main.executableURL?.path ?? ""], uniquingKeysWith: { _, new in new })
            let output = Pipe(); process.standardError = output; process.standardOutput = output
            try process.run(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw NSError(domain: "Bjorn Server", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Não foi possível instalar o daemon."]) }
            try installedBuild.write(to: runtime.appendingPathComponent("installed-build.txt"), atomically: true, encoding: .utf8)
        }
    }

    func saveConfiguration() async {
        await checkDiskAccess()
        guard diskAccess != false else {
            error = "Clique em Autorizar pasta e selecione a pasta da biblioteca. Se o macOS continuar bloqueando o daemon, confira Arquivos e Pastas nos Ajustes de Privacidade e Segurança."
            return
        }
        await work("Salvando biblioteca…") { let _: Status = try await request("config", method: "PUT", body: try JSONEncoder().encode(configuration)) }
    }
    func selectChromeProfile(_ profile: String) async {
        await work("Salvando perfil…") {
            let _: Status = try await request("chrome-profiles", method: "PUT", body: try JSONEncoder().encode(["profile": profile]))
        }
        if error != nil { await refresh() }
    }
    func restart() async { await work("Reiniciando daemon…") { let _: Restart = try await request("restart", method: "POST"); try await Task.sleep(for: .seconds(1)) } }
    func searchSubtitles(_ item: LibraryItem) async { await work("Solicitando legendas…") { let _: [String: Bool] = try await request("subtitles/search", method: "POST", body: try JSONEncoder().encode(["path": item.path])) } }
    func generateSubtitles(_ item: LibraryItem, target: String, source: String) async {
        await work("Solicitando geração de legenda · Beta…") {
            let _: [String: Bool] = try await request("subtitles/generate", method: "POST", body: try JSONEncoder().encode(["path": item.path, "target": target, "source": source]))
        }
    }
    var needsResolution: Bool {
        let url = URL(string: youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines))
        return mediaKind == "video" && url?.scheme != "magnet" && url?.pathExtension.lowercased() != "torrent"
    }
    var previewKey: String { "\(mediaKind)|\(youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines))" }
    var canDownload: Bool {
        !youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isWorking
    }
    func loadPreview() async {
        let key = previewKey, token = UUID(), url = youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        previewRequest = token
        importPreview = nil; selectedHeight = nil; previewError = nil
        isLoadingPreview = needsResolution && !url.isEmpty
        guard isLoadingPreview else { return }
        defer { if previewRequest == token { isLoadingPreview = false } }
        do {
            try await Task.sleep(for: .milliseconds(600))
            let preview: ImportPreview = try await request("imports/preview", method: "POST", body: try JSONEncoder().encode(["url": url]))
            try Task.checkCancellation()
            guard key == previewKey, previewRequest == token else { return }
            guard !preview.resolutions.isEmpty else { throw NSError(domain: "Bjorn Server", code: 1, userInfo: [NSLocalizedDescriptionKey: "Nenhuma resolução disponível para este link."]) }
            importPreview = preview
        } catch {
            guard !Task.isCancelled, key == previewKey, previewRequest == token else { return }
            previewError = "Resoluções indisponíveis. O download pode ser tentado na melhor qualidade. \(error.localizedDescription)"
        }
    }
    func download(allowMeteredMetadata: Bool = false) async {
        guard canDownload else {
            if needsResolution { previewError = "Informe uma URL para baixar." }
            return
        }
        let url = youtubeURL, kind = mediaKind, height = selectedHeight
        await work("Enviando para a fila…") {
            let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsed = URL(string: cleanURL)
            let isTorrent = parsed?.scheme == "magnet" || parsed?.pathExtension.lowercased() == "torrent"
            let payload = try JSONEncoder().encode(DownloadRequest(url: cleanURL, media_kind: kind, include_video: false, max_height: height, allow_metered_metadata: allowMeteredMetadata))
            if kind == "document" || isTorrent {
                let _: Status = try await request("download", method: "POST", body: payload)
            } else {
                let _: [String: String] = try await request("playlist-queue", method: "POST", body: payload)
            }
            if youtubeURL == url && mediaKind == kind { youtubeURL = "" }
        }
    }

    func downloadPlaylistItem(_ selection: PlaylistSelection, allowMetered: Bool) async {
        await work("Atualizando a fila…") {
            let _: [String: Bool] = try await request("playlist-queue/\(selection.jobID)/\(selection.item.index)/download", method: "POST", body: try JSONEncoder().encode(["allow_metered": allowMetered]))
        }
    }

    func retryPlaylistListing(_ jobID: String, allowMetered: Bool) async {
        await work("Atualizando a fila…") {
            let _: [String: Bool] = try await request("playlist-queue/\(jobID)/inspect", method: "POST", body: try JSONEncoder().encode(["allow_metered": allowMetered]))
        }
    }

    func retryFailedPlaylists() async {
        await work("Reenfileirando itens com falha…") {
            let _: [String: Int] = try await request("playlist-queue/retry-failed", method: "POST")
        }
    }

    func resumePlaylist(_ jobID: String) async {
        await work("Atualizando a fila…") {
            let _: [String: Bool] = try await request("playlist-queue/\(jobID)/resume", method: "POST")
        }
    }

    func retryShared(_ id: String) async {
        await work("Reenfileirando link…") { let _: [String: Bool] = try await request("imports/\(id)/retry", method: "POST") }
    }
    func clearSharedDLQ(_ id: String) async {
        await work("Removendo links com falha…") {
            let _: [String: Bool] = try await request("imports/\(id)", method: "DELETE")
        }
    }
    func showInFinder(_ path: String) {
        let url = URL(fileURLWithPath: configuration.root_path).appendingPathComponent(path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    func createFolder(named name: String) async {
        let path = selectedFolder == "." ? name : "\(selectedFolder)/\(name)"
        await work("Criando pasta…") { let _: OperationResult = try await request("folders", method: "POST", body: try JSONEncoder().encode(["path": path])) }
    }
    func move(_ source: String, to destination: String) async {
        let parent = source.split(separator: "/").dropLast().joined(separator: "/")
        guard (parent.isEmpty ? "." : parent) != destination else { return }
        await work("Movendo item…") { let _: OperationResult = try await request("move", method: "POST", body: try JSONEncoder().encode(["source": source, "destination_folder": destination])) }
    }
    func delete(_ items: [LibraryItem]) async {
        await work("Movendo \(items.count) itens para a Lixeira…") { let _: TrashResult = try await request("library", method: "DELETE", body: try JSONEncoder().encode(["paths": items.map(\.path)])) }
        if error != nil { await refreshLibrary() }
    }

    func rename(_ item: LibraryItem, to name: String) async {
        let parent = (item.path as NSString).deletingLastPathComponent
        await work("Renomeando arquivo…") {
            let _: OperationResult = try await request("move", method: "POST", body: try JSONEncoder().encode(["source": item.path, "destination_folder": parent.isEmpty ? "." : parent, "new_name": name]))
        }
    }

    func refreshLibrary() async {
        let path = selectedFolder
        do {
            let library: LibraryState = try await request("library", method: "POST", body: try JSONEncoder().encode(LibraryRequest(path: path, include_tree: true)))
            guard selectedFolder == path else { return }
            if libraryItems != library.items { libraryItems = library.items }
            if folderTree != library.tree { folderTree = library.tree }
            if libraryError != nil { libraryError = nil }
            for folder in expandedFolders { await refreshFolder(folder) }
        } catch {
            guard !Task.isCancelled else { return }
            if libraryError != error.localizedDescription { libraryError = error.localizedDescription }
        }
    }

    func refreshFolder(_ path: String) async {
        do {
            let result: LibraryState = try await request("library", method: "POST", body: try JSONEncoder().encode(LibraryRequest(path: path, include_tree: false)))
            guard expandedFolders.contains(path) else { return }
            if folderContents[path] != result.items { folderContents[path] = result.items }
            folderErrors[path] = nil
        } catch {
            guard !Task.isCancelled, expandedFolders.contains(path) else { return }
            folderErrors[path] = error.localizedDescription
        }
    }

    func checkDiskAccess() async {
        let path = configuration.root_path
        guard !path.isEmpty else { diskAccess = nil; return }
        do {
            let access: DiskAccess = try await request("access", method: "POST", body: try JSONEncoder().encode(["path": path]))
            guard configuration.root_path == path else { return }
            diskAccess = access.granted
        } catch {
            guard configuration.root_path == path else { return }
            diskAccess = nil
        }
    }

    private struct Restart: Decodable { let ok: Bool }

    private func work(_ message: String, operation: () async throws -> Void) async {
        error = nil; isWorking = true; status = message
        do { try await operation(); try? await Task.sleep(for: .milliseconds(650)); await refresh() }
        catch { self.error = error.localizedDescription }
        isWorking = false
    }

    private func request<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        if path == "imports/preview" { request.timeoutInterval = 180 }
        request.httpMethod = method
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard 200..<300 ~= response.statusCode else {
            let message = (try? JSONDecoder().decode(ErrorResponse.self, from: data).detail) ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            throw NSError(domain: "Bjorn Server", code: response.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func runtimeDirectory() throws -> URL {
        BjornRuntime.directory
    }

    private struct ErrorResponse: Decodable { let detail: String }
}

struct ContentView: View {
    @StateObject private var model = ServerModel()
    @AppStorage("completed-download-history-hidden") private var hidesCompletedDownload = false
    @State private var isCreatingFolder = false
    @State private var newFolderName = ""
    @State private var selectedItemPaths = Set<String>()
    @State private var itemsToDelete: [LibraryItem] = []
    @State private var itemToRename: LibraryItem?
    @State private var renamedFileName = ""
    @State private var folderSearch = ""
    @State private var dlqRemoval: String?
    @State private var subtitleVideo: LibraryItem?
    @State private var subtitleTarget = "pt"
    @State private var subtitleSource = "auto"
    @State private var confirmPlaylistListing = false
    @State private var pendingPlaylistListingID: String?
    @State private var pendingPlaylistItem: PlaylistSelection?
    @FocusState private var editingConfiguration: Bool

    private var filteredLibraryItems: [LibraryItem] {
        let query = folderSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? model.libraryItems : model.libraryItems.filter { $0.name.localizedStandardContains(query) }
    }

    private var visibleLibraryItems: [VisibleLibraryItem] {
        func flatten(_ items: [LibraryItem], depth: Int) -> [VisibleLibraryItem] {
            items.flatMap { item in
                [VisibleLibraryItem(item: item, depth: depth)] + (model.expandedFolders.contains(item.path) ? flatten(model.folderContents[item.path] ?? [], depth: depth + 1) : [])
            }
        }
        return flatten(filteredLibraryItems, depth: 0)
    }

    var body: some View {
        layout
        .alert("Bjorn Server", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(model.error ?? "") }
        .confirmationDialog("Consultar playlist pela rede atual?", isPresented: $confirmPlaylistListing, titleVisibility: .visible) {
            Button("Consultar e enfileirar") {
                if let id = pendingPlaylistListingID { Task { await model.retryPlaylistListing(id, allowMetered: true) } }
                else { Task { await model.download(allowMeteredMetadata: true) } }
                pendingPlaylistListingID = nil
            }
            Button("Cancelar", role: .cancel) { pendingPlaylistListingID = nil }
        } message: { Text("O Bjorn precisa acessar o link para listar os itens. Em rede tarifada, cada item só será baixado após sua confirmação.") }
        .confirmationDialog("Baixar pela rede atual?", isPresented: Binding(get: { pendingPlaylistItem != nil }, set: { if !$0 { pendingPlaylistItem = nil } }), titleVisibility: .visible) {
            Button("Baixar este item") {
                if let selection = pendingPlaylistItem { Task { await model.downloadPlaylistItem(selection, allowMetered: true) } }
                pendingPlaylistItem = nil
            }
            Button("Cancelar", role: .cancel) { pendingPlaylistItem = nil }
        } message: { Text("\(pendingPlaylistItem?.item.title ?? "Este item") será baixado pela rede atual, que pode ser tarifada ou restrita.") }
        .alert("Nova pasta", isPresented: $isCreatingFolder) {
            TextField("Nome", text: $newFolderName)
            Button("Cancelar", role: .cancel) { newFolderName = "" }
            Button("Criar") { Task { await model.createFolder(named: newFolderName); newFolderName = "" } }.disabled(newFolderName.isEmpty)
        } message: { Text("Será criada em \(model.selectedFolder == "." ? "Biblioteca" : model.selectedFolder).") }
        .alert("Renomear item", isPresented: Binding(get: { itemToRename != nil }, set: { if !$0 { itemToRename = nil } })) {
            TextField("Nome", text: $renamedFileName)
            Button("Cancelar", role: .cancel) { itemToRename = nil }
            Button("Renomear") {
                if let item = itemToRename { Task { await model.rename(item, to: renamedFileName) } }
                itemToRename = nil
            }.disabled(renamedFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text(itemToRename?.isFolder == true ? "Os arquivos dentro da pasta serão preservados." : "Mantenha a extensão do arquivo, como .mp4 ou .m4a.") }
        .confirmationDialog("Mover \(itemsToDelete.count) itens para a Lixeira?", isPresented: Binding(get: { !itemsToDelete.isEmpty }, set: { if !$0 { itemsToDelete = [] } })) {
            Button("Mover para a Lixeira", role: .destructive) {
                let items = itemsToDelete
                Task { await model.delete(items) }
                selectedItemPaths.removeAll(); itemsToDelete = []
            }
        } message: { Text("Os itens sairão da biblioteca. Você pode recuperá-los na Lixeira do macOS.") }
        .confirmationDialog(dlqRemoval == "dlq" ? "Remover todos os links com falha?" : "Remover este link com falha?", isPresented: Binding(get: { dlqRemoval != nil }, set: { if !$0 { dlqRemoval = nil } }), titleVisibility: .visible) {
            Button(dlqRemoval == "dlq" ? "Remover todas as falhas" : "Remover link", role: .destructive) {
                if let target = dlqRemoval { Task { await model.clearSharedDLQ(target) } }
                dlqRemoval = nil
            }
            Button("Cancelar", role: .cancel) { dlqRemoval = nil }
        } message: {
            Text("Remove apenas os registros com falha, sem apagar arquivos nem cancelar downloads. Esta ação não pode ser desfeita. Os links poderão ser enviados novamente.")
        }
        .onChange(of: model.selectedFolder) { _, _ in folderSearch = ""; selectedItemPaths.removeAll(); model.expandedFolders.removeAll(); model.folderContents.removeAll(); model.folderErrors.removeAll(); Task { await model.refreshLibrary() } }
        .onChange(of: folderSearch) { _, _ in selectedItemPaths.formIntersection(visibleLibraryItems.map(\.id)) }
        .onChange(of: editingConfiguration) { _, editing in
            if !editing { Task { await model.saveConfiguration() } }
        }
        .onChange(of: model.download?.state) { _, state in
            if state != "completed" { hidesCompletedDownload = false }
        }
    }

    private var layout: some View {
        HSplitView {
            ScrollView {
                libraryScreen
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(20)
            }
            .frame(minWidth: 660, idealWidth: 880, maxWidth: .infinity)
            ScrollView {
                setupScreen
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(20)
            }
            .frame(minWidth: 360, idealWidth: 400, maxWidth: 480)
            .background(.quaternary.opacity(0.3))
        }
        .frame(minWidth: 1060, minHeight: 720)
        .tint(.red)
        .sheet(item: $subtitleVideo) { item in subtitleSheet(item) }
    }

    private func subtitleSheet(_ item: LibraryItem) -> some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Gerar legenda").font(.title2.weight(.semibold))
                    Text("Beta").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 4).background(.orange.opacity(0.15), in: Capsule())
                }
                Text(item.name).lineLimit(2).foregroundStyle(.secondary)
                Form {
                    Picker("Idioma do áudio", selection: $subtitleSource) {
                        Text("Detectar automaticamente").tag("auto")
                        Text("Português").tag("pt")
                        Text("Inglês").tag("en")
                        Text("Francês").tag("fr")
                        Text("Japonês").tag("ja")
                        Text("Chinês").tag("zh")
                        Text("Coreano").tag("ko")
                    }
                    Picker("Gerar legenda em", selection: $subtitleTarget) {
                        Text("Português").tag("pt")
                        Text("Inglês").tag("en")
                    }
                }
                Text("Analisa a primeira trilha de áudio, não as imagens. Gera um arquivo SRT e embute uma nova faixa sem remover legendas existentes. Pode errar falas, tradução e tempos.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Transcreve o áudio no idioma original e traduz o texto para o idioma escolhido. LM Studio é necessário apenas quando os idiomas forem diferentes. O primeiro uso baixa o modelo Whisper small (cerca de 500 MB).")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancelar", role: .cancel) { subtitleVideo = nil }.keyboardShortcut(.cancelAction)
                    Button("Gerar legenda") {
                        let target = subtitleTarget, source = subtitleSource
                        subtitleVideo = nil
                        Task { await model.generateSubtitles(item, target: target, source: source) }
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 500)
    }

    private var setupScreen: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Servidor").font(.title2.bold())
                Spacer()
                Label(model.isRunning ? "Online" : "Parado", systemImage: model.isRunning ? "checkmark.circle.fill" : "pause.circle")
                    .foregroundStyle(model.isRunning ? .green : .secondary)
            }

            diskAccessStep

            VStack(alignment: .leading, spacing: 8) {
                Text("Pasta de mídia").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        TextField("Escolha uma pasta", text: $model.configuration.root_path)
                            .focused($editingConfiguration)
                        Button("Escolher") { chooseFolder() }
                    }
                Text("Nome da biblioteca").font(.caption).foregroundStyle(.secondary)
                TextField("Nome da biblioteca", text: $model.configuration.library_name)
                    .focused($editingConfiguration)
                Text("ID do servidor").font(.caption).foregroundStyle(.secondary)
                TextField("ID do servidor", text: $model.configuration.server_id)
                    .focused($editingConfiguration)
                Text("Acesso remoto pelo Tailscale. Configure o endereço privado deste Mac nos clientes.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Perfil do Chrome", selection: Binding(get: { model.configuration.chrome_profile }, set: { profile in
                    model.configuration.chrome_profile = profile
                    Task { await model.selectChromeProfile(profile) }
                })) {
                    Text("Sem login").tag("")
                    ForEach(model.chromeProfiles) { profile in Text(profile.name).tag(profile.id) }
                }
                .disabled(model.isWorking)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { editingConfiguration = false }

            DisclosureGroup("Legendas locais · opcional") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Modelo LM Studio", selection: Binding(get: { model.configuration.lmstudio_model }, set: { name in
                        model.configuration.lmstudio_model = name
                        Task { await model.saveConfiguration() }
                    })) {
                        if !model.subtitles.models.contains(model.configuration.lmstudio_model) { Text(model.configuration.lmstudio_model.isEmpty ? "Selecione um modelo" : model.configuration.lmstudio_model).tag(model.configuration.lmstudio_model) }
                        ForEach(model.subtitles.models, id: \.self) { Text($0).tag($0) }
                    }.disabled(model.subtitles.models.isEmpty || model.isWorking)
                    Text(model.subtitles.status)
                        .font(.caption).foregroundStyle(.secondary)
                    if !model.subtitles.available {
                        Text("Busca indisponível: verifique LM Studio e requirements-subtitles.txt.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Label("Geração de legendas · Beta", systemImage: "waveform")
                        .font(.subheadline.weight(.semibold))
                    Text(model.subtitles.generation_available == true ? "Clique com o botão direito no vídeo → Gerar legenda · Beta. Não é necessário buscar legendas externas antes." : "Geração indisponível: instale requirements-subtitles.txt no runtime.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Para buscar, clique com o botão direito em um vídeo e escolha Buscar legendas. Português e inglês são sincronizados e embutidos no arquivo; o original é preservado.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 8)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                Button("Reiniciar daemon") { Task { await model.restart() } }
                Spacer()
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }.help("Atualizar estado")
                }
            }
            Text("O daemon inicia no login. Para operação persistente, prefira uma pasta fora de Documentos; o macOS pode limitar processos em segundo plano nessa área.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var libraryScreen: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Biblioteca").font(.title2.bold())

            VStack(alignment: .leading, spacing: 10) {
                Text("Adicionar conteúdo").font(.headline)
                Picker("Tipo de mídia", selection: $model.mediaKind) {
                    Text("Vídeo").tag("video")
                    Text("Música").tag("music")
                    Text("Podcast").tag("podcast")
                    Text("Arquivo / documento").tag("document")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Vídeo salva imagem e áudio. Música e podcast salvam apenas áudio. Documentos abrem no leitor externo.")
                Text(model.mediaKind == "document" ? "Link do arquivo" : "Link para baixar")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 12) {
                    TextField(model.mediaKind == "document" ? "URL direta do arquivo PDF, EPUB, CBZ, CBR ou TXT" : "URL HTTP/HTTPS, Google Drive ou magnet", text: $model.youtubeURL)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .padding(8)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
                    Button(model.mediaKind == "document" ? "Baixar" : "Enfileirar") {
                        let url = URL(string: model.youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines))
                        let isTorrent = url?.scheme == "magnet" || url?.pathExtension.lowercased() == "torrent"
                        if model.networkPaused && model.mediaKind != "document" && !isTorrent { pendingPlaylistListingID = nil; confirmPlaylistListing = true }
                        else { Task { await model.download() } }
                    }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canDownload)
                }
                if model.needsResolution && !model.youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if model.isLoadingPreview {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Consultando resoluções e tamanho estimado…").foregroundStyle(.secondary)
                        }.accessibilityElement(children: .combine)
                    } else if let error = model.previewError {
                        HStack(alignment: .top) {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                            Spacer()
                            Button("Tentar novamente") { Task { await model.loadPreview() } }
                        }
                    }
                }
                if let preview = model.importPreview, model.needsResolution {
                    Text("\(preview.title) · \(preview.count) item(ns)").font(.caption)
                    Text("Resolução opcional; sem escolha, usa a melhor qualidade disponível.").font(.subheadline.weight(.semibold))
                    Picker("Resolução", selection: $model.selectedHeight) {
                        Text("Melhor qualidade disponível").tag(nil as Int?)
                        ForEach(preview.resolutions) { option in Text(option.label).tag(Optional(option.height)) }
                    }
                    Text("Tamanho estimado; pode variar após o processamento.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .task(id: model.previewKey) { await model.loadPreview() }
            .textFieldStyle(.roundedBorder)

            Text("Arquivos").font(.headline)
            if let conversion = model.activeConversion {
                HStack(alignment: .top, spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(conversion.status).font(.subheadline)
                        Text(conversion.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            libraryBrowser

            if !model.playlistQueue.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Fila de playlists").font(.headline)
                        Spacer()
                        if model.playlistQueue.contains(where: { $0.state == "failed" || $0.items.contains { $0.state == "failed" && $0.retryable == 1 } }) {
                            Button("Tentar todas novamente") { Task { await model.retryFailedPlaylists() } }
                                .disabled(model.isWorking)
                                .help("Reenfileira itens e consultas com falha; aguarda Wi‑Fi em redes tarifadas e respeita playlists pausadas.")
                        }
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(model.playlistQueue) { job in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(job.title.isEmpty ? (job.state == "failed" ? "Falha ao consultar link" : model.networkPaused && job.approved == 0 ? "Aguardando Wi‑Fi para consultar" : "Consultando link…") : job.title).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        if job.state == "paused" {
                                            Button("Retomar downloads automáticos") { Task { await model.resumePlaylist(job.id) } }
                                                .disabled(model.isWorking)
                                        }
                                        if job.state == "failed" || (job.state == "listing" && model.networkPaused && job.approved == 0) {
                                            Button(model.networkPaused ? "Consultar agora" : "Tentar novamente") {
                                                if model.networkPaused { pendingPlaylistListingID = job.id; confirmPlaylistListing = true }
                                                else { Task { await model.retryPlaylistListing(job.id, allowMetered: false) } }
                                            }.disabled(model.isWorking)
                                        }
                                    }
                                    if job.state == "paused" { Text("Downloads automáticos pausados nesta playlist.").font(.caption).foregroundStyle(.secondary) }
                                    if !job.error.isEmpty { Text(job.error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                                    ForEach(job.items) { item in
                                        HStack(spacing: 8) {
                                            Text("\(item.index)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.title).lineLimit(2)
                                                if item.state == "downloaded" {
                                                    processingStatus(item.processing_state)
                                                } else {
                                                    Label(item.state == "failed" ? "Falhou" : model.networkPaused && item.approved == 0 ? "Aguardando Wi‑Fi" : item.state == "downloading" ? "Baixando" : item.approved == 1 ? "Autorizado" : "Na fila", systemImage: item.state == "failed" ? "exclamationmark.circle" : model.networkPaused && item.approved == 0 ? "wifi.slash" : item.state == "downloading" ? "arrow.down.circle" : item.approved == 1 ? "checkmark.circle" : "clock")
                                                        .font(.caption).foregroundStyle(item.state == "failed" ? Color.red : Color.secondary)
                                                }
                                                if item.state == "downloading" { downloadProgressRow(item.progress) }
                                                if !item.error.isEmpty { Text(item.errorMessage).font(.caption).foregroundStyle(.red).textSelection(.enabled).help(item.error) }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            if item.retryable == 1 && (item.state == "failed" || ((model.networkPaused || job.state == "paused") && item.approved == 0 && ["queued", "downloading"].contains(item.state))) {
                                                Button(model.networkPaused || job.state == "paused" ? "Baixar agora" : "Tentar novamente") {
                                                    let selection = PlaylistSelection(jobID: job.id, item: item)
                                                    if model.networkPaused || job.state == "paused" { pendingPlaylistItem = selection }
                                                    else { Task { await model.downloadPlaylistItem(selection, allowMetered: false) } }
                                                }
                                                .disabled(model.isWorking)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }.frame(maxHeight: 280)
                }
            }

            if !model.sharedImports.isEmpty {
                DisclosureGroup("Links compartilhados · \(model.sharedImports.filter { $0.state == "dlq" }.count) com falha") {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.sharedImports.contains(where: { $0.state == "dlq" }) {
                            Button("Limpar falhas", role: .destructive) { dlqRemoval = "dlq" }
                                .disabled(model.isWorking)
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(model.sharedImports) { job in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(job.url).textSelection(.enabled).lineLimit(2).help(job.url)
                                        Label("\(["queued": "Na fila", "processing": "Baixando", "completed": "Concluído", "dlq": "Falhou após 3 tentativas"][job.state] ?? job.state) · \(job.attempts) \(job.attempts == 1 ? "tentativa" : "tentativas")", systemImage: ["queued": "clock", "processing": "arrow.down.circle", "completed": "checkmark.circle", "dlq": "exclamationmark.circle"][job.state] ?? "questionmark.circle")
                                            .font(.caption).foregroundStyle(job.state == "dlq" ? Color.red : Color.secondary)
                                        if job.state == "completed" { processingStatus(job.processing_state) }
                                        if !job.error.isEmpty { Text(job.error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                                        if job.state == "dlq" {
                                            HStack {
                                                Button("Tentar novamente") { Task { await model.retryShared(job.id) } }
                                                Button(role: .destructive) { dlqRemoval = job.id } label: {
                                                    Label("Remover da fila", systemImage: "trash")
                                                }
                                            }.disabled(model.isWorking)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 200)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if model.download?.state != "completed" || !hidesCompletedDownload {
                HStack(alignment: .top) {
                    DisclosureGroup {
                        downloadQueue
                    } label: {
                        HStack {
                            Text("Fila de downloads")
                            Spacer()
                            if let count = model.download?.playlist_count {
                                Text("\(model.download?.completed_count ?? 0) de \(count)").monospacedDigit().foregroundStyle(.secondary)
                            }
                            if let progress = model.download?.progress {
                                Text("\(Int(progress))%").monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                    if model.download?.state == "completed" {
                        Button { withAnimation { hidesCompletedDownload = true } } label: {
                            Label("Fechar histórico", systemImage: "xmark")
                        }
                        .buttonStyle(.borderless)
                        .help("Ocultar o histórico sem apagar os arquivos baixados")
                    }
                }
            }

            statusLine
            if let download = model.download, download.state == "failed" {
                Button("Tentar novamente") { model.youtubeURL = download.url; model.mediaKind = download.media_kind ?? "video"; model.includeVideo = download.include_video ?? false; Task { await model.download() } }
            }
        }
        .task(id: "\(model.download?.state ?? "")|\(model.playlistQueue.contains { $0.state == "listing" || $0.items.contains { ["queued", "downloading"].contains($0.state) } })") {
            while !Task.isCancelled {
                await model.refresh()
                let active = model.download?.state == "prefetching" || model.download?.state == "downloading" || model.playlistQueue.contains { $0.state == "listing" || $0.items.contains { ["queued", "downloading"].contains($0.state) } }
                try? await Task.sleep(for: .seconds(active ? 2 : 10))
            }
        }
    }

    private var diskAccessStep: some View {
        GroupBox("Acesso aos arquivos") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                Image(systemName: model.diskAccess == true ? "checkmark.shield.fill" : model.diskAccess == false ? "lock.shield" : "clock")
                    .font(.title2)
                    .foregroundStyle(model.diskAccess == true ? .green : model.diskAccess == false ? .orange : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.diskAccess == true ? "Acesso à pasta confirmado" : model.diskAccess == false ? "Autorize a pasta da biblioteca" : "Verificando acesso à pasta")
                        .fontWeight(.semibold)
                    Text(model.diskAccess == true ? "O daemon consegue ler a pasta selecionada." : model.diskAccess == false ? "Selecione a pasta e confirme o acesso no macOS." : "O Bjorn tentará verificar o acesso novamente.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                }
                if model.diskAccess == false {
                    Button("Autorizar pasta") { chooseFolder() }
                        .buttonStyle(.borderedProminent)
                }
                HStack {
                    Menu("Opções de acesso") {
                        Button("Arquivos e Pastas…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                        }
                        Button("Acesso Total ao Disco…") { openDiskAccess() }
                        Button("Mostrar Bjorn Server") { NSWorkspace.shared.selectFile(Bundle.main.bundleURL.path, inFileViewerRootedAtPath: "") }
                    }
                    Button { Task { await model.checkDiskAccess() } } label: { Image(systemName: "arrow.clockwise") }
                        .help("Verificar acesso")
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            Text(model.status).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func processingStatus(_ state: String?) -> some View {
        HStack(spacing: 5) {
            if state == "processing" { ProgressView().controlSize(.mini) }
            else { Image(systemName: state == "failed" ? "exclamationmark.circle" : state == "ready" ? "checkmark.circle" : "clock") }
            Text(state == "processing" ? "Preparando para distribuição" : state == "pending" ? "Aguardando preparo" : state == "failed" ? "Falha no preparo · original preservado" : state == "ready" ? "Pronto para distribuição" : "Baixado · estado do preparo indisponível")
        }
        .font(.caption)
        .foregroundStyle(state == "failed" ? Color.red : Color.secondary)
    }

    private func downloadProgressRow(_ progress: Double) -> some View {
        let value = progress.isFinite ? min(100, max(0, progress)) : 0
        return HStack(spacing: 8) {
            ProgressView(value: value, total: 100)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Progresso do download")
                .accessibilityValue("\(Int(value))%")
            Text("\(Int(value))%")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private var downloadQueue: some View {
        Group {
            let download = model.download
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: download?.state == "downloading" ? "arrow.down.circle.fill" : "tray")
                        .foregroundStyle(download?.state == "failed" ? .red : .accentColor)
                    Text(download?.state == "prefetching" ? "Identificando" : download?.state == "downloading" ? "Em andamento" : download?.state == "failed" ? "Falhou" : download?.state == "completed" ? "Concluído" : "Nenhum download na fila")
                    Spacer()
                    if let progress = download?.progress { Text("\(Int(progress))%").monospacedDigit().foregroundStyle(.secondary) }
                }
                if let download, !download.url.isEmpty {
                    Text(download.url).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    if let folder = download.folder { Text("Destino: \(folder)").font(.footnote).foregroundStyle(.secondary) }
                    if let title = download.playlist_title { Text(title).fontWeight(.semibold) }
                    if let count = download.playlist_count, count > 0 {
                        let completed = download.completed_count ?? 0
                        Text("\(completed) de \(count) vídeos baixados").font(.footnote).foregroundStyle(.secondary)
                        downloadProgressRow(Double(completed) / Double(count) * 100)
                    }
                    if let items = download.items, !items.isEmpty {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(items) { item in
                                    HStack(spacing: 8) {
                                        Image(systemName: item.state == "downloaded" ? "checkmark.circle" : item.state == "failed" ? "exclamationmark.circle" : item.state == "downloading" ? "arrow.down.circle" : "clock")
                                            .foregroundStyle(item.state == "failed" ? .red : item.state == "downloaded" ? .green : .secondary)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("\(item.index). \(item.title)").lineLimit(1)
                                            downloadProgressRow(item.progress)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.vertical, 6)
                                    Divider()
                                }
                            }
                        }
                        .frame(maxHeight: 280)
                    }
                    if let title = download.item_title { Text(title).lineLimit(1).font(.footnote).foregroundStyle(.secondary) }
                    if download.state == "downloading", let progress = download.file_progress, download.playlist_count != nil { Text("Arquivo atual: \(Int(progress))%").font(.footnote).foregroundStyle(.secondary) }
                    if download.state == "downloading", download.playlist_count == nil, let progress = download.progress { downloadProgressRow(progress) }
                    if let logs = download.logs, !logs.isEmpty {
                        DisclosureGroup("Logs do yt-dlp") {
                            ScrollView {
                                Text(logs.joined(separator: "\n"))
                                    .font(.caption.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 180)
                            .padding(.top, 4)
                        }
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private var libraryBrowser: some View {
        NavigationSplitView {
            List(selection: $model.selectedFolder) {
                Label("Biblioteca", systemImage: "externaldrive")
                    .tag(".")
                    .dropDestination(for: String.self) { paths, _ in move(paths, to: ".") }
                OutlineGroup(model.folderTree, children: \.children) { folder in
                    Label(folder.name, systemImage: "folder")
                        .tag(folder.path)
                        .dropDestination(for: String.self) { paths, _ in move(paths, to: folder.path) }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Biblioteca")
        } detail: {
            List(selection: $selectedItemPaths) {
                ForEach(visibleLibraryItems) { visible in
                    let item = visible.item
                    HStack(spacing: 10) {
                        Group {
                            if item.isFolder {
                                Button {
                                    if model.expandedFolders.contains(item.path) {
                                        model.expandedFolders.remove(item.path)
                                        selectedItemPaths = Set(selectedItemPaths.filter { !$0.hasPrefix(item.path + "/") })
                                    }
                                    else { model.expandedFolders.insert(item.path); Task { await model.refreshFolder(item.path) } }
                                } label: {
                                    Image(systemName: model.expandedFolders.contains(item.path) ? "chevron.down" : "chevron.right")
                                        .frame(width: 20, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("\(model.expandedFolders.contains(item.path) ? "Recolher" : "Expandir") \(item.name)")
                            } else { Color.clear.accessibilityHidden(true) }
                        }
                        .frame(width: 20, height: 28)
                        Toggle("Selecionar \(item.name)", isOn: Binding(get: { selectedItemPaths.contains(item.path) }, set: { selected in
                            if selected { selectedItemPaths.insert(item.path) } else { selectedItemPaths.remove(item.path) }
                        }))
                        .toggleStyle(.checkbox).labelsHidden()
                        .frame(width: 20)
                        Image(systemName: item.isFolder ? "folder.fill" : "doc")
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                            if model.expandedFolders.contains(item.path), let error = model.folderErrors[item.path] {
                                Text(error).font(.caption).foregroundStyle(.red)
                            } else if model.expandedFolders.contains(item.path), model.folderContents[item.path] == nil {
                                Text("Carregando…").font(.caption).foregroundStyle(.secondary)
                            }
                            if let state = item.processing_state, state != "ready" {
                                processingStatus(state)
                            }
                        }
                        Spacer()
                        if let size = item.size {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, CGFloat(visible.depth) * 20)
                    .contentShape(Rectangle())
                    .tag(item.path)
                    .draggable(item.path)
                    .contextMenu {
                        Button("Mostrar no Finder", systemImage: "folder") { model.showInFinder(item.path) }
                        if !item.isFolder, ["mp4", "mov", "m4v"].contains(URL(fileURLWithPath: item.path).pathExtension.lowercased()) {
                            Button("Buscar legendas · português e inglês", systemImage: "captions.bubble") { Task { await model.searchSubtitles(item) } }
                                .disabled(!model.subtitles.available || item.processing_state != "ready" || model.isWorking)
                            Button("Gerar legenda · Beta…", systemImage: "waveform") {
                                subtitleSource = "auto"; subtitleTarget = "pt"; subtitleVideo = item
                            }
                            .disabled(item.processing_state != "ready" || model.isWorking)
                        }
                        Button("Renomear", systemImage: "pencil") { renamedFileName = item.name; itemToRename = item }
                        Button("Mover para a Lixeira", systemImage: "trash", role: .destructive) {
                            itemsToDelete = selectedItemPaths.contains(item.path) ? visibleLibraryItems.map(\.item).filter { selectedItemPaths.contains($0.path) } : [item]
                        }
                    }
                    .dropDestination(for: String.self) { paths, _ in item.isFolder && move(paths, to: item.path) }
                }
            }
            .overlay {
                if let error = model.libraryError {
                    VStack(spacing: 12) {
                        ContentUnavailableView("Não foi possível abrir a biblioteca", systemImage: "exclamationmark.triangle", description: Text(error))
                        Button("Abrir Privacidade e Segurança") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
                    }
                } else if model.libraryItems.isEmpty {
                    ContentUnavailableView("Pasta vazia", systemImage: "folder", description: Text("Arraste arquivos para cá ou crie uma pasta."))
                } else if filteredLibraryItems.isEmpty {
                    ContentUnavailableView("Nenhum item encontrado", systemImage: "magnifyingglass", description: Text("Tente outro nome nesta pasta."))
                }
            }
            .safeAreaInset(edge: .top) {
                TextField("Pesquisar nesta pasta", text: $folderSearch)
                    .textFieldStyle(.roundedBorder)
                    .padding(8)
            }
            .toolbar {
                Menu {
                    Button("Instalar / atualizar daemon") { Task { await model.install() } }
                        .disabled(model.isWorking)
                } label: { Label("Manutenção do servidor", systemImage: "ellipsis.circle") }
                Button { model.showInFinder(model.selectedFolder) } label: { Label("Mostrar no Finder", systemImage: "folder") }
                Button { isCreatingFolder = true } label: { Label("Nova pasta", systemImage: "folder.badge.plus") }
                Button(role: .destructive) { itemsToDelete = visibleLibraryItems.map(\.item).filter { selectedItemPaths.contains($0.path) } } label: { Label("Mover selecionados para a Lixeira", systemImage: "trash") }
                    .disabled(selectedItemPaths.isEmpty || model.isWorking)
            }
        }
        .frame(height: 340)
    }

    private func move(_ paths: [String], to destination: String) -> Bool {
        guard let source = paths.first else { return false }
        Task { await model.move(source, to: destination) }
        return true
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Autorizar pasta da biblioteca"
        panel.prompt = "Permitir acesso"
        panel.message = "Escolha a pasta que o Bjorn Server poderá ler e organizar, inclusive em segundo plano. O macOS mantém a autorização."
        panel.directoryURL = model.configuration.root_path.isEmpty ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first : URL(fileURLWithPath: model.configuration.root_path)
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try LibraryAuthorization.save(url)
                model.configuration.root_path = url.path
                Task { await model.saveConfiguration() }
            } catch {
                model.error = "Não foi possível salvar a autorização da pasta: \(error.localizedDescription)"
            }
        }
    }

    private func openDiskAccess() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}
