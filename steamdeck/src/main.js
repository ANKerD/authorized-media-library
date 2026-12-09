const { app, BrowserWindow, ipcMain, shell, dialog } = require("electron");
const { once } = require("events");
const { Bonjour } = require("bonjour-service");
const { randomUUID } = require("crypto");
const { createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } = require("fs");
const { readdir, lstat } = require("fs/promises");
const { createServer } = require("http");
const { extname, join, resolve } = require("path");
const subtitleDelta = require('./subtitle-delta');
let syncingSubtitles = false;
const subtitleAttempts = new Map();

let window;
let settings;
let state;
let routes = new Map();
let queue = [];
let active = new Set();
let aborters = new Map();
let cachePort;
const maximumDownloads = 6;

const readJSON = (file, fallback) => { try { return JSON.parse(readFileSync(file, "utf8")); } catch { return fallback; } };
const writeJSON = (file, value) => { writeFileSync(`${file}.tmp`, JSON.stringify(value, null, 2)); renameSync(`${file}.tmp`, file); };
const dataFile = (name) => join(app.getPath("userData"), name);
const baseSettings = () => ({ privateServers: "", manualServer: "", quotaGB: 0, autoSync: true, libraryPath: join(app.getPath("downloads"), "Bjorn") });
const baseState = () => ({ deviceID: randomUUID(), items: [], folders: [], files: {}, wanted: [], removed: [], downloads: {}, progress: {}, pendingProgress: [], dirtyWanted: [] });
const save = () => { writeJSON(dataFile("settings.json"), settings); writeJSON(dataFile("state.json"), state); };
const tell = () => window?.webContents.send("download:progress", { downloads: state.downloads, localURLs: Object.fromEntries(Object.entries(state.files).filter(([, file]) => existsSync(file.path)).map(([id]) => [id, localURL(id)])), localSizes: Object.fromEntries(Object.entries(state.files).map(([id, file]) => [id, diskBytes(file.path)])), queue: [...queue].reverse(), active: [...active] });
const trim = (value) => String(value || "").replace(/\/$/, "");
const request = async (url, options = {}) => {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), options.timeout || 8000);
  try {
    const response = await fetch(url, { ...options, signal: controller.signal });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    return response;
  } finally { clearTimeout(timer); }
};
const routeURL = (route, path) => {
  const url = new URL(`${route.base}${path}`);
  return url.toString();
};
const itemURL = (item) => routeURL(routes.get(item.server_id), `/api/media/${item.id}`);
const mediaPath = (item) => join(settings.libraryPath, `${item.id}${extname(item.sort_key) || ".media"}`);
const localURL = (id) => `http://127.0.0.1:${cachePort}/media/${id}`;
const contentType = (path) => ({ ".m4a": "audio/mp4", ".mp3": "audio/mpeg", ".mp4": "video/mp4", ".webm": "video/webm" }[extname(path).toLowerCase()] || "application/octet-stream");
const downloaded = (item) => state.files[item.id] && existsSync(state.files[item.id].path);
const allocated = (stat) => typeof stat.blocks === "number" ? stat.blocks * 512 : stat.size;
const diskBytes = (path) => {
  try {
    const stat = statSync(path);
    return stat.isFile() ? allocated(stat) : null;
  } catch { return null; }
};

