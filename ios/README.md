# Bjorn Mobile

Abra [`Bjorn Client.xcodeproj`](Bjorn%20Client/Bjorn%20Client.xcodeproj) no Xcode e execute o esquema **Bjorn Mobile** em um simulador ou iPhone. O projeto já inclui os modos de segundo plano para *Background fetch* e *Background processing*. Com o Bjorn Server aberto na mesma rede, o app o encontra automaticamente por Bonjour/mDNS. Em um build pessoal, injete `BJORN_TUNNEL_TOKEN` durante o build para habilitar o fallback automático via Cloud Run quando Bonjour/mDNS falhar; o token não é salvo no projeto. Builds sem token podem configurar em **Acesso remoto** uma ou mais URLs do Cloud Run e a chave do túnel; a descoberta local continua sendo a prioridade. O guia completo de configuração e verificação está no [README principal](../README.md#fallback-remoto-pelo-cloud-run).

## Bjorn Desktop

O [Bjorn Desktop](Bjorn%20Desktop/Bjorn%20Desktop.xcodeproj) é outro app, com bundle próprio e cache independente. Ele é um cliente — não confundir com o **Bjorn Server**, que administra e serve a pasta de mídia. O alvo é iPad e Mac Catalyst, reutilizando as mesmas telas e a mesma camada de rede do Bjorn Mobile: descoberta Bonjour, relay Cloud Run, downloads offline, fila, sincronização e player.

```bash
xcodebuild -project 'ios/Bjorn Desktop/Bjorn Desktop.xcodeproj' \
  -scheme 'Bjorn Desktop' \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  build
```

## App-âncora de confiança

O mesmo projeto também pode gerar um app mínimo e separado para manter o perfil Apple Development confiável no iPhone se o Bjorn Client precisar ser removido. Ele não acessa mídia nem rede:

```bash
xcodebuild -project 'ios/Bjorn Client/Bjorn Client.xcodeproj' \
  -scheme 'Bjorn Mobile' -configuration Debug \
  -destination 'platform=iOS,name=SEU_IPHONE' -allowProvisioningUpdates \
  PRODUCT_BUNDLE_IDENTIFIER='com.SEUDOMINIO.Bjorn-Trust-Anchor' \
  PRODUCT_NAME='Bjorn Trust' \
  OTHER_SWIFT_FLAGS='$(inherited) -D TRUST_ANCHOR' build
```

O `URLSession` em background permite ao iOS continuar ou retomar transferências a critério do sistema; não há garantia de prazo nem execução contínua. A cota é opcional e, quando definida, bloqueia somente novos downloads que a excedam; o app nunca apaga mídia para abrir espaço. Cada arquivo e o diretório de cache são explicitamente excluídos de backup: ficam apenas no armazenamento local do app, sem iCloud Drive ou iCloud Backup. Um download removido pelo usuário não volta na sincronização automática; arquivos concluídos expiram após 24 horas, ou quando o episódio seguinte da mesma pasta é concluído. O player é habilitado somente depois do download completo. Em Configurações, **Sempre no Wi‑Fi** enfileira a biblioteca numa sessão sem dados móveis; no modo manual, o lote móvel exige a opção explícita. O servidor doméstico precisa estar online e alcançável pelo iPhone. O player nativo aceita 1,0x–4,0x, em passos de 0,1x.
