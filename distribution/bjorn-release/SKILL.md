---
name: bjorn-release
description: Publicar releases assinadas do Bjorn e atualizar instalações. Use ao concluir alterações nos aplicativos Bjorn ou quando o usuário pedir uma release, publicação ou atualização dos instaladores.
---

Use a raiz do checkout como diretório do repositório. Leia `distribution/release.py`, `distribution/package-mac.sh` e `distribution/version.txt` antes de executar.

## Fluxo normal em segundo plano

Após validar, commitar e enviar para `main` uma mudança de aplicativo, execute `python3 distribution/auto-release.py wake` e libere a conversa sem aguardar os builds. O LaunchAgent local também detecta os commits enviados por conta própria. Ele prepara a versão em checkout isolado, publica todos os artefatos, atualiza Mac e TestFlight interno e tenta o iPhone registrado. Consulte `python3 distribution/auto-release.py status` e `~/Library/Logs/Bjorn Releases/auto-release.log`; se o serviço não estiver instalado, execute `python3 distribution/auto-release.py install`. Informe que a release está em andamento, sem afirmar publicação ou instalação antes da confirmação pelo estado. Não publique simultaneamente pelo fluxo manual. Alterações não commitadas de terceiros permanecem fora da release.

## Publicação manual ou recuperação

1. Confira o diff e preserve alterações de outros trabalhos.
2. Incremente `distribution/version.txt` para uma versão semântica nova. Alinhe a versão em `steamdeck/package.json` e no lockfile usando `npm version VERSION --no-git-tag-version --allow-same-version` dentro de `steamdeck`. O código da extensão tem sua própria versão em `chrome-extension/manifest.json`; incremente-a quando a extensão mudar.
3. Faça as menores validações relevantes e commit/push das alterações autorizadas. O número de build vem de `git rev-list --count HEAD`: não reutilize uma versão para bytes diferentes.
4. Execute `python3 distribution/release.py --publish`. O script compila DMGs Mac Apple Silicon, AppImage Linux x64, APK Fire TV, ZIP da extensão e archive iOS. Se qualquer build falhar, conserte antes de publicar os feeds. Logs: `dist/release/`. O archive iOS é local, sem assinatura para distribuição; nunca anuncie como instalável no iPhone.
5. Confira publicamente `https://storage.googleapis.com/bjorn-app-ankerd-downloads/index.html`, `latest.json`, os links e ambos os appcasts. O script publica binários em caminhos versionados antes de atualizar os feeds e a página. Não envie o diretório `dist/` inteiro.
6. Uma publicação interrompida pode ser retomada com `--publish --skip-build` somente se `dist/release/build.json` ainda corresponder ao HEAD e à versão. Um binário existente só pode ser reutilizado se os bytes forem idênticos. Nunca sobrescreva artefatos imutáveis com bytes diferentes.

## Infraestrutura e chaves

- A conta e o ID de faturamento ficam fora do Git em `~/Library/Application Support/Bjorn Releases/release-config.json`. Use `distribution/release-config.example.json` como modelo. O projeto e o bucket de releases são configurados no início de `distribution/release.py`.
- Bucket público de releases: `gs://bjorn-app-ankerd-downloads`, Standard em `us-central1`. HTML, manifests e binários estáticos; sem VM, Cloud Run ou balanceador para a página. Tráfego excedente pode ser cobrado.
- Mac usa Sparkle 2.10.0. Chave Ed25519 privada no Keychain, conta `Bjorn-releases`. Não exporte nem publique essa chave. A chave pública está nos Info.plists. `dist/sparkle/bin/sign_update` assina e verifica cada DMG. Se as ferramentas faltarem, obtenha a distribuição oficial 2.10.0; se a chave faltar, pare: gerar outra chave quebraria o canal de atualização já instalado.
- Máquina de build: Xcode, gcloud, Node/npm, Python 3, ffmpeg/ffprobe e dylibbundler. `package-mac.sh` baixa um Python relocável e embute as dependências. Para Fire TV, o SDK e JDK ficam em `dist/firetv/tools`; a documentação existente em `firetv/README.md` descreve a instalação. Preserve `dist/firetv/debug.keystore`: APKs novos precisam da mesma chave para atualizar instalações existentes.