async function storageUsage() {
  const library = resolve(settings.libraryPath);
  const profile = resolve(app.getPath("userData"));
  const entries = new Map(Object.entries(state.files).map(([id, file]) => [resolve(file.path), id]));
  const usage = { items: [], downloads: 0, cache: 0, temporary: 0, untracked: 0, other: 0, complete: true };
  const titles = new Map(state.items.map((item) => [item.id, item.title]));
  const visited = new Set();
  async function count(path, category) {
    if (visited.has(path)) return;
    visited.add(path);
    try {
      const stat = await lstat(path);
      if (!stat.isFile()) return;
      const size = allocated(stat), id = entries.get(path);
      if (id) {
        usage.items.push({ id, title: titles.get(id), size });
        usage.downloads += size;
      } else {
        usage[category] += size;
      }
    } catch (error) {
      if (error.code !== "ENOENT") usage.complete = false;
    }
  }
  async function scan(path, inLibrary, folders = []) {
    try {
      for (const entry of await readdir(path, { withFileTypes: true })) {
        const child = join(path, entry.name);
        if (child === (inLibrary ? profile : library)) continue;
        const next = [...folders, entry.name];
        if (!inLibrary && entry.isDirectory()) await scan(child, false, next);
        if (!entry.isFile()) continue;
        if (inLibrary && !/^[a-z0-9_-]{16,}(?:\.|$)/i.test(entry.name) && !entries.has(child)) continue;
        const category = /\.(part|tmp)$/.test(entry.name) ? "temporary"
          : inLibrary ? "untracked"
          : next.some((name) => /^(cache|code cache|gpucache|dawncache|dawn.*cache)$/i.test(name)) ? "cache" : "other";
        await count(child, category);
      }
    } catch (error) {
      if (error.code !== "ENOENT") usage.complete = false;
    }
  }
  await scan(library, true);
  await scan(profile, false);
  for (const path of entries.keys()) await count(path, "downloads");
  usage.items.sort((a, b) => b.size - a.size);
  usage.total = usage.downloads + usage.cache + usage.temporary + usage.untracked + usage.other;
  return usage;
}

const status = (item) => downloaded(item) ? { state: "downloaded", downloaded: state.files[item.id].size, expected: state.files[item.id].size } : state.downloads[item.id] || { state: "notDownloaded", downloaded: 0, expected: 0 };
const serialiseItem = (item) => ({ ...item, localSize: state.files[item.id] ? diskBytes(state.files[item.id].path) : null, subtitle_error: state.files[item.id]?.subtitleError, isAvailable: routes.has(item.server_id), status: status(item), localURL: downloaded(item) ? localURL(item.id) : null, streamURL: routes.has(item.server_id) ? itemURL(item) : null });
const cacheBytes = () => Object.values(state.files).reduce((sum, file) => sum + (existsSync(file.path) ? file.size : 0), 0);
const quotaBytes = () => settings.quotaGB > 0 ? settings.quotaGB * 1024 ** 3 : Infinity;
const deleteExpired = () => {
  const cutoff = Date.now() - 12 * 60 * 60 * 1000;
  for (const [id, file] of Object.entries(state.files)) if (file.completedAt && file.completedAt < cutoff) remove(id, false);
};
const remove = (id, manual = true) => {
  aborters.get(id)?.abort(); aborters.delete(id); queue = queue.filter((value) => value !== id);
  const file = state.files[id];
  if (file?.path && existsSync(file.path)) rmSync(file.path, { force: true });
  delete state.files[id]; delete state.downloads[id];
  state.wanted = state.wanted.filter((value) => value !== id);
  const serverID = state.items.find((item) => item.id === id)?.server_id;
  if (serverID && !state.dirtyWanted.includes(serverID)) state.dirtyWanted.push(serverID);
  if (manual && !state.removed.includes(id)) state.removed.push(id);
  save(); tell();
};


async function discover() {
  return new Promise((resolve) => {
    const found = new Map(); const bonjour = new Bonjour();
    const browser = bonjour.find({ type: "bjorn", protocol: "tcp" }, (service) => {
      const id = service.txt?.node_id?.toString();
      if (id && service.host) found.set(id, { id, endpoint: `http://${service.host}:${service.port}` });
    });
    setTimeout(() => { browser.stop(); bonjour.destroy(); resolve([...found.values()]); }, 1800);
  });
}

async function fetchLibrary(base) {
  const url = new URL(`${base}/api/library`);
  return (await request(url)).json();
}

async function remoteWanted(serverID) {
  const route = routes.get(serverID); if (!route?.controlBase) return;
  if (state.dirtyWanted.includes(serverID)) { await saveWanted(serverID); return; }
  const url = new URL(`${route.controlBase}/api/devices/${state.deviceID}/downloads`);
  url.searchParams.set("owner_id", serverID);
  try {
    const value = await (await request(url)).json();
    if (value.configured) state.wanted = [...new Set([...state.wanted, ...value.media_ids.filter((id) => !state.removed.includes(id))])];
    else await saveWanted(serverID);
  } catch { /* Offline cache remains authoritative until a server returns. */ }
}

