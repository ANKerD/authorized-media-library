# Bjorn sem Google

Bonjour atende a rede local. Fora dela, os clientes tentam os endereços privados configurados, mantendo a biblioteca unificada. O app oficial Tailscale deve estar conectado no servidor e no cliente. Não use Funnel nem abra portas no roteador.

## Configurar

1. Instale Tailscale no Mac, iPhone/iPad e Deck e faça login. No Deck, siga a instalação Linux oficial e habilite `tailscaled` no boot. O daemon Bjorn inicia no login do macOS; o Mac precisa permanecer ligado e sem suspensão para servir mídia.
2. Habilite MagicDNS no Tailscale e consulte o nome do servidor em `tailscale status`. Use o nome curto, por exemplo `http://nome-do-mac:8081`, em **Configurações → Acesso remoto** no Mobile/Desktop ou **Bjorn Servers no Tailscale** no Deck. É possível informar vários servidores, um por linha. No Mac de Anderson o endereço é `http://macbook-air-de-andiso:8081`. Não grave esse endereço como padrão de outros usuários.

   No iPhone, use o nome curto, não o IP nem o domínio completo `*.ts.net` com HTTP: a configuração ATS atual permite nomes locais/não qualificados, mas bloqueia esses outros endereços com erro `-1022`. O tráfego remoto continua protegido pelo Tailscale. Se o nome não resolver, confira MagicDNS e a conexão VPN no cliente. Bonjour continua sendo a primeira opção na LAN.
3. Na política Tailscale, permita somente `tcp:8081` para o IP do servidor a partir dos dispositivos autorizados. Regras são aditivas: uma regra global permitindo `*:*` precisa ser restringida, não basta acrescentar outra específica. Preserve as regras de outros equipamentos antes de salvar. Não habilite Tailscale SSH, exit node ou subnet routing para o Bjorn. A administração do daemon permanece em `127.0.0.1:8082`.
4. Desligue o Wi-Fi do iPhone e teste biblioteca, streaming, download e retomada. Reconecte o Wi-Fi para conferir Bonjour e AirPlay.

Referências: https://tailscale.com/download e https://tailscale.com/docs/features/access-control.

O Tailscale criptografa o tráfego entre dispositivos. A API do Bjorn não é pública: quem recebe acesso à porta 8081 pode consultar e alterar a biblioteca/sincronização. Não exponha essa porta à internet nem compartilhe acesso com pessoas não autorizadas. O Tailscale pode usar relay; a velocidade deve ser medida na rede real.

## Dados e sincronização

O servidor guarda `.bjorn-sync.sqlite3` na pasta da biblioteca, fora do catálogo. Inclua nos backups. Com o daemon ligado, use `.backup` do SQLite; não copie só o arquivo principal enquanto há gravações WAL.

As APIs `/api/media/{id}/progress` e `/api/devices/{device}/downloads` agora são locais. Os IDs são mantidos. Progresso continua sendo o maior valor recebido, não o último seek. A intenção de downloads é específica de cada dispositivo. Remoções manuais não devem ser desfeitas por uma lista antiga. Escritas pendentes são persistidas nos clientes e reenviadas na reconexão.

Cada servidor responde apenas pela própria biblioteca; não há replicação entre servidores. Downloads e catálogo permanecem quando um servidor fica offline. Exclusões só são propagadas após receber com sucesso o catálogo daquele servidor.

AirPlay local continua usando `airplay_base` e HLS no IP LAN do Mac. Uma TV sem Tailscale não acessa o endereço privado fora de sua rede; acesso remoto pelo celular não comprova AirPlay remoto.

## Migrar antes de desligar o Google

Com `gcloud` autenticado, usando o Python do runtime:

```sh
dist/bjorn-server/runtime/.venv/bin/python bjorn-server/migrate-google-sync.py \
  --project media-library-1791402954 \
  --root '/Users/andiso/Downloads/Bjorn Content' \
  --backup dist/migration/google-sync-backup.json
```

O backup é privado e não versionado. O script recusa sobrescrever um backup, mantém as chaves existentes, importa progresso pelo máximo e não sobrescreve configurações SQLite existentes. Repetir exige outro nome de backup. Descoberta antiga fica arquivada, não é usada para Tailscale.

Antes de encerrar recursos: atualizar os clientes, validar acesso celular, sincronização entre dispositivos, reinício/offline e AirPlay. Depois inventariar **somente** `media-library-1791402954`: Cloud Run, Firestore, Artifact Registry, buckets, segredos e triggers. Não alterar Caatinga. Preservar arquivos antigos antes de excluir buckets. Conferir faturamento posteriormente, pois o painel tem atraso.

Teste curto: `python bjorn-server/check-local-sync.py`. Usa uma biblioteca temporária e verifica progresso concorrente, isolamento de owner, intenção por dispositivo e persistência após reiniciar.

## Bibliotecas de amigos

Cada pessoa instala o Bjorn Server no próprio Mac, escolhe sua pasta de mídia e um nome de biblioteca. Instalações novas geram um ID próprio; preserve o ID de servidores existentes para manter downloads e progresso associados à biblioteca correta. Não copie o arquivo `settings.json` de outro servidor.

O dono compartilha o computador pelo Tailscale com os amigos autorizados e informa o endereço acessível por eles, como `http://100.x.y.z:8081`. Use a configuração de acesso do Tailscale para permitir ou revogar o acesso à porta 8081. O Bjorn não gera tokens de convite: o controle de acesso continua sendo o Tailscale.

No cliente, abra **Configurações → Servidores → Adicionar servidor**. Endereços antigos são preservados. O cliente combina os catálogos, mostra o estado de cada servidor e permite filtrar a biblioteca pelo nome do servidor. Se houver vários, escolha também o servidor para novos links compartilhados. Importações já associadas a um servidor continuam vinculadas a ele. Remover um endereço não apaga downloads e não bloqueia a descoberta automática desse servidor na mesma rede.
