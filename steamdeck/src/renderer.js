const state = { items: [], folders: [], path: [], downloads: {}, queue: [], playing: null, player: null, preload: null, dragging: null };
const $ = (selector) => document.querySelector(selector);
const connection = $("#connection"); const list = $("#list"); const crumbs = $("#crumbs"); const playerBox = $("#player"); const queue = $("#queue"); const notice = $("#notice"); const queueDialog = $("#queueDialog");
const icon = (value) => `<button class="icon ${value.className || ""}" title="${value.title}" aria-label="${value.title}">${value.symbol}</button>`;
const escape = (value) => String(value || "").replace(/[&<>"']/g, (character) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", "\"": "&quot;", "'": "&#39;" })[character]);
const folderContents = (id) => { const ids = new Set([id]); let changed = true; while (changed) { changed = false; state.folders.forEach((folder) => { if (ids.has(folder.parent_id) && !ids.has(folder.id)) { ids.add(folder.id); changed = true; } }); } return state.items.filter((item) => ids.has(item.folder_id)); };
const currentID = () => state.path.at(-1)?.id || null;
const statusLabel = (status) => status.state === "downloading" ? `${Math.round(status.downloaded / Math.max(status.expected, 1) * 100)}%` : status.state === "queued" ? "Na fila" : status.state === "failed" ? "Falhou" : "";
const progress = (status) => status.state === "downloading" || status.state === "queued" ? `<div class="progress"><i style="width:${status.expected ? Math.min(100, status.downloaded / status.expected * 100) : 12}%"></i></div>` : "";
const focusable = () => [...document.querySelectorAll("[data-controller], button:not([disabled]), input:not([disabled])")].filter((element) => !element.closest("[hidden]") && !element.closest("dialog:not([open])"));
const focusStep = (direction) => { const targets = focusable(); const index = targets.indexOf(document.activeElement); targets[(index + direction + targets.length) % targets.length]?.focus(); };
const goBack = () => { if (queueDialog.open) queueDialog.close(); else if (state.path.length) { state.path.pop(); render(); } else if (!playerBox.hidden) { state.player?.pause(); playerBox.hidden = true; } };
const gamepad = { buttons: [], vertical: 0 };
const nudgeRange = (direction) => { const input = document.activeElement; if (input?.matches('input[type="range"]')) { input[direction > 0 ? "stepUp" : "stepDown"](); input.dispatchEvent(new Event("input", { bubbles: true })); return true; } return false; };

function pollGamepad() {
  const pad = navigator.getGamepads && [...navigator.getGamepads()].find(Boolean);
  if (pad) {
    const pressed = (index) => Boolean(pad.buttons[index]?.pressed);
    const once = (index, action) => { if (pressed(index) && !gamepad.buttons[index]) action(); gamepad.buttons[index] = pressed(index); };
    once(0, () => document.activeElement?.click()); once(1, goBack); once(3, () => playerBox.querySelector("video")?.requestFullscreen()); once(9, openQueue);
    once(12, () => focusStep(-1)); once(13, () => focusStep(1)); once(14, () => nudgeRange(-1) || goBack()); once(15, () => nudgeRange(1) || document.activeElement?.click());
    const vertical = Math.abs(pad.axes[1] || 0) > .65 ? Math.sign(pad.axes[1]) : 0;
    if (vertical && !gamepad.vertical) focusStep(vertical); gamepad.vertical = vertical;
  }
  requestAnimationFrame(pollGamepad);
}

async function refresh() {
  connection.textContent = "Atualizando…";
  try {
    const data = await window.bjorn.load();
    state.items = data.items; state.folders = data.folders; state.downloads = data.downloads || {}; state.queue = data.queue || [];
    connection.className = data.online ? (data.transport === "web" ? "web" : "online") : "offline";
    connection.textContent = data.online ? (data.transport === "web" ? "Online pelo relay" : "Online na rede local") : "Offline — mostrando downloads";
  } catch { connection.className = "offline"; connection.textContent = "Offline — mostrando downloads"; notice.textContent = "Não foi possível atualizar a biblioteca"; }
  render();
}