async function saveWanted(serverID) {
  const route = routes.get(serverID); if (!route?.controlBase) return;
  try {
    const ids = state.wanted.filter((id) => state.items.some((item) => item.id === id && item.server_id === serverID)).sort();
    await request(`${route.controlBase}/api/devices/${state.deviceID}/downloads`, { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ owner_id: serverID, media_ids: ids }) });
    if (JSON.stringify(ids) === JSON.stringify(state.wanted.filter((id) => state.items.some((item) => item.id === id && item.server_id === serverID)).sort())) state.dirtyWanted = state.dirtyWanted.filter((id) => id !== serverID);
    save();
  } catch { /* It will be retried on the next refresh. */ }
}

async function syncSubtitles() {
  if (syncingSubtitles) return;
  syncingSubtitles = true;
  try {
    for (const item of state.items) {
      const file = state.files[item.id];
      if (!downloaded(item) || !routes.has(item.server_id) || !item.revision || file.revision === item.revision || !/\.(mp4|mov|m4v)$/i.test(item.sort_key) || item.processing_state !== 'ready' || Date.now() - (subtitleAttempts.get(item.id) || 0) < 60000) continue;
      subtitleAttempts.set(item.id, Date.now());
      let staged;
      try {
        const sourceStat = statSync(file.path);
        if (sourceStat.size !== file.size && sourceStat.size !== item.size) throw new Error('Arquivo incompleto');
        file.subtitleError = 'Atualizando legendas…'; tell();
        const base = await subtitleDelta.digest(file.path);
        const url = new URL(itemURL(item) + '/subtitle-patch');
        url.searchParams.set('base', base); url.searchParams.set('size', sourceStat.size);
        const plan = await (await request(url, { timeout: 300000 })).json();
        if (plan.base_sha256 !== base || plan.revision !== item.revision || plan.size !== item.size) throw new Error('Versão incompatível');
        if (cacheBytes() - file.size + plan.size > quotaBytes()) throw new Error('Cota atingida');
        staged = await subtitleDelta.apply(plan, file.path, sourceStat.size);
        if (state.files[item.id] !== file || !existsSync(file.path)) continue;
        const currentStat = statSync(file.path);
        if (sourceStat.size !== currentStat.size || sourceStat.mtimeMs !== currentStat.mtimeMs || sourceStat.ino !== currentStat.ino) continue;
        if (staged) renameSync(staged, file.path);
        file.size = plan.size; file.revision = plan.revision; delete file.subtitleError;
      } catch { file.subtitleError = 'Não foi possível atualizar legendas; vídeo local preservado.'; }
      finally { if (staged && existsSync(staged)) rmSync(staged); save(); tell(); }
    }
  } finally { syncingSubtitles = false; }
}

