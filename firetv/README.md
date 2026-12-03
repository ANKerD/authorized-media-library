# Bjorn Fire TV

Cliente nativo Android para Fire TV com Fire OS (Android 6/API 23 ou superior). Não é compatível com Vega OS. Usa Media3/ExoPlayer e as mesmas APIs HTTP dos outros clientes, sem Google Play Services, conta Amazon no app ou relay de mídia.

## Recursos

- Biblioteca unificada de vários servidores, descoberta Bonjour/mDNS e endereços LAN/Tailscale persistentes como alternativa.
- Receptor Bjorn: com o aplicativo aberto, escolha o Fire TV em **Transmitir** no Bjorn para iniciar, pausar, retomar e buscar a mídia do servidor. O servidor e o Fire TV precisam se alcançar na mesma rede; esse recurso não envia uma cópia disponível somente no telefone.
- Navegação com D-pad e OK: selecione uma pasta para abri-la ou um arquivo de áudio ou vídeo para reproduzi-lo. Voltar retorna à biblioteca ou pasta.
- Streaming de vídeo/música/podcast, controles nativos para TV, buffering, seek, velocidade, trilhas de áudio e legendas embutidas. Cliques rápidos nos saltos de 15 segundos são acumulados antes da busca. Preferência de legenda: português, inglês. A TV usa a proporção original da mídia, sem espelhar a tela do celular.
- Ao terminar um áudio ou vídeo, o player reproduz o próximo áudio ou vídeo disponível na mesma pasta, na ordem da biblioteca. Os controles mostram o título atual; o ícone de fila abre um painel lateral para escolher entre os itens carregados. A velocidade pode ser ajustada nas configurações do player.
- A interface da TV não oferece ações de download ou de adição manual à fila. Downloads antigos e transferências já entregues ao Android são preservados; não há novas restaurações automáticas.
- Catálogo e cópias completas preservados offline. Remoções confirmadas em catálogo online removem as cópias locais; perda de conexão não apaga itens.
- Progresso máximo e intenções de download existentes por dispositivo são sincronizados com SQLite no servidor. Alterações offline ficam pendentes até reconectar.
- PDF, EPUB e quadrinhos já baixados podem ser abertos no leitor padrão, caso haja um compatível instalado.
- Downloads privados do app, sem backup em nuvem. Remover o aplicativo apaga seus dados; atualizar com `adb install -r` preserva-os.

## Instalar no Fire Stick

1. Em **Configurações → Meu Fire TV → Sobre**, pressione o nome do dispositivo sete vezes, se necessário, para habilitar Opções do desenvolvedor.
2. Habilite **Depuração ADB** e obtenha o IP em **Sobre → Rede**. Mac e Fire Stick devem estar na mesma rede.
3. No Mac, na raiz do projeto:

```sh
dist/firetv/tools/sdk/platform-tools/adb connect IP-DO-FIRE-STICK:5555
dist/firetv/tools/sdk/platform-tools/adb install -r dist/firetv/app/outputs/apk/debug/app-debug.apk
```

Aceite a autorização exibida na TV. O app aparece como **Bjorn Fire TV**. Se a descoberta local falhar, abra **Servidores** e informe `http://IP-DO-MAC:8081`. Para acesso remoto, o Fire Stick precisa de uma VPN/rota Tailscale funcional; o aplicativo não instala nem incorpora a VPN. Nunca configure a porta administrativa 8082.

O APK atual é de desenvolvimento, assinado localmente. Guarde `dist/firetv/debug.keystore` para manter a assinatura nas atualizações. Publicação em loja e assinatura de distribuição não foram configuradas.

## Compilar

Requer JDK 17 e Android SDK 35/build-tools 35.0.0. Gradle 8.11.1 está fixado pelo wrapper. Configure `JAVA_HOME` e `ANDROID_HOME`; use `GRADLE_USER_HOME` apontando para `dist/firetv/gradle-cache` para manter o cache no projeto.

Antes da primeira compilação, gere uma chave de desenvolvimento (não sobrescreva uma chave existente):

```sh
mkdir -p dist/firetv
keytool -genkeypair -keystore dist/firetv/debug.keystore -storepass android -alias androiddebugkey -keypass android -dname 'CN=Android Debug,O=Android,C=US' -keyalg RSA -keysize 2048 -validity 10000
cd firetv
./gradlew :app:assembleDebug :app:lintDebug
```

Saídas: `dist/firetv/app/outputs/apk/debug/app-debug.apk` e `dist/firetv/app/reports/lint-results-debug.html`. SDK, JDK e emulador instalados nesta máquina estão em `dist/firetv/tools`; não são versionados.

## Limites desta versão

A interface da TV não oferece gerenciamento de downloads ou fila manual. Transferências iniciadas antes da atualização continuam sob controle do Android. Não é receptor AirPlay e não aparece no seletor AirPlay do sistema ou em outros aplicativos; aparece na tela Transmitir do Bjorn. O anúncio de rede contém um token acessível à rede local, sem pareamento seguro. O servidor precisa estar disponível para transmitir. Leitores externos dependem de aplicativos instalados. O app pausa ao sair para a tela inicial; não há serviço de áudio em segundo plano.

Compilação e Android Lint foram executados. Em Android TV API 31/ARM64, foram verificados abertura de pasta e reprodução de dois vídeos consecutivos por HTTP. Em uma versão anterior também foram verificados download e reabertura offline com cópia local preservada. Codecs, áudio audível, desempenho, descoberta multicast e controle físico ainda precisam de validação no Fire Stick real.
