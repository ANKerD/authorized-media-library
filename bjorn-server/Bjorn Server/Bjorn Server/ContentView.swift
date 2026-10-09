import AppKit
import SwiftUI

private struct Configuration: Codable {
    var root_path = ""
    var library_name = "Bjorn"
    var server_id = "andisso"
    var control_plane_url = ""
    var tunnel_secret = ""
    var chrome_profile = ""
}

private struct Status: Decodable {
    let running: Bool
    let pid: Int?
    let download_status: String
    let download: DownloadState?
    let config: SavedConfiguration
}

private struct SavedConfiguration: Decodable {
    let root_path: String
    let library_name: String
    let server_id: String
    let control_plane_url: String
    let chrome_profile: String?
}

private struct DownloadState: Decodable {
    let state: String
    let url: String
    let message: String
    let progress: Double?
    let folder: String?
}

private struct ChromeProfile: Decodable, Identifiable {
    let id: String
    let name: String
}

private struct ChromeProfiles: Decodable { let profiles: [ChromeProfile] }
private struct OperationResult: Decodable { let path: String }

@MainActor
private final class ServerModel: ObservableObject {
    @Published var configuration = Configuration()
    @Published var youtubeURL = ""
    @Published var status = "Procurando o daemon local…"
    @Published var download: DownloadState?
    @Published var chromeProfiles: [ChromeProfile] = []
    @Published var folderPath = ""
    @Published var moveSource = ""
    @Published var moveDestination = ""
    @Published var isRunning = false
    @Published var isWorking = false
    @Published var error: String?

    private let baseURL = URL(string: "http://127.0.0.1:8082/api/admin")!

    init() { Task { await refresh() } }

    func refresh() async {
        do {
            let state: Status = try await request("status")
            isRunning = state.running
            if !state.config.root_path.isEmpty {
                configuration.root_path = state.config.root_path
                configuration.library_name = state.config.library_name
                configuration.server_id = state.config.server_id
                configuration.control_plane_url = state.config.control_plane_url
                configuration.chrome_profile = state.config.chrome_profile ?? ""
            }
            download = state.download
            status = state.download_status.isEmpty ? (state.running ? "Biblioteca online" : "Biblioteca parada") : state.download_status
            let profiles: ChromeProfiles = try await request("chrome-profiles")
            chromeProfiles = profiles.profiles
        } catch {
            status = "Daemon não instalado ou iniciando"
        }
    }

    func install() async {
        await work("Instalando daemon…") {
            let runtime = try runtimeDirectory()
            let files = ["daemon.py", "core.py", "requirements.txt", "install-daemon.sh"]
            try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
            for file in files {
                guard let source = Bundle.main.url(forResource: file, withExtension: nil) else { throw NSError(domain: "Bjorn Server", code: 1, userInfo: [NSLocalizedDescriptionKey: "Recurso ausente: \(file)"]) }
                let target = runtime.appendingPathComponent(file)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: source, to: target)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [runtime.appendingPathComponent("install-daemon.sh").path]
            let output = Pipe(); process.standardError = output; process.standardOutput = output
            try process.run(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw NSError(domain: "Bjorn Server", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Não foi possível instalar o daemon."]) }
        }
    }

    func saveAndStart() async { await work("Salvando biblioteca…") { let _: Status = try await request("config", method: "PUT", body: try JSONEncoder().encode(configuration)) } }
    func stop() async { await work("Parando biblioteca…") { let _: Status = try await request("stop", method: "POST") } }
    func restart() async { await work("Reiniciando daemon…") { let _: Restart = try await request("restart", method: "POST"); try await Task.sleep(for: .seconds(1)) } }
    func download() async { await work("Enviando para a fila…") { let _: Status = try await request("download", method: "POST", body: try JSONEncoder().encode(["url": youtubeURL])) } }
    func createFolder() async { await work("Criando pasta…") { let _: OperationResult = try await request("folders", method: "POST", body: try JSONEncoder().encode(["path": folderPath])) }; if error == nil { folderPath = "" } }
    func moveItem() async { await work("Movendo item…") { let _: OperationResult = try await request("move", method: "POST", body: try JSONEncoder().encode(["source": moveSource, "destination_folder": moveDestination])) }; if error == nil { moveSource = "" } }

    private struct Restart: Decodable { let ok: Bool }

    private func work(_ message: String, operation: () async throws -> Void) async {
        error = nil; isWorking = true; status = message
        do { try await operation(); try? await Task.sleep(for: .milliseconds(650)); await refresh() }
        catch { self.error = error.localizedDescription }
        isWorking = false
    }

    private func request<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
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
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { throw URLError(.cannotCreateFile) }
        return support.appendingPathComponent("Bjorn Server/runtime", isDirectory: true)
    }

    private struct ErrorResponse: Decodable { let detail: String }
}

struct ContentView: View {
    @StateObject private var model = ServerModel()
    @State private var showsLibrary = false