async function load() {
  deleteExpired(); const nextRoutes = new Map(); const catalogues = [];
  const discovered = await discover();
  state.localServers ||= {};
  const local = [...discovered, ...Object.entries(state.localServers).filter(([id]) => !discovered.some((server) => server.id === id)).map(([id, endpoint]) => ({ id, endpoint }))];
  for (const server of local) try {
    const library = await fetchLibrary(server.endpoint);
    if (library.server_id !== server.id || nextRoutes.has(server.id)) continue;
    state.localServers[server.id] = server.endpoint;
    catalogues.push(library);
    nextRoutes.set(library.server_id, { base: server.endpoint, remote: false, controlBase: server.endpoint });
  } catch { /* Continue with another peer. */ }
  for (const base of `${settings.manualServer}\n${settings.privateServers}`.split(/[\s,]+/).map(trim).filter((value) => /^https?:\/\//.test(value))) try {
    const library = await fetchLibrary(base);
    if (!nextRoutes.has(library.server_id)) { catalogues.push(library); nextRoutes.set(library.server_id, { base, remote: true, controlBase: base }); }
  } catch { /* Keep cached media for unreachable servers. */ }
  routes = nextRoutes;
  if (catalogues.length) {
    const connected = new Set(routes.keys());
    const offlineFolderIDs = new Set(state.items.filter((item) => !connected.has(item.server_id)).map((item) => item.folder_id));
    const offlineFolders = new Set();
    for (let id of offlineFolderIDs) while (id && !offlineFolders.has(id)) { offlineFolders.add(id); id = state.folders.find((folder) => folder.id === id)?.parent_id; }
    state.items = [...state.items.filter((item) => !connected.has(item.server_id)), ...catalogues.flatMap((catalogue) => catalogue.media)];
    state.folders = [...state.folders.filter((folder) => folder.server_id ? !connected.has(folder.server_id) : offlineFolders.has(folder.id)), ...catalogues.flatMap((catalogue) => catalogue.folders.map((folder) => ({ ...folder, server_id: catalogue.server_id })))];
    const live = new Set(state.items.map((item) => item.id));
    for (const id of new Set([...Object.keys(state.files), ...state.wanted, ...queue])) if (!live.has(id)) remove(id, false);
    for (const id of routes.keys()) await remoteWanted(id);
    for (const id of [...state.pendingProgress]) if (state.items.some((item) => item.id === id && routes.has(item.server_id))) await saveProgress(id, state.progress[id]);
    save(); void syncSubtitles(); for (const id of state.wanted) if (settings.autoSync || ["queued", "downloading"].includes(state.downloads[id]?.state)) start(id);
  }
  return { items: state.items.map(serialiseItem), folders: state.folders, progress: state.progress, durations: state.durations || {}, online: catalogues.length > 0, transport: [...routes.values()].every((route) => route.remote) ? "web" : "local", settings, queue: [...queue].reverse(), downloads: state.downloads };
}

function start(id, priority = false) {
  const item = state.items.find((value) => value.id === id);
  if (!item || downloaded(item) || active.has(id)) return;
  const queued = queue.indexOf(id);
  if (queued >= 0) {
    if (priority) queue.push(queue.splice(queued, 1)[0]);
    if (priority) preempt(id);
    tell(); pump();
    return;
  }
  state.removed = state.removed.filter((value) => value !== id);
  if (!state.wanted.includes(id)) state.wanted.push(id);
  if (!state.dirtyWanted.includes(item.server_id)) state.dirtyWanted.push(item.server_id);
  saveWanted(item.server_id);
  state.downloads[id] = { state: "queued", downloaded: 0, expected: item.size || 0 }; queue.push(id);
  if (priority) preempt(id);
  save(); tell(); pump();
}

function preempt(id) {
  if (active.size < maximumDownloads || active.has(id)) return;
  const displaced = [...active].find((value) => value !== id);
  const controller = aborters.get(displaced);
  if (controller) { controller.requeue = true; controller.abort(); }
}

async function pump() {
  while (active.size < maximumDownloads && queue.length) {
    const id = queue.pop(); active.add(id); const item = state.items.find((value) => value.id === id);
    if (!item) { active.delete(id); continue; }
    download(item).finally(() => { active.delete(id); save(); tell(); pump(); });
  }
  tell();
}

async function download(item) {
  let partial, output;
  const controller = new AbortController(); aborters.set(item.id, controller);
  try {
    mkdirSync(settings.libraryPath, { recursive: true });
    const response = await fetch(itemURL(item), { signal: controller.signal });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const expected = Number(response.headers.get("x-bjorn-total-length") || response.headers.get("content-length") || 0);
    deleteExpired();
    const reserved = Object.entries(state.downloads).filter(([id, value]) => id !== item.id && value.state === "downloading").reduce((sum, [, value]) => sum + value.expected, 0);
    if (cacheBytes() + reserved + expected > quotaBytes()) throw new Error("Cota atingida — remova downloads antes de baixar outro arquivo");
    partial = `${mediaPath(item)}.part`; output = createWriteStream(partial); output.on("error", (error) => controller.abort(error)); let size = 0, lastUpdate = 0;
    state.downloads[item.id] = { state: "downloading", downloaded: 0, expected }; tell();
    for await (const chunk of response.body) {
      if (!output.write(chunk)) await once(output, "drain", { signal: controller.signal });
      size += chunk.length; state.downloads[item.id] = { state: "downloading", downloaded: size, expected };
      if (Date.now() - lastUpdate >= 150) { tell(); lastUpdate = Date.now(); }
    }
    output.end(); await once(output, "finish", { signal: controller.signal });
    if (expected && size !== expected) throw new Error("Download incompleto");
    if (!state.wanted.includes(item.id)) throw new DOMException("Cancelado", "AbortError");
    renameSync(partial, mediaPath(item));
    state.files[item.id] = { path: mediaPath(item), size, completedAt: null, accessedAt: Date.now(), revision: item.revision };
    delete state.downloads[item.id];
    await saveWanted(item.server_id);
  } catch (error) {
    output?.destroy();
    if (partial && existsSync(partial)) rmSync(partial, { force: true });
    if (controller.requeue && state.wanted.includes(item.id)) {
      queue.unshift(item.id); state.downloads[item.id] = { state: "queued", downloaded: 0, expected: item.size || 0 };
    } else if (error.name === "AbortError") delete state.downloads[item.id];
    else state.downloads[item.id] = { state: "failed", downloaded: 0, expected: 0, error: error.message };
  } finally { aborters.delete(item.id); }
}

async function saveProgress(id, seconds, duration) {
  const item = state.items.find((value) => value.id === id); if (!item) return;
  if (!Number.isFinite(seconds) || seconds < 0) return;
  const next = seconds; state.progress[id] = next;
  if (Number.isFinite(duration) && duration > 0) { state.durations ||= {}; state.durations[id] = duration; }
  if (!state.pendingProgress.includes(id)) state.pendingProgress.push(id);
  save();
  const route = routes.get(item.server_id); if (!route?.controlBase) return;
  try {
    await request(`${route.controlBase}/api/media/${id}/progress`, { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ owner_id: item.server_id, seconds: next }) });
    if (state.progress[id] === next) state.pendingProgress = state.pendingProgress.filter((value) => value !== id);
    save();
  } catch { /* Retry pending progress on refresh. */ }
}
async function loadProgress(id) {
  const item = state.items.find((value) => value.id === id); const local = state.progress[id] || 0; const route = item && routes.get(item.server_id); if (!item || !route?.controlBase || state.pendingProgress.includes(id)) return local;
  try { const url = new URL(`${route.controlBase}/api/media/${id}/progress`); url.searchParams.set("owner_id", item.server_id); const seconds = (await (await request(url)).json()).seconds || 0; if (state.pendingProgress.includes(id)) return state.progress[id]; state.progress[id] = seconds; save(); return seconds; } catch { return local; }
}
function completed(id) {
  if (state.files[id]) { state.files[id].completedAt = Date.now(); save(); }
}

