import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let message = UILabel()
    private let preview = UILabel()
    private let done = UIButton(configuration: .filled())
    private let cancel = UIButton(configuration: .plain())
    private var receivedURL: String?
    private var saved = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = .systemBlue
        preferredContentSize = CGSize(width: 360, height: 360)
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
        cancel.setTitle("Cancelar", for: .normal)
        cancel.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, message, preview, done, cancel])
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
                    message.text = "Adicionar este link à fila? YouTube fica em Shared; torrents, em Torrents."
                    done.isEnabled = true
                    return
                }
            }
        }
        message.text = "Nenhum link compatível encontrado. Compartilhe YouTube, magnet ou URL de arquivo .torrent."
    }

    private func confirm() {
        if saved { extensionContext?.completeRequest(returningItems: nil); return }
        guard let receivedURL else { return }
        do {
            try SharedImports.save(SharedImport(url: receivedURL))
            saved = true
            message.text = "Link salvo na fila do Bjorn. Abra o Mobile para enviá-lo ao servidor."
            done.setTitle("Concluir", for: .normal)
            cancel.isHidden = true
        } catch { message.text = "Não foi possível salvar o link: \(error.localizedDescription). Toque em Adicionar à fila para tentar novamente." }
    }
}
