# Artefatos locais

Use esta pasta para builds locais e backups de migração. O runtime persistente do daemon fica em `dist/bjorn-server/runtime` neste checkout; configurações continuam em `~/Library/Application Support/Bjorn Server`. Sincronização fica em `.bjorn-sync.sqlite3` na biblioteca; não há chave de túnel Google no runtime atual.

Os produtos compilados não são versionados.

Use diretórios terminados em `.noindex` para novos builds e backups locais; guarde backups de apps em ZIP, não como bundles `.app` soltos. Xcode registra apps de desenvolvimento no LaunchServices mesmo fora de Aplicativos: após a validação, desregistre somente o bundle compilado com `lsregister -u CAMINHO_DO_APP`. Não execute esses bundles como instalação diária.

Os instaladores Mac usam `distribution-cache.noindex` e incluem `Instalar Bjorn.command`, que valida a assinatura da equipe e substitui o app em `/Applications`. Não escolha “Manter Ambos” ao usar um DMG antigo.