function render() {
  const folderID = currentID(); const online = !connection.classList.contains("offline");
  $("#location").textContent = state.path.at(-1)?.name || "Biblioteca";
  crumbs.innerHTML = `<button data-home>‹ Biblioteca</button>${state.path.map((folder) => `<span>›</span><button data-folder="${escape(folder.id)}">${escape(folder.name)}</button>`).join("")}`;
  crumbs.querySelector("[data-home]").onclick = () => { state.path = []; render(); };
  crumbs.querySelectorAll("[data-folder]").forEach((button) => button.onclick = () => { state.path = state.path.slice(0, state.path.findIndex((folder) => folder.id === button.dataset.folder) + 1); render(); });
  const folders = state.folders.filter((folder) => folder.parent_id === folderID).sort((a, b) => a.name.localeCompare(b.name));
  const media = state.items.filter((item) => item.folder_id === folderID && (online || item.localURL));
  list.innerHTML = "";
  folders.forEach((folder) => list.append(folderRow(folder)));
  media.forEach((item) => list.append(mediaRow(item)));
  if (!folders.length && !media.length) list.innerHTML = `<p class="notice">${online ? "Nenhum arquivo nesta pasta" : "Não há arquivos offline nesta pasta"}</p>`;
  renderQueue();
}

function folderRow(folder) {
  const contents = folderContents(folder.id); const count = contents.filter((item) => item.status.state === "downloaded").length;
  const row = document.createElement("div"); row.className = "row folder"; row.tabIndex = 0; row.dataset.controller = "";
  row.innerHTML = `<div class="thumb">▰</div><div class="details"><div class="title">${escape(folder.name)}</div><div class="sub">${count}/${contents.length} disponíveis offline</div></div>${count ? icon({ title: "Remover downloads", symbol: "⌫" }) : ""}${count < contents.length ? icon({ title: "Baixar pasta", symbol: "⇩" }) : ""}<button class="icon" aria-label="Abrir ${escape(folder.name)}">›</button>`;
  const buttons = row.querySelectorAll("button"); const open = () => { state.path.push(folder); render(); };
  row.onclick = (event) => { if (!event.target.closest("button")) open(); };
  row.onkeydown = (event) => { if (["Enter", " "].includes(event.key)) { event.preventDefault(); open(); } };
  const last = buttons[buttons.length - 1]; last.onclick = open;
  if (count) buttons[0].onclick = (event) => { event.stopPropagation(); window.bjorn.removeFolder(folder.id); };
  if (count < contents.length) buttons[count ? 1 : 0].onclick = (event) => { event.stopPropagation(); window.bjorn.downloadFolder(folder.id); };
  return row;
}

