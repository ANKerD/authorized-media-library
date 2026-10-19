import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let message = UILabel()
    private let preview = UILabel()
    private let done = UIButton(configuration: .filled())
    private let cancel = UIButton(configuration: .plain())
    private let kind = UISegmentedControl(items: ["Áudio", "Podcast", "Vídeo"])
    private let resolution = UIButton(configuration: .bordered())
    private var selectedHeight: Int?
    private var previewTask: Task<Void, Never>?
    private var isTorrent = false
    private var receivedURL: String?
    private var saved = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = .systemBlue
        preferredContentSize = CGSize(width: 360, height: 520)
        let title = UILabel()
        title.text = "Adicionar ao Bjorn"
        title.font = .preferredFont(forTextStyle: .title2)
        title.adjustsFontForContentSizeCategory = true
        message.text = "Recebendo link…"
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        preview.font = .preferredFont(forTextStyle: .callout)
        preview.textColor = .secondaryLabel
        preview.numberOfLines = 3
        done.isEnabled = false
        done.setTitle("Adicionar à fila", for: .normal)
        done.addAction(UIAction { [weak self] _ in self?.confirm() }, for: .touchUpInside)
        kind.selectedSegmentIndex = 2
        kind.addAction(UIAction { [weak self] _ in self?.refreshOptions() }, for: .valueChanged)
        resolution.showsMenuAsPrimaryAction = true
        resolution.setTitle("Consultar resoluções", for: .normal)
        resolution.addAction(UIAction { [weak self] _ in
            guard self?.resolution.menu == nil else { return }
            self?.refreshOptions()
        }, for: .touchUpInside)
        cancel.setTitle("Cancelar", for: .normal)
        cancel.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, message, preview, kind, resolution, done, cancel])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        Task { await receiveLink() }
    }
    private func receiveLink() async {
        for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
            for provider in item.attachments ?? [] {
                for type in [UTType.url.identifier, UTType.plainText.identifier] where provider.hasItemConformingToTypeIdentifier(type) {
                    guard let value = try? await provider.loadItem(forTypeIdentifier: type, options: nil) else { continue }
                    let text = (value as? URL)?.absoluteString ?? (value as? String) ?? (value as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
                    let candidates = [URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))].compactMap { $0 } + (detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url) ?? [])
                    guard let url = candidates.first(where: SharedImports.supports) else { continue }
                    receivedURL = url.absoluteString
                    preview.text = receivedURL
                    isTorrent = url.scheme == "magnet" || url.pathExtension.lowercased() == "torrent"
                    kind.isHidden = isTorrent
                    refreshOptions()
                    return
                }
            }
        }
        message.text = "Nenhum link compatível encontrado. Compartilhe YouTube, magnet ou URL de arquivo .torrent."
    }

    private func refreshOptions() {
        previewTask?.cancel()
        selectedHeight = nil
        resolution.menu = nil
        resolution.isHidden = isTorrent || kind.selectedSegmentIndex != 2
        done.isEnabled = isTorrent || kind.selectedSegmentIndex != 2
        if isTorrent { message.text = "Adicionar torrent à fila? Os arquivos originais serão preservados."; return }
        if kind.selectedSegmentIndex != 2 { message.text = "Somente áudio, sem vídeo. Destino: Shared."; return }
        message.text = "Consultando resoluções e armazenamento no servidor…"
        resolution.setTitle("Consultar novamente", for: .normal)
        previewTask = Task { [weak self] in
            guard let self, let receivedURL else { return }
            do {
                guard let server = try SharedImports.server(), let endpoint = URL(string: server + "/api/import/preview") else { throw URLError(.cannotFindHost) }
                var request = URLRequest(url: endpoint, timeoutInterval: 180)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["url": receivedURL])
                let (data, response) = try await URLSession.shared.data(for: request)
                try Task.checkCancellation()
                let result = try JSONDecoder().decode(ImportPreview.self, from: data)
                guard (response as? HTTPURLResponse)?.statusCode == 200, !result.resolutions.isEmpty else { throw URLError(.cannotParseResponse) }
                preview.text = result.title
                message.text = "\(result.count) item(ns). Tamanho estimado; pode variar após o processamento."
                let choices = result.resolutions.reversed().map { option in
                    let label = "\(option.height)p · " + (option.estimated_bytes.map { "≈ " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "tamanho indisponível")
                    return UIAction(title: label) { [weak self] _ in
                        self?.selectedHeight = option.height
                        self?.resolution.setTitle(label, for: .normal)
                        self?.done.isEnabled = true
                    }
                }
                resolution.setTitle("Escolher resolução", for: .normal)
                resolution.menu = UIMenu(children: choices)
            } catch {
                if Task.isCancelled { return }
                message.text = "Não foi possível consultar o vídeo. Abra o Bjorn para conectar ao servidor e tente novamente. Áudio e podcast podem ficar na fila offline."
            }
        }
    }

    private struct ImportPreview: Decodable {
        let title: String
        let count: Int
        let resolutions: [Resolution]
        struct Resolution: Decodable { let height: Int; let estimated_bytes: Int64? }
    }

    private func confirm() {
        if saved { extensionContext?.completeRequest(returningItems: nil); return }
        guard let receivedURL else { return }
        do {
            try SharedImports.save(SharedImport(url: receivedURL, media_kind: isTorrent ? "video" : ["music", "podcast", "video"][kind.selectedSegmentIndex], max_height: selectedHeight))
            saved = true
            message.text = "Link salvo na fila do Bjorn. Abra o Mobile para enviá-lo ao servidor."
            done.setTitle("Concluir", for: .normal)
            cancel.isHidden = true
            kind.isEnabled = false
            resolution.isEnabled = false
        } catch { message.text = "Não foi possível salvar o link: \(error.localizedDescription). Toque em Adicionar à fila para tentar novamente." }
    }
}
