let sending = false;

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (message.type !== "send-youtube" || sender.id !== chrome.runtime.id) return;
  if (sending) { respond({ ok: false, message: "Há um envio em andamento." }); return; }
  sending = true;
  (async () => {
    let result;
    try {
      const { server } = await chrome.storage.local.get("server");
      const response = await fetch(`${server}/api/import/youtube`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ url: message.url }),
        signal: AbortSignal.timeout(15000),
        redirect: "error",
        credentials: "omit"
      });
      const data = await response.json().catch(() => ({}));
      if (response.status !== 202) throw new Error(typeof data.detail === "string" ? data.detail : `Servidor respondeu HTTP ${response.status}.`);
      result = { ok: true, message: "Enviado ao servidor. Acompanhe o download no Bjorn Server.", url: message.url };
    } catch (error) {
      result = { ok: false, message: error.name === "TimeoutError" ? "O servidor não respondeu. Confira a conexão antes de tentar novamente." : error.message === "Failed to fetch" ? "Sem acesso ao servidor. Confira o endereço, o Bjorn Server e o Tailscale." : error.message, url: message.url };
    } finally {
      sending = false;
    }
    await chrome.storage.local.set({ lastSend: result });
    respond(result);
  })().catch(error => { sending = false; respond({ ok: false, message: error.message }); });
  return true;
});