## Atualização por plataforma

- Mac cliente/servidor: feeds HTTPS separados, DMGs assinados com Ed25519; verificação diária e instalação ao sair quando permitida. O servidor atualiza o runtime pelo app ao reabrir; configurações e mídia ficam fora do bundle.
- Deck: electron-updater usa `updates/deck/latest-linux.yml`; publique o AppImage antes do YAML. O arquivo precisa estar em local gravável; checksum e HTTPS protegem a transferência.
- Fire TV: consulta diária de `latest.json`, avisa sobre build novo e abre o APK para instalação pelo sistema. O sistema exige ação do usuário; não anuncie atualização silenciosa.
- iOS: TestFlight/App Store. Archive sem assinatura não é distribuição externa. Publicar na Apple depende de conta paga, assinatura e processamento; nunca publique IPA de desenvolvimento como download para amigos. Use exclusivamente TestFlight interno para desenvolvedores autorizados. Não envie builds para testes externos.
- Chrome no Mac/Windows: atualização automática depende da Chrome Web Store. ZIP extraído é manual; não anuncie auto-update para esse canal.

Os novos DMGs exigem um certificado Developer ID Application da equipe configurada no Xcode; o empacotamento deve falhar se faltar, sem fallback ad-hoc. Preserve bundle IDs, equipe, grupos de Keychain e chave Sparkle em todas as releases. A autorização da biblioteca fica em Application Support/Bjorn Server/library.bookmark, fora do runtime substituído. Nunca apague configurações, bookmarks, downloads ou dados para atualizar. A migração das versões antigas ad-hoc pode exigir uma autorização única no macOS; não prometa preservar permissões dessa transição. A notarização ainda não foi configurada. Não diga que houve instalação/atualização real em outro dispositivo apenas porque compilou ou assinou. Informe os destinos publicados e as pendências de plataforma.

## TestFlight

- Para preparar apenas o iOS, execute `python3 distribution/testflight.py`. Para enviar, use `python3 distribution/testflight.py --upload`. Os logs ficam em `dist/testflight/archive.log` e `upload.log`. O envio automatizado usa a chave de API do App Store Connect armazenada fora do repositório; configure a conta e a chave localmente antes do upload.
- A publicação semanal deste Mac usa `bash distribution/install-testflight-cron.sh`: LaunchAgent local, sem agendamento Codex, com verificação horária e envio após sete dias. `distribution/testflight.py --scheduled` usa o último upload aceito e reserva números de build em `~/Library/Application Support/Bjorn Releases/testflight.json`, tendo o contador Git como mínimo. Para iOS, não crie commits vazios para renovar. O mesmo job monitora a assinatura Ad Hoc do iPhone registrado e recusa perfis de desenvolvimento/curtos; não sobrescreve uma instalação diferente da registrada. Logs: `~/Library/Logs/Bjorn Releases/testflight.log`.
- O app é `com.andisodantas.Bjorn-Client`; a extensão é `com.andisodantas.Bjorn-Client.Share`. Preserve esses IDs, o acesso ao Keychain e os downloads existentes. App e extensão precisam ter a mesma versão/build.
- O upload usa assinatura gerenciada com `testFlightInternalTestingOnly=true`. O script deve recusar envio se essa proteção estiver desligada. Não submeta o build à revisão beta externa ou à App Store.
- App Store Connect: use o registro do app e o grupo interno configurados pela equipe proprietária. Não habilite teste externo se a intenção for distribuir somente para desenvolvedores internos.
- Adicione somente desenvolvedores autorizados que já tenham acesso ao app no App Store Connect. Novos usuários e seus privilégios precisam ser indicados e autorizados pelo usuário.
- Não envie convites por e-mail sem o usuário indicar os destinatários e autorizar o envio. TestFlight interno ainda envolve upload, processamento e verificações automatizadas pela Apple; não prometa sigilo do binário perante a Apple.