    var body: some View {
        Group {
            if showsLibrary { libraryScreen } else { setupScreen }
        }
        .padding(28)
        .frame(minWidth: 680)
        .alert("Bjorn Server", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(model.error ?? "") }
    }

    private var setupScreen: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Configurar Bjorn Server").font(.system(size: 28, weight: .bold))
                    Text("Defina onde a biblioteca fica e como o daemon se conecta.").foregroundStyle(.secondary)
                }
                Spacer()
                Label(model.isRunning ? "Online" : "Parado", systemImage: model.isRunning ? "checkmark.circle.fill" : "pause.circle")
                    .foregroundStyle(model.isRunning ? .green : .secondary)
            }

            Form {
                LabeledContent("Pasta de mídia") {
                    HStack {
                        TextField("Escolha uma pasta", text: $model.configuration.root_path)
                        Button("Escolher") { chooseFolder() }
                    }
                }
                TextField("Nome da biblioteca", text: $model.configuration.library_name)
                TextField("URL do Cloud Run", text: $model.configuration.control_plane_url)
                TextField("ID do servidor", text: $model.configuration.server_id)
                SecureField("Chave do túnel", text: $model.configuration.tunnel_secret)
            }
            .textFieldStyle(.roundedBorder)

            HStack(spacing: 10) {
                Button("Instalar / atualizar daemon") { Task { await model.install() } }
                Button("Salvar e abrir biblioteca") { Task { await model.saveAndStart(); if model.error == nil { showsLibrary = true } } }.buttonStyle(.borderedProminent)
                Button("Parar") { Task { await model.stop() } }.disabled(!model.isRunning)
                Button("Reiniciar daemon") { Task { await model.restart() } }
                Spacer()
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }.help("Atualizar estado")
            }

            if model.isRunning {
                Button("Abrir biblioteca") { showsLibrary = true }
                    .buttonStyle(.bordered)
            }
            statusLine
            Text("O daemon inicia no login. Para operação persistente, prefira uma pasta fora de Documentos; o macOS pode limitar processos em segundo plano nessa área.")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var libraryScreen: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Biblioteca").font(.system(size: 28, weight: .bold))
                    Text("Baixe e organize conteúdos em \(model.configuration.library_name).").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Configuração") { showsLibrary = false }
            }

            Form {
                Picker("Perfil do Chrome", selection: $model.configuration.chrome_profile) {
                    Text("Sem login").tag("")
                    ForEach(model.chromeProfiles) { profile in Text(profile.name).tag(profile.id) }
                }
                Button("Salvar perfil") { Task { await model.saveAndStart() } }
            }

            downloadQueue

            HStack {
                TextField("URL de vídeo ou playlist do YouTube", text: $model.youtubeURL)
                Button("Baixar") { Task { await model.download() } }.disabled(model.youtubeURL.isEmpty)
            }
            .textFieldStyle(.roundedBorder)

            GroupBox("Organizar biblioteca") {
                VStack(spacing: 10) {
                    HStack {
                        TextField("Nova pasta ou subpasta (ex.: Clássicos/Mozart)", text: $model.folderPath)
                        Button("Criar") { Task { await model.createFolder() } }.disabled(model.folderPath.isEmpty)
                    }
                    HStack {
                        TextField("Item a mover (ex.: vídeo.mp4)", text: $model.moveSource)
                        Text("para")
                        TextField("Pasta destino (vazio = raiz)", text: $model.moveDestination)
                        Button("Mover") { Task { await model.moveItem() } }.disabled(model.moveSource.isEmpty)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(.top, 4)
            }

            statusLine
            if let download = model.download, download.state == "failed" {
                Button("Tentar novamente") { model.youtubeURL = download.url; Task { await model.download() } }
            }
            Spacer()
        }
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            Text(model.status).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var downloadQueue: some View {
        GroupBox("Fila de downloads") {
            let download = model.download
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: download?.state == "downloading" ? "arrow.down.circle.fill" : "tray")
                        .foregroundStyle(download?.state == "failed" ? .red : .accentColor)
                    Text(download?.state == "downloading" ? "Em andamento" : download?.state == "failed" ? "Falhou" : download?.state == "completed" ? "Concluído" : "Nenhum download na fila")
                    Spacer()
                    if let progress = download?.progress { Text("\(Int(progress))%").monospacedDigit().foregroundStyle(.secondary) }
                }
                if let download, !download.url.isEmpty {
                    Text(download.url).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    if let folder = download.folder { Text("Destino: \(folder)").font(.footnote).foregroundStyle(.secondary) }
                    if download.state == "downloading", let progress = download.progress { ProgressView(value: progress, total: 100) }
                }
            }
            .padding(.top, 4)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { model.configuration.root_path = panel.url?.path ?? model.configuration.root_path }
    }
}
