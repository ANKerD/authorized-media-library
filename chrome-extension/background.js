chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: "send-bjorn",
      title: "Enviar ao Bjorn Server",
      contexts: ["link"],
      targetUrlPatterns: ["https://*.youtube.com/watch*", "https://*.youtube.com/playlist*", "https://*.youtube.com/shorts/*", "https://*.youtube.com/live/*", "https://youtu.be/*", "*://*/*.torrent*"]
    });
  });
});

async function sendYouTube(link, mediaKind = 'video', maxHeight = null) {
  let result;
  try {
    const url = new URL(link);
    const torrent = url.protocol === "magnet:" ? url.searchParams.getAll("xt").some(value => /^urn:btih:([a-f\d]{40}|[a-z2-7]{32})$/i.test(value)) : ["http:", "https:"].includes(url.protocol) && url.pathname.toLowerCase().endsWith(".torrent");
    const isVideo = url.hostname === "youtu.be" ? url.pathname.length > 1 : (url.pathname === "/watch" && url.searchParams.get("v")) || (url.pathname === "/playlist" && url.searchParams.get("list")) || /^\/(shorts|live)\/[^/]+/.test(url.pathname);
    if (url.username || url.password || (!torrent && (url.protocol !== "https:" || !["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"].includes(url.hostname) || !isVideo))) throw new Error("Escolha YouTube, magnet ou URL de arquivo .torrent.");
    const { server } = await chrome.storage.local.get("server");
    if (!server) throw new Error("Abra a extensão e configure o servidor antes de enviar pelo clique direito.");
    const endpoint = new URL(server);
    const allowed = await chrome.permissions.contains({ origins: [`${endpoint.protocol}//${endpoint.hostname}/*`] });
    if (!allowed) throw new Error("Abra a extensão e autorize o acesso ao servidor antes de enviar pelo clique direito.");
    const response = await fetch(`${server}/api/import`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id: crypto.randomUUID(), url: url.href, media_kind: mediaKind, max_height: maxHeight }),
      signal: AbortSignal.timeout(15000),
      redirect: "error",
      credentials: "omit"
    });
    const data = await response.json().catch(() => ({}));
    if (response.status !== 202) throw new Error(typeof data.detail === "string" ? data.detail : `Servidor respondeu HTTP ${response.status}.`);
    result = { ok: true, message: "Enviado ao servidor. Acompanhe o download no Bjorn Server.", url: url.href };
  } catch (error) {
    result = { ok: false, message: error.name === "TimeoutError" ? "O servidor não respondeu. Confira a fila antes de tentar novamente." : error.message === "Failed to fetch" ? "Sem acesso ao servidor. Confira o endereço, o Bjorn Server e o Tailscale." : error.message, url: link };
  }
  await chrome.storage.local.set({ lastSend: result });
  await chrome.action.setBadgeBackgroundColor({ color: result.ok ? "#187044" : "#b52138" });
  await chrome.action.setBadgeText({ text: result.ok ? "OK" : "!" });
  await chrome.action.setTitle({ title: result.message });
  return result;
}

chrome.contextMenus.onClicked.addListener(info => {
  if (info.menuItemId === "send-bjorn") chrome.windows.create({ url: chrome.runtime.getURL(`popup.html?url=${encodeURIComponent(info.linkUrl)}`), type: "popup", width: 430, height: 700 }).catch(console.error);
});

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (message.type !== "send-youtube" || sender.id !== chrome.runtime.id) return;
  sendYouTube(message.url, message.media_kind, message.max_height).then(respond).catch(error => respond({ ok: false, message: error.message }));
  return true;
});
