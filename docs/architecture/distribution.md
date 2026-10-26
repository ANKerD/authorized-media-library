# Distribuição e atualizações

[Visão geral](README.md)

Os scripts deste Mac compilam os aplicativos. O projeto GCP `bjorn-app-ankerd` hospeda arquivos estáticos no bucket `bjorn-app-ankerd-downloads`. A página lê `latest.json` e apresenta os instaladores. Não há servidor web permanente para essa página.

```mermaid
flowchart LR
    Source["Checkout local"] --> Release["release.py"]
    Release --> Binaries["Binários versionados"]
    Binaries --> GCP["GCP Storage"]
    GCP --> Feeds["Página, manifesto e feeds"]
    Feeds --> Clients["Clientes e servidor Mac"]
    Launch["LaunchAgent: verificação horária"] --> Weekly["testflight.py: prazo de sete dias"]
    Source --> Weekly
    Key["Chave API local fora do Git"] --> Weekly
    Weekly --> Apple["Upload interno à Apple"]
    Apple --> Processing["Processamento"]
    Processing --> Group["TestFlight: grupo interno Equipe"]
    Group --> Device["Atualização no aparelho"]
```

## Artefatos e identidade

[release.py](../../distribution/release.py) compila DMGs Mac, AppImage Deck, APK Fire TV, ZIP Chrome e um archive iOS sem assinatura de distribuição. Publica binários versionados antes dos feeds e da página. Arquivos publicados em caminhos imutáveis só podem ser reutilizados com bytes idênticos.

[package-mac.sh](../../distribution/package-mac.sh) embute o runtime do servidor e assina com Developer ID estável. Configurações, bookmarks e mídias ficam fora do bundle. Preservar bundle IDs, equipe, grupos de Keychain e chaves de atualização é necessário para manter a identidade das instalações.

| Plataforma | Mecanismo | Limitação |
|---|---|---|
| Mac cliente e servidor | Sparkle e feeds separados, assinados com Ed25519 | A notarização ainda não está configurada |
| Deck | electron-updater e feed AppImage | A versão semântica precisa aumentar |
| Fire TV | Manifesto, SHA-256 e instalador Android | Exige confirmação; o keystore precisa ser preservado |
| Chrome | ZIP | Atualização manual |
| iOS | TestFlight interno | Upload, processamento e instalação são etapas distintas |

## Publicação semanal do iOS

[install-testflight-cron.sh](../../distribution/install-testflight-cron.sh) registra um LaunchAgent local. Executa no login e a cada hora. [testflight.py](../../distribution/testflight.py) publica quando passam sete dias desde o último upload aceito, com trava de execução e reserva crescente de build. Usa o checkout existente, sem `git pull` automático.

O export exige `testFlightInternalTestingOnly=true`. O fluxo não cria grupos externos nem submete à revisão beta externa. TestFlight interno ainda envia o binário à Apple.

[testflight_auth.py](../../distribution/testflight_auth.py) carrega uma chave de API fora do repositório e passa as credenciais ao `xcodebuild`, tanto no archive quanto no envio. O arquivo local de configuração fica em `Application Support/Bjorn Releases/app-store-connect.json`. A chave privada deve ter permissão `600`.

**Configuração pendente:** o código suporta chave de API, mas a conta ainda depende de habilitação da API e instalação da chave. O upload sem Xcode não foi validado. Atualize este registro após concluir a configuração e comprovar o envio pelo LaunchAgent.

O script registra `UPLOAD_ACCEPTED` após sucesso do envio. Ainda não confirma automaticamente todo o processamento, a disponibilidade no grupo e a instalação no aparelho. A distribuição precisa do Mac disponível, sessão iniciada, internet e credenciais válidas.

[renew-registered-iphone.py](../../distribution/renew-registered-iphone.py) trata separadamente a renovação Ad Hoc da instalação registrada. Confere identidade, validade e inventário dos downloads. Precisa alcançar o aparelho e não substitui uma instalação diferente da registrada. Uma falha anterior no upload interrompe essa execução antes da renovação.

Guias operacionais: [release](../../distribution/RELEASE.txt) e [TestFlight interno](../../distribution/testflight/LEIA-ME.txt). Credenciais, logs e metadados locais de execução não pertencem à documentação versionada.
