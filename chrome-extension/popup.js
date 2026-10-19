const form = document.querySelector("#share");
const link = document.querySelector("#url");
const serverField = document.querySelector("#server");
const button = document.querySelector("#send");
const status = document.querySelector("#status");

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
  if (tab?.url && /^https:\/\/(www\.|m\.|music\.)?(youtube\.com|youtu\.be)\//.test(tab.url)) link.value = tab.url;
  if (lastSend) show({ ...lastSend, message: `Último envio: ${lastSend.message}` });
}

form.addEventListener("submit", async event => {
  event.preventDefault();
  button.disabled = true;
  try {
    const url = new URL(link.value.trim());
    const hosts = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"];
    const isVideo = url.hostname === "youtu.be" ? url.pathname.length > 1 : (url.pathname === "/watch" && url.searchParams.has("v")) || (url.pathname === "/playlist" && url.searchParams.has("list")) || /^\/(shorts|live)\/[^/]+/.test(url.pathname);
    if (url.protocol !== "https:" || !hosts.includes(url.hostname) || url.username || url.password || !isVideo) throw new Error("Informe um link de vídeo ou playlist do YouTube.");
    const server = new URL(serverField.value.trim());
    if (!["http:", "https:"].includes(server.protocol) || server.username || server.password || server.pathname !== "/" || server.search || server.hash) throw new Error("Informe apenas o endereço do servidor e a porta, sem caminhos ou credenciais.");
    const granted = await chrome.permissions.request({ origins: [`${server.protocol}//${server.hostname}/*`] });
    if (!granted) throw new Error("Permita o acesso ao servidor para enviar o link.");
    await chrome.storage.local.set({ server: server.origin });
    show({ ok: true, message: "Enviando ao servidor…" });
    show(await chrome.runtime.sendMessage({ type: "send-youtube", url: url.href }));
  } catch (error) {
    show({ ok: false, message: error.message });
  } finally {
    button.disabled = false;
  }
});

load().catch(error => show({ ok: false, message: error.message }));