function startCache() {
  return new Promise((resolve) => {
    const server = createServer(async (request, response) => {
      response.setHeader("Access-Control-Allow-Origin", "*");
      const remote = request.url?.match(/^\/(stream|hls)\/([a-f0-9]{64})(?:\/([a-z0-9.-]+))?$/);
      if (remote) {
        const item = state.items.find((value) => value.id === remote[2]); const route = item && routes.get(item.server_id);
        if (!route) { response.writeHead(404).end(); return; }
        const controller = new AbortController(); response.on("close", () => controller.abort());
        try {
          const path = remote[1] === "hls" ? `/api/airplay/${item.id}/${remote[3] || "index.m3u8"}` : `/api/media/${item.id}`;
          const upstream = await fetch(routeURL(route, path), { headers: request.headers.range ? { Range: request.headers.range } : {}, signal: controller.signal });
          response.writeHead(upstream.status, Object.fromEntries(["content-type", "content-length", "content-range", "accept-ranges"].filter((key) => upstream.headers.has(key)).map((key) => [key, upstream.headers.get(key)])));
          for await (const chunk of upstream.body) if (!response.write(chunk)) await once(response, "drain", { signal: controller.signal });
          response.end();
        } catch { if (!response.headersSent) response.writeHead(502); response.end(); }
        return;
      }
      const id = request.url?.match(/^\/media\/([a-f0-9]+)$/)?.[1]; const file = id && state.files[id];
      if (!file || !existsSync(file.path)) { response.writeHead(404).end(); return; }
      const size = statSync(file.path).size; const match = request.headers.range?.match(/^bytes=(\d*)-(\d*)$/);
      const start = match && !match[1] ? Math.max(0, size - Number(match[2])) : Number(match?.[1] || 0); const end = match?.[1] && match[2] ? Math.min(Number(match[2]), size - 1) : size - 1; const length = end - start + 1;
      if (start >= size || length <= 0 || (request.headers.range && (!match || !match[1] && !match[2]))) { response.writeHead(416, { "content-range": `bytes */${size}` }).end(); return; }
      response.writeHead(match ? 206 : 200, { "content-type": contentType(file.path), "accept-ranges": "bytes", "content-length": match ? length : size, ...(match ? { "content-range": `bytes ${start}-${end}/${size}` } : {}) });
      const input = createReadStream(file.path, { start, end }); input.on("error", () => response.destroy()); response.on("close", () => input.destroy()); input.pipe(response);
    }).listen(0, "127.0.0.1", () => { cachePort = server.address().port; resolve(); });
  });
}

