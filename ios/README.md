# App iOS

No Xcode, crie um projeto iOS **App** (SwiftUI, iOS 16+) chamado **Bjorn Client** e substitua os arquivos do alvo pelos três arquivos desta pasta. Em **Signing & Capabilities**, habilite **Background Modes > Background fetch** e **Background processing**. Informe a URL do Cloud Run em Configurações; o app a usa para descobrir o Bjorn Server, não para baixar mídia.

O `URLSession` em background permite ao iOS continuar ou retomar transferências a critério do sistema; não há garantia de prazo nem execução contínua. O app mantém a cota escolhida pelo usuário e remove arquivos locais menos recentemente usados antes de mover um download concluído. O player é habilitado somente depois do download completo. Em Configurações, **Sempre no Wi‑Fi** enfileira a biblioteca numa sessão sem dados móveis; no modo manual, o lote móvel exige a opção explícita. O servidor doméstico precisa estar online e alcançável pelo iPhone. O player nativo aceita 1,0x–4,0x, em passos de 0,1x.