function mediaRow(item) {
  const row = document.createElement("div"); const status = item.status; row.className = `row ${state.playing?.id === item.id ? "playing" : ""}`; row.draggable = true; row.tabIndex = 0; row.dataset.controller = "";
  const thumb = item.thumbnail_id ? `<img src="${escape(item.streamURL?.replace(`/api/media/${item.id}`, `/api/media/${item.thumbnail_id}`))}" />` : item.content_type.startsWith("audio/") ? "♬" : "▶";
  const action = status.state === "downloaded" ? icon({ title: "Remover download", symbol: "⌫" }) : status.state === "downloading" || status.state === "queued" ? icon({ title: status.state === "downloading" ? "Baixando" : "Na fila", symbol: "↻", className: "spinning" }) : icon({ title: status.state === "failed" ? "Tentar novamente" : "Baixar", symbol: status.state === "failed" ? "⇩̸" : "⇩" });
  row.innerHTML = `<div class="thumb">${thumb}</div><div class="details"><div class="title">${escape(item.title)}</div><div class="sub">${statusLabel(status)}</div>${progress(status)}</div>${action}<button class="icon" aria-label="Ordenar">⋮</button>`;
  row.onclick = (event) => { if (!event.target.closest("button")) play(item); };
  row.onkeydown = (event) => { if (["Enter", " "].includes(event.key)) { event.preventDefault(); play(item); } };
  const buttons = row.querySelectorAll("button"); if (["downloaded", "notDownloaded", "failed"].includes(status.state)) buttons[0].onclick = (event) => { event.stopPropagation(); status.state === "downloaded" ? window.bjorn.remove(item.id) : window.bjorn.download(item.id); };
  row.ondragstart = () => { state.dragging = item; }; row.ondragover = (event) => event.preventDefault(); row.ondrop = async (event) => { event.preventDefault(); if (!state.dragging || state.dragging.id === item.id) return; const ordered = state.items.filter((value) => value.folder_id === item.folder_id); ordered.splice(ordered.indexOf(state.dragging), 1); ordered.splice(ordered.indexOf(item), 0, state.dragging); await window.bjorn.reorder(item.folder_id, ordered.map((value) => value.id)); await refresh(); };
  return row;
}

async function play(item) {
  if (state.playing?.id === item.id) { state.player.paused ? state.player.play() : state.player.pause(); return; }
  const url = item.localURL || item.streamURL; if (!url) return;
  if (!item.localURL) window.bjorn.download(item.id);
  state.player?.pause(); state.preload?.remove(); const tag = item.content_type.startsWith("audio/") ? "audio" : "video"; let resume = 0;
  playerBox.hidden = false; playerBox.innerHTML = `<div><${tag} controls preload="auto"></${tag}></div><div class="now"><h1>${escape(item.title)}</h1><p>${item.content_type.startsWith("audio/") ? "Áudio" : "Vídeo"}${item.localURL ? " · Disponível offline" : " · Streaming enquanto baixa"}</p><input class="time" type="range" min="0" max="1" step=".001" value="0" /><div class="controls"><button class="toggle">⏯</button><input class="speed-slider" type="range" min=".5" max="4" step=".05" value="1" aria-label="Velocidade" /><div class="speed">${[1, 1.5, 2, 3, 4].map((rate) => `<button data-rate="${rate}">${rate}x</button>`).join("")}</div></div></div>`;
  const media = playerBox.querySelector(tag); state.playing = item; state.player = media; media.src = url; const slider = playerBox.querySelector(".time"); const playback = { lastSaved: 0 };
  const savePosition = (force = false) => { if (force || media.currentTime - playback.lastSaved >= 10) { playback.lastSaved = media.currentTime; window.bjorn.saveProgress(item.id, media.currentTime); } };
  media.onloadedmetadata = () => { if (resume > 0) media.currentTime = Math.min(resume, media.duration || resume); };
  media.ontimeupdate = () => { slider.value = media.duration ? media.currentTime / media.duration : 0; savePosition(); };
  media.onpause = () => savePosition(true);
  media.onended = () => { window.bjorn.complete(item.id); window.bjorn.saveProgress(item.id, 0); const index = state.items.findIndex((value) => value.id === item.id); const next = state.items.slice(index + 1).find((value) => value.localURL || value.streamURL); if (next) play(next); };
  slider.oninput = () => { if (media.duration) media.currentTime = Number(slider.value) * media.duration; }; playerBox.querySelector(".toggle").onclick = () => media.paused ? media.play() : media.pause(); const speedSlider = playerBox.querySelector(".speed-slider"); const setSpeed = (rate) => { media.playbackRate = rate; speedSlider.value = rate; playerBox.querySelectorAll("[data-rate]").forEach((button) => button.classList.toggle("active", Number(button.dataset.rate) === rate)); }; speedSlider.oninput = () => setSpeed(Number(speedSlider.value)); playerBox.querySelectorAll("[data-rate]").forEach((button) => button.onclick = () => setSpeed(Number(button.dataset.rate))); setSpeed(1);
  media.play().catch(() => { notice.textContent = "Não foi possível reproduzir esta mídia"; }); window.bjorn.progress(item.id).then((seconds) => { resume = seconds; if (resume > 0 && media.readyState) media.currentTime = Math.min(resume, media.duration || resume); });
  if (navigator.mediaSession) { navigator.mediaSession.metadata = new MediaMetadata({ title: item.title }); navigator.mediaSession.setActionHandler("play", () => media.play()); navigator.mediaSession.setActionHandler("pause", () => media.pause()); navigator.mediaSession.setActionHandler("seekto", ({ seekTime }) => { media.currentTime = seekTime; }); navigator.mediaSession.setActionHandler("nexttrack", () => { const next = state.items.slice(state.items.indexOf(item) + 1).find((value) => value.localURL || value.streamURL); if (next) play(next); }); navigator.mediaSession.setActionHandler("previoustrack", () => { const previous = state.items.slice(0, state.items.indexOf(item)).reverse().find((value) => value.localURL || value.streamURL); if (previous) play(previous); }); }
  const next = state.items.slice(state.items.indexOf(item) + 1).find((value) => value.localURL || value.streamURL); if (next) { state.preload = document.createElement(next.content_type.startsWith("audio/") ? "audio" : "video"); state.preload.preload = "auto"; state.preload.src = next.localURL || next.streamURL; state.preload.hidden = true; document.body.append(state.preload); }
  render();
}