function makeWindow() {
  window = new BrowserWindow({ width: 1280, height: 800, minWidth: 960, minHeight: 600, backgroundColor: "#101820", webPreferences: { preload: join(__dirname, "preload.js"), contextIsolation: true, nodeIntegration: false } });
  window.loadFile(join(__dirname, "renderer.html"));
}
app.whenReady().then(async () => {
  settings = { ...baseSettings(), ...readJSON(dataFile("settings.json"), {}) }; state = { ...baseState(), ...readJSON(dataFile("state.json"), {}) }; save();
  await startCache();
  makeWindow();
  ipcMain.handle("storage:usage", storageUsage);
  ipcMain.handle("settings:get", () => settings);
  ipcMain.handle("settings:save", (_, value) => {
    if (value.quotaGB !== undefined && (!Number.isInteger(Number(value.quotaGB)) || Number(value.quotaGB) < 0 || Number(value.quotaGB) > 900)) throw new Error("Limite inválido: use 1 a 900 GB, ou 0 para sem limite");
    settings = { ...settings, ...value, privateServers: String(value.privateServers ?? settings.privateServers ?? "").trim() };
    delete settings.cloudURLs; delete settings.cloudToken; save(); return settings;
  });
  ipcMain.handle("library:load", load);
  ipcMain.handle("download:start", (_, id, priority = false) => start(id, priority));
  ipcMain.handle("download:batch", async (_, ids) => {
    const files = state.items.filter((item) => ids.includes(item.id) && !downloaded(item) && !active.has(item.id) && !queue.includes(item.id));
    const bytes = files.reduce((sum, item) => sum + Number(item.size || 0), 0);
    if (bytes > 1_000_000_000 && (await dialog.showMessageBox(window, { type: "question", message: `Baixar ${(bytes / 1e9).toFixed(2)} GB?`, buttons: ["Cancelar", "Baixar"], defaultId: 0, cancelId: 0 })).response !== 1) return;
    files.reverse().forEach((item) => start(item.id));
  });
  ipcMain.handle("download:cancel", (_, ids) => { ids.filter((id) => queue.includes(id) || active.has(id)).forEach((id) => remove(id)); });
  ipcMain.handle("download:remove", (_, id) => { remove(id); const item = state.items.find((value) => value.id === id); if (item) saveWanted(item.server_id); });
  ipcMain.handle("download:prioritize", (_, id) => start(id, true));
  ipcMain.handle("playback:url", (_, id, hls = false) => { const item = state.items.find((value) => value.id === id); if (!item) return null; return !hls && downloaded(item) ? localURL(id) : routes.has(item.server_id) ? `http://127.0.0.1:${cachePort}/${hls ? "hls" : "stream"}/${id}${hls ? "/index.m3u8" : ""}` : null; });
  ipcMain.handle("document:open", (_, id) => { const file = state.files[id]; return file && existsSync(file.path) ? shell.openPath(file.path) : "Arquivo indisponível"; });
  ipcMain.handle("playback:load", (_, id) => loadProgress(id)); ipcMain.handle("playback:save", (_, id, seconds, duration) => saveProgress(id, seconds, duration)); ipcMain.handle("playback:complete", (_, id) => completed(id));
  ipcMain.handle("library:reorder", async (_, folderID, ids) => {
    const item = state.items.find((value) => value.folder_id === folderID); const route = item && routes.get(item.server_id); if (!item || !route) return;
    await request(routeURL(route, "/api/library/order"), { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ folder_id: folderID, media_ids: ids }) });
    const order = new Map(ids.map((id, index) => [id, index])); state.items.sort((a, b) => a.folder_id === folderID && b.folder_id === folderID ? order.get(a.id) - order.get(b.id) : 0); save();
  });
});
app.on("window-all-closed", () => { if (process.platform !== "darwin") app.quit(); });
