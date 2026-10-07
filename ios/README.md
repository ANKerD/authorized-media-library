# App iOS

No Xcode, crie um projeto iOS **App** (SwiftUI, iOS 16+) chamado `AuthorizedMediaLibrary` e substitua os arquivos do alvo pelos três arquivos desta pasta. Em **Signing & Capabilities**, habilite **Background Modes > Background fetch** e **Background processing**. Informe a URL HTTPS do Cloud Run no campo inferior do app.

O `URLSession` em background permite ao iOS continuar ou retomar transferências a critério do sistema; não há garantia de prazo nem execução contínua. O app mantém a cota escolhida pelo usuário e remove arquivos locais menos recentemente usados antes de mover um download concluído. O player é habilitado somente depois do download completo. Em Configurações, **Sempre no Wi‑Fi** enfileira a biblioteca numa sessão sem dados móveis; no modo manual, o lote móvel exige a opção explícita. Use **Editar** para reordenar playlists; a posição é sincronizada com o backend. O player nativo aceita 1,0x–4,0x, em passos de 0,1x.
