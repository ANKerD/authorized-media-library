const form = document.querySelector("#share");
const link = document.querySelector("#url");
const serverField = document.querySelector("#server");
const button = document.querySelector("#send");
const status = document.querySelector("#status");
const kind = document.querySelector("#kind");
const resolution = document.querySelector("#resolution");
const resolutionLabel = document.querySelector("#resolution-label");
let previewKey = "";
function needsVideo() { return kind.value === "video" && !/^magnet:|\.torrent(?:[?#]|$)/i.test(link.value); }
function resetPreview() {
  previewKey = "";
  resolution.hidden = resolutionLabel.hidden = true;
  resolution.replaceChildren();
  button.textContent = needsVideo() ? "Consultar vídeo" : "Enviar para baixar";
}
for (const input of [link, kind, serverField]) input.addEventListener("input", resetPreview);

function show(result) {
  status.textContent = result.message;
  status.dataset.ok = String(result.ok);
}

async function load() {
  await chrome.action.setBadgeText({ text: "" });
  const [{ server, lastSend }, [tab]] = await Promise.all([
    chrome.storage.local.get(["server", "lastSend"]),
    chrome.tabs.query({ active: true, currentWindow: true })
  ]);
  serverField.value = server || "http://localhost:8081";
  if (tab?.url && /^https?:\/\//.test(tab.url)) link.value = tab.url;
  const shared = new URLSearchParams(location.search).get("url");
  if (shared) link.value = shared;
  resetPreview();
  if (lastSend) show({ ...lastSend, message: `Último envio: ${lastSend.message}` });
}

form.addEventListener("submit", async event => {
  event.preventDefault();
  button.disabled = true;
  try {
    const url = new URL(link.value.trim());
    const server = new URL(serverField.value.trim());
    if (!["http:", "https:"].includes(server.protocol) || server.username || server.password || server.pathname !== "/" || server.search || server.hash) throw new Error("Informe apenas o endereço do servidor e a porta, sem caminhos ou credenciais.");
    const granted = await chrome.permissions.request({ origins: [`${server.protocol}//${server.hostname}/*`] });
    if (!granted) throw new Error("Permita o acesso ao servidor para enviar o link.");
    await chrome.storage.local.set({ server: server.origin });
    const key = `${server.origin}|${url.href}`;
    if (needsVideo() && previewKey !== key) {
      previewKey = key;
      show({ ok: true, message: "Consultando resoluções e tamanho dos arquivos…" });
      const response = await fetch(`${server.origin}/api/import/preview`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ url: url.href }), signal: AbortSignal.timeout(180000), redirect: "error", credentials: "omit" });
      const data = await response.json();
      if (!response.ok) {
        previewKey = key;
        button.textContent = "Tentar baixar";
        show({ ok: false, message: "Resoluções indisponíveis. Clique novamente para o servidor tentar baixar o link." });
        return;
      }
      resolution.replaceChildren(new Option("Melhor qualidade disponível", ""));
      for (const option of data.resolutions) {
        const size = option.estimated_bytes == null ? "tamanho indisponível" : `≈ ${(option.estimated_bytes / 1e6).toLocaleString("pt-BR", { maximumFractionDigits: 0 })} MB`;
        resolution.add(new Option(`${option.height}p · ${size}`, option.height));
      }
      resolution.hidden = resolutionLabel.hidden = false;
      previewKey = key;
      button.textContent = "Enviar para baixar";
      show({ ok: true, message: `${data.title} · ${data.count} item(ns). O tamanho pode variar após o processamento.` });
      return;
    }
    show({ ok: true, message: "Enviando ao servidor…" });
    show(await chrome.runtime.sendMessage({ type: "send-url", url: url.href, media_kind: kind.value, max_height: needsVideo() && resolution.value ? Number(resolution.value) : null }));
  } catch (error) {
    if (previewKey) button.textContent = "Tentar baixar";
    show({ ok: false, message: error.message });
  } finally {
    button.disabled = false;
  }
});

load().catch(error => show({ ok: false, message: error.message }));