function renderQueue() { const active = state.items.filter((item) => ["downloading", "queued"].includes(item.status.state)); queue.hidden = !active.length; if (active.length) queue.textContent = `⇩ ${active[0].title} · ${active.filter((item) => item.status.state === "downloading").length} em andamento · ${active.filter((item) => item.status.state === "queued").length} na fila`; queue.onclick = openQueue; }
function openQueue() { const queued = state.queue.map((id) => state.items.find((item) => item.id === id)).filter(Boolean); $("#queueItems").innerHTML = queued.length ? queued.map((item) => `<div class="queue-item"><span>${escape(item.title)}</span><button data-priority="${item.id}">Priorizar</button></div>`).join("") : "<p class=\"notice\">Nenhum download aguardando.</p>"; $("#queueItems").querySelectorAll("[data-priority]").forEach((button) => button.onclick = () => window.bjorn.prioritize(button.dataset.priority)); if (!queueDialog.open) queueDialog.showModal(); }

function fillSettings(value) { ["manualServer", "cloudURLs", "cloudToken", "quotaGB"].forEach((key) => $(`#${key}`).value = value[key] ?? ""); $("#autoSync").checked = value.autoSync; }
$("#save").onclick = async () => { const value = Object.fromEntries(["manualServer", "cloudURLs", "cloudToken", "quotaGB"].map((key) => [key, $(`#${key}`).value])); value.autoSync = $("#autoSync").checked; await window.bjorn.saveSettings(value); notice.textContent = "Configuração salva"; refresh(); };
$("#closeQueue").onclick = () => queueDialog.close();
window.bjorn.onDownload((update) => { state.downloads = update.downloads; state.queue = update.queue || []; state.items = state.items.map((item) => ({ ...item, localURL: update.localURLs[item.id] || null, status: update.localURLs[item.id] ? { state: "downloaded" } : update.downloads[item.id] || { state: "notDownloaded" } })); render(); if (queueDialog.open) openQueue(); });
window.addEventListener("gamepadconnected", () => { notice.textContent = "Controle conectado · A seleciona · B volta"; });
window.addEventListener("gamepaddisconnected", () => { notice.textContent = "Controle desconectado"; gamepad.buttons = []; gamepad.vertical = 0; });
pollGamepad();
(async () => { fillSettings(await window.bjorn.settings()); refresh(); })();
setInterval(refresh, 5000);
