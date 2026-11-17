---
name: bjorn-release
description: Publicar, distribuir e instalar uma release assinada do Bjorn quando Anderson solicitar uma release explicitamente.
---

Use esta skill somente quando Anderson solicitar uma release, deploy, publicação ou instalação do Bjorn. Concluir uma tarefa, commitar ou fazer push não é um pedido de release.

No checkout do Bjorn, consulte `docs/architecture/distribution.md` e os scripts em `distribution/` antes de publicar. Não crie, configure ou use recursos GCP; não faça upload ao TestFlight como parte da release local.

Valide e envie a versão solicitada à branch principal. Verifique `python3 distribution/auto-release.py status` e o log `~/Library/Logs/Bjorn Releases/auto-release.log`; não inicie outra release enquanto houver uma em execução. Instale o serviço sob demanda com `python3 distribution/auto-release.py install` e acione-o com `python3 distribution/auto-release.py wake`. O serviço não executa por intervalo nem ao iniciar a sessão. Se uma etapa aguardar disponibilidade ou falhar, examine o estado e acione `wake` ou `retry` novamente conforme necessário durante a release solicitada.

Verifique a instalação e funcionamento do Desktop e Server neste Mac e do app no iPhone registrado; compilação ou publicação não comprovam instalação. Informe impedimentos e estados pendentes. O Server espera downloads e conversões terminarem antes de reiniciar. Preserve arquivos, bookmarks, keychains, assinaturas, instalação única e alterações não commitadas. Confira o inventário offline do iPhone antes e depois. Os artefatos locais são servidos pelo Bjorn Server em `/bjorn-releases/`; Deck e Fire TV exigem instalação pela página local.
