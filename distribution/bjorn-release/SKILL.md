---
name: bjorn-release
description: Compilar e distribuir versões assinadas do Bjorn pela rede local e atualizar os aparelhos registrados. Use ao concluir alterações ou publicar uma versão do Bjorn.
---

Use o checkout do Bjorn e consulte `docs/architecture/distribution.md`, `distribution/auto-release.py`, `distribution/release.py` e `distribution/package-mac.sh` antes de publicar. Não crie, configure ou use recursos GCP para este projeto.

Após validar, commitar e enviar a mudança para main, execute `python3 distribution/auto-release.py wake`. O LaunchAgent prepara os artefatos assinados no Mac e os instala quando possível. Consulte `python3 distribution/auto-release.py status` e `~/Library/Logs/Bjorn Releases/auto-release.log`; não afirme que uma versão foi instalada sem conferir. O Server espera downloads e conversões terminarem antes de reiniciar. Preserve arquivos, bookmarks, keychains, identidades de assinatura, instalação única e alterações não commitadas.

Os artefatos ficam em `~/Library/Application Support/Bjorn Releases/local`, servidos pelo Bjorn Server em `/bjorn-releases/` na LAN ou Tailscale. Mac usa Developer ID e assinatura com carimbo de tempo; mantenha a chave Sparkle e o keystore Android existentes. O iPhone registrado usa exportação assinada e instalação direta; confirme perfil, identidade e inventário offline antes e depois. A instalação e o funcionamento em um aparelho não são comprovados pela compilação. O Deck e o Fire TV não têm atualização automática local implementada; instale pela página local.

Ao investigar falhas, preserve os jobs e estados existentes e evite compilar ou publicar simultaneamente. O serviço local usa `distribution/auto-release.py install` para instalação. Não publique no GCP nem faça upload ao TestFlight como parte da release local.
