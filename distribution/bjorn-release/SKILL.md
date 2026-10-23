---
name: bjorn-release
description: Compilar e publicar uma release do Bjorn, seus clientes e servidor, página de downloads e feeds de atualização no GCP. Use quando o usuário pedir uma release, publicar nova versão ou atualizar os instaladores do Bjorn.
---

O repositório é `/Users/andiso/github/authorized-media-library`. Leia `distribution/release.py`, `distribution/package-mac.sh` e `distribution/version.txt` antes de executar.

## Publicar

1. Confira o diff. Preserve alterações de outros trabalhos; há uma alteração preexistente em `ios/Bjorn Client/Bjorn Client.xcodeproj/project.pbxproj` que o script tolera, mas não inclua automaticamente no commit.
2. Incremente `distribution/version.txt` para uma versão semântica nova. Alinhe a versão em `steamdeck/package.json` e no lockfile usando `npm version VERSION --no-git-tag-version --allow-same-version` dentro de `steamdeck`. O código da extensão tem sua própria versão em `chrome-extension/manifest.json`; incremente-a quando a extensão mudar.
3. Faça as menores validações relevantes e commit/push das alterações autorizadas. O número de build vem de `git rev-list --count HEAD`: não reutilize uma versão para bytes diferentes.
4. Execute `python3 distribution/release.py --publish`. O script compila DMGs Mac Apple Silicon, AppImage Linux x64, APK Fire TV, ZIP da extensão e archive iOS. Se qualquer build falhar, conserte antes de publicar os feeds. Logs: `dist/release/`. O archive iOS é local, sem assinatura para distribuição; nunca anuncie como instalável no iPhone.
5. Confira publicamente `https://storage.googleapis.com/bjorn-app-ankerd-downloads/index.html`, `latest.json`, os links e ambos os appcasts. O script publica binários em caminhos versionados antes de atualizar os feeds e a página. Não envie o diretório `dist/` inteiro.
6. Uma publicação interrompida pode ser retomada com `--publish --skip-build` somente se `dist/release/build.json` ainda corresponder ao HEAD e à versão. Um binário existente só pode ser reutilizado se os bytes forem idênticos. Nunca sobrescreva artefatos imutáveis com bytes diferentes.

## Infraestrutura e chaves

- Projeto GCP: `bjorn-app-ankerd` (nome Bjorn), conta `a.kleber.d@gmail.com`, billing pessoal `01E6E5-BAEC36-F43DA3`. Não use a conta/faturamento da Caatinga.
- Bucket público de releases: `gs://bjorn-app-ankerd-downloads`, Standard em `us-central1`. HTML, manifests e binários estáticos; sem VM, Cloud Run ou balanceador para a página. Tráfego excedente pode ser cobrado.
- Mac usa Sparkle 2.10.0. Chave Ed25519 privada no Keychain, conta `Bjorn-releases`. Não exporte nem publique essa chave. A chave pública está nos Info.plists. `dist/sparkle/bin/sign_update` assina e verifica cada DMG. Se as ferramentas faltarem, obtenha a distribuição oficial 2.10.0; se a chave faltar, pare: gerar outra chave quebraria o canal de atualização já instalado.
- Máquina de build: Xcode, gcloud, Node/npm, Python 3, ffmpeg/ffprobe e dylibbundler. `package-mac.sh` baixa um Python relocável e embute as dependências. Para Fire TV, o SDK e JDK ficam em `dist/firetv/tools`; a documentação existente em `firetv/README.md` descreve a instalação. Preserve `dist/firetv/debug.keystore`: APKs novos precisam da mesma chave para atualizar instalações existentes.

## Atualização por plataforma

- Mac cliente/servidor: feeds HTTPS separados, DMGs assinados com Ed25519; verificação diária e instalação ao sair quando permitida. O servidor atualiza o runtime pelo app ao reabrir; configurações e mídia ficam fora do bundle.
- Deck: electron-updater usa `updates/deck/latest-linux.yml`; publique o AppImage antes do YAML. O arquivo precisa estar em local gravável; checksum e HTTPS protegem a transferência.
- Fire TV: consulta diária de `latest.json`, avisa sobre build novo e abre o APK para instalação pelo sistema. O sistema exige ação do usuário; não anuncie atualização silenciosa.
- iOS: TestFlight/App Store. Archive sem assinatura não é distribuição externa. Publicar na Apple depende de conta paga, assinatura e revisão; nunca publique IPA de desenvolvimento como download para amigos. Quando houver integração App Store Connect autorizada, finalize a submissão e só então adicione o convite real à página.
- Chrome no Mac/Windows: atualização automática depende da Chrome Web Store. ZIP extraído é manual; não anuncie auto-update para esse canal.

Os novos DMGs exigem Developer ID Application da equipe 5CPG4K9HB5 no Keychain; o empacotamento deve falhar se faltar, sem fallback ad-hoc. Preserve bundle IDs, equipe, grupos de Keychain e chave Sparkle em todas as releases. A autorização da biblioteca fica em Application Support/Bjorn Server/library.bookmark, fora do runtime substituído. Nunca apague configurações, bookmarks, downloads ou dados para atualizar. A migração das versões antigas ad-hoc pode exigir uma autorização única no macOS; não prometa preservar permissões dessa transição. A notarização ainda não foi configurada. Não diga que houve instalação/atualização real em outro dispositivo apenas porque compilou ou assinou. Informe os destinos publicados e as pendências de plataforma.

## TestFlight

- Para preparar apenas o iOS, execute `python3 distribution/testflight.py`. Para enviar, use `python3 distribution/testflight.py --upload`. Os logs ficam em `dist/testflight/archive.log` e `upload.log`. A conta Apple deve estar autenticada no Xcode com a equipe 5CPG4K9HB5.
- O app é `com.andisodantas.Bjorn-Client`; a extensão é `com.andisodantas.Bjorn-Client.Share`. Preserve esses IDs, o acesso ao Keychain e os downloads existentes. App e extensão precisam ter a mesma versão/build.
- O upload usa assinatura gerenciada e permite testes externos. Não confunda archive assinado, upload aceito, build processado e aprovação beta: são etapas diferentes.
- App Store Connect: app 6826112914, equipe 5CPG4K9HB5. O grupo externo Amigos tem ID 5484b907-753d-4bac-b96d-4f33906c0663; reutilize-o. O grupo interno Equipe é separado. Link público confirmado: https://testflight.apple.com/join/VbvCX7r8, limite inicial de 50 pessoas. Não gere outro link desnecessariamente.
- No App Store Connect, use um grupo externo chamado Amigos. Preencha os dados de teste, adicione o build e envie à revisão beta. Quando a Apple habilitar a criação do link público, você pode prepará-lo para o grupo. Confirme o link na interface e informe claramente se o build ainda aguarda revisão; não anuncie instalação disponível antes da aprovação.
- Não envie convites por e-mail sem o usuário indicar os destinatários e autorizar o envio.
