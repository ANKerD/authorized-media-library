import Social
import UniformTypeIdentifiers

final class ShareViewController: SLComposeServiceViewController {
    private var videoURL: URL?
    private var server = UserDefaults.standard.string(forKey: "server") ?? ""
    private let hosts = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Adicionar ao Bjorn"
        placeholder = "Vídeo em Shared; playlist em uma subpasta."
        for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
            for provider in item.attachments ?? [] {
                let type = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) ? UTType.url.identifier : UTType.plainText.identifier
                guard provider.hasItemConformingToTypeIdentifier(type) else { continue }
                provider.loadItem(forTypeIdentifier: type) { value, _ in
                    let text = (value as? URL)?.absoluteString ?? (value as? String) ?? ""
                    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
                    let url = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url).first { $0.scheme == "https" && self.hosts.contains($0.host ?? "") }
                    DispatchQueue.main.async {
                        if let url { self.videoURL = url; self.validateContent() }
                    }
                }
            }
        }
    }

    override func isContentValid() -> Bool { videoURL != nil && URL(string: server)?.host != nil }

    override func configurationItems() -> [Any]! {
        let item = SLComposeSheetConfigurationItem()!
        item.title = "Servidor Bjorn"
        item.value = server.isEmpty ? "Selecionar" : server
        item.tapHandler = { [weak self] in
            guard let self else { return }
            let alert = UIAlertController(title: "Servidor Bjorn", message: "Endereço local ou Tailscale, incluindo a porta 8081.", preferredStyle: .alert)
            alert.addTextField { $0.text = self.server; $0.placeholder = "http://nome-do-mac:8081"; $0.keyboardType = .URL; $0.autocapitalizationType = .none }
            alert.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
            alert.addAction(UIAlertAction(title: "Usar servidor", style: .default) { _ in
                self.server = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                UserDefaults.standard.set(self.server, forKey: "server")
                self.reloadConfigurationItems(); self.validateContent()
            })
            self.present(alert, animated: true)
        }
        return [item]
    }

    override func didSelectPost() {
        guard let videoURL, let endpoint = URL(string: server + "/api/import/youtube"), ["http", "https"].contains(endpoint.scheme ?? "") else { return }
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["url": videoURL.absoluteString])
        Task { @MainActor in
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 202 else {
                    let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
                    throw NSError(domain: "Bjorn", code: 1, userInfo: [NSLocalizedDescriptionKey: detail ?? "O servidor não aceitou o download."])
                }
                extensionContext?.completeRequest(returningItems: nil)
            } catch {
                let alert = UIAlertController(title: "Não foi possível enviar", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }
        }
    }
}
