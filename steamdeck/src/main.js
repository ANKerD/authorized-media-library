const { app, BrowserWindow, ipcMain, shell } = require("electron");
const { Bonjour } = require("bonjour-service");
const { randomUUID } = require("crypto");
const { createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } = require("fs");
const { createServer } = require("http");
const { extname, join } = require("path");

const cloudDefault = "https://authorized-media-library-970382168972.southamerica-east1.run.app";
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
const writeJSON = (file, value) => writeFileSync(file, JSON.stringify(value, null, 2));
const dataFile = (name) => join(app.getPath("userData"), name);
const baseSettings = () => ({ cloudURLs: cloudDefault, cloudToken: "", manualServer: "", quotaGB: 0, autoSync: true, libraryPath: join(app.getPath("downloads"), "Bjorn") });
const baseState = () => ({ deviceID: randomUUID(), items: [], folders: [], files: {}, wanted: [], removed: [], downloads: {}, progress: {} });
const save = () => { writeJSON(dataFile("settings.json"), settings); writeJSON(dataFile("state.json"), state); };
const tell = () => window?.webContents.send("download:progress", { downloads: state.downloads, localURLs: Object.fromEntries(Object.entries(state.files).filter(([, file]) => existsSync(file.path)).map(([id]) => [id, localURL(id)])), queue: [...queue].reverse(), active: [...active] });
const trim = (value) => String(value || "").replace(/\/$/, "");
const cloudBases = () => settings.cloudURLs.split(/[\s,]+/).map(trim).filter((value) => value.startsWith("https://"));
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
  if (route.tunnel) url.searchParams.set("token", settings.cloudToken);
  return url.toString();
};
const itemURL = (item) => routeURL(routes.get(item.server_id), `/api/media/${item.id}`);
const mediaPath = (item) => join(settings.libraryPath, `${item.id}${extname(item.sort_key) || ".media"}`);
const localURL = (id) => `http://127.0.0.1:${cachePort}/media/${id}`;
const contentType = (path) => ({ ".m4a": "audio/mp4", ".mp3": "audio/mpeg", ".mp4": "video/mp4", ".webm": "video/webm" }[extname(path).toLowerCase()] || "application/octet-stream");
const downloaded = (item) => state.files[item.id] && existsSync(state.files[item.id].path);
const status = (item) => downloaded(item) ? { state: "downloaded", downloaded: state.files[item.id].size, expected: state.files[item.id].size } : state.downloads[item.id] || { state: "notDownloaded", downloaded: 0, expected: 0 };
const serialiseItem = (item) => ({ ...item, status: status(item), localURL: downloaded(item) ? localURL(item.id) : null, streamURL: routes.has(item.server_id) ? itemURL(item) : null });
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
  delete state.files[id]; delete state.downloads[id]; delete state.progress[id];
  state.wanted = state.wanted.filter((value) => value !== id);
  if (manual && !state.removed.includes(id)) state.removed.push(id);
  save(); tell();
};
const descendants = (folderID) => {
  const nested = new Set([folderID]);
  let changed = true;
  while (changed) { changed = false; for (const folder of state.folders) if (nested.has(folder.parent_id) && !nested.has(folder.id)) { nested.add(folder.id); changed = true; } }
  return state.items.filter((item) => nested.has(item.folder_id));
};

async function discover() {
  if (settings.manualServer) return [{ id: settings.manualServer, endpoint: trim(settings.manualServer) }];
  return new Promise((resolve) => {
    const found = new Map(); const bonjour = new Bonjour();
    const browser = bonjour.find({ type: "bjorn", protocol: "tcp" }, (service) => {
      const id = service.txt?.node_id?.toString();
      if (id && service.host) found.set(id, { id, endpoint: `http://${service.host}:${service.port}` });
    });
    setTimeout(() => { browser.stop(); bonjour.destroy(); resolve([...found.values()]); }, 1800);
  });
}

async function fetchLibrary(base, tunnel = false) {
  const url = new URL(`${base}/api/library`);
  if (tunnel) url.searchParams.set("token", settings.cloudToken);
  return (await request(url)).json();
}

async function remoteWanted(serverID) {
  const route = routes.get(serverID); if (!route?.controlBase) return;
  const url = new URL(`${route.controlBase}/api/devices/${state.deviceID}/downloads`);
  url.searchParams.set("owner_id", serverID);
  try {
    const value = await (await request(url)).json();
    if (value.configured) state.wanted = [...new Set([...state.wanted, ...value.media_ids])];
    else await saveWanted(serverID);
  } catch { /* Offline cache remains authoritative until a server returns. */ }
}

async function saveWanted(serverID) {
  const route = routes.get(serverID); if (!route?.controlBase) return;
  try {
    await request(`${route.controlBase}/api/devices/${state.deviceID}/downloads`, { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ owner_id: serverID, media_ids: state.wanted.filter((id) => state.items.some((item) => item.id === id && item.server_id === serverID)) }) });
  } catch { /* It will be retried on the next refresh. */ }
}

async function load() {
  deleteExpired(); routes = new Map(); const catalogues = [];
  for (const server of await discover()) try {
    const library = await fetchLibrary(server.endpoint); catalogues.push(library);
    routes.set(library.server_id, { base: server.endpoint, tunnel: false, controlBase: null });
  } catch { /* Continue with another peer or relay. */ }
  if (settings.cloudToken) for (const controlBase of cloudBases()) try {
    const url = new URL(`${controlBase}/api/tunnels`); url.searchParams.set("token", settings.cloudToken);
    const { node_ids } = await (await request(url)).json();
    for (const id of node_ids) {
      if (routes.has(id)) { routes.get(id).controlBase = controlBase; continue; }
      const base = `${controlBase}/api/tunnel/${id}`;
      try { const library = await fetchLibrary(base, true); catalogues.push(library); routes.set(library.server_id, { base, tunnel: true, controlBase }); } catch { /* Another node can still work. */ }
    }
  } catch { /* Local discovery may still have succeeded. */ }
  if (catalogues.length) {
    state.items = catalogues.flatMap((catalogue) => catalogue.media);
    state.folders = catalogues.flatMap((catalogue) => catalogue.folders);
    const live = new Set(state.items.map((item) => item.id));
    for (const id of Object.keys(state.files)) if (!live.has(id)) remove(id, false);
    for (const id of routes.keys()) await remoteWanted(id);
    save(); if (settings.autoSync) for (const id of state.wanted) start(id);
  }
  return { items: state.items.map(serialiseItem), folders: state.folders, online: catalogues.length > 0, transport: [...routes.values()].every((route) => route.tunnel) ? "web" : "local", settings, queue: [...queue].reverse(), downloads: state.downloads };
}

function start(id, priority = false) {
  const item = state.items.find((value) => value.id === id);
  if (!item || downloaded(item) || active.has(id)) return;
  const queued = queue.indexOf(id);
  if (queued >= 0) {
    if (priority) queue.push(queue.splice(queued, 1)[0]);
    tell();
    return;
  }
  state.removed = state.removed.filter((value) => value !== id);
  if (!state.wanted.includes(id)) state.wanted.push(id);
  state.downloads[id] = { state: "queued", downloaded: 0, expected: 0 }; queue.push(id); save(); tell(); pump();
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
  let partial;
  try {
    mkdirSync(settings.libraryPath, { recursive: true });
    const controller = new AbortController(); aborters.set(item.id, controller);
    const response = await fetch(itemURL(item), { signal: controller.signal });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const expected = Number(response.headers.get("x-bjorn-total-length") || response.headers.get("content-length") || 0);
    deleteExpired();
    if (cacheBytes() + expected > quotaBytes()) throw new Error("Cota atingida — remova downloads antes de baixar outro arquivo");
    partial = `${mediaPath(item)}.part`; const output = createWriteStream(partial); let size = 0;
    state.downloads[item.id] = { state: "downloading", downloaded: 0, expected }; tell();
    for await (const chunk of response.body) {
      if (!output.write(chunk)) await new Promise((resolve) => output.once("drain", resolve));
      size += chunk.length; state.downloads[item.id] = { state: "downloading", downloaded: size, expected }; tell();
    }
    await new Promise((resolve, reject) => output.end((error) => error ? reject(error) : resolve()));
    if (!state.wanted.includes(item.id)) throw new DOMException("Cancelado", "AbortError");
    renameSync(partial, mediaPath(item));
    state.files[item.id] = { path: mediaPath(item), size, completedAt: null, accessedAt: Date.now() };
    delete state.downloads[item.id];
    await saveWanted(item.server_id);
  } catch (error) {
    if (partial && existsSync(partial)) rmSync(partial, { force: true });
    if (error.name === "AbortError") delete state.downloads[item.id];
    else state.downloads[item.id] = { state: "failed", downloaded: 0, expected: 0, error: error.message };
  } finally { aborters.delete(item.id); }
}

async function saveProgress(id, seconds) {
  const item = state.items.find((value) => value.id === id); if (!item) return;
  const next = Math.max(state.progress[id] || 0, seconds); state.progress[id] = next; save();
  const route = routes.get(item.server_id); if (!route?.controlBase) return;
  try { await request(`${route.controlBase}/api/media/${id}/progress`, { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ owner_id: item.server_id, seconds: next }) }); } catch { /* The local value remains available offline. */ }
}
async function loadProgress(id) {
  const item = state.items.find((value) => value.id === id); const local = state.progress[id] || 0; const route = item && routes.get(item.server_id); if (!item || !route?.controlBase) return local;
  try { const url = new URL(`${route.controlBase}/api/media/${id}/progress`); url.searchParams.set("owner_id", item.server_id); const seconds = Math.max(local, (await (await request(url)).json()).seconds || 0); state.progress[id] = seconds; save(); return seconds; } catch { return local; }
}
function completed(id) {
  if (state.files[id]) { state.files[id].completedAt = Date.now(); save(); }
}

function startCache() {
  return new Promise((resolve) => {
    const server = createServer((request, response) => {
      const id = request.url?.match(/^\/media\/([a-f0-9]+)$/)?.[1]; const file = id && state.files[id];
      if (!file || !existsSync(file.path)) { response.writeHead(404).end(); return; }
      const size = statSync(file.path).size; const match = request.headers.range?.match(/bytes=(\d*)-(\d*)/);
      const start = Number(match?.[1] || 0); const end = Math.min(Number(match?.[2] || size - 1), size - 1); const length = end - start + 1;
      response.writeHead(match ? 206 : 200, { "content-type": contentType(file.path), "accept-ranges": "bytes", "content-length": match ? length : size, ...(match ? { "content-range": `bytes ${start}-${end}/${size}` } : {}) });
      createReadStream(file.path, { start, end }).pipe(response);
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
  ipcMain.handle("settings:get", () => settings);
  ipcMain.handle("settings:save", (_, value) => { settings = { ...settings, ...value, cloudURLs: String(value.cloudURLs || "").trim() }; save(); return settings; });
  ipcMain.handle("library:load", load);
  ipcMain.handle("download:start", (_, id, priority = false) => start(id, priority));
  ipcMain.handle("download:folder", (_, id) => descendants(id).forEach((item) => start(item.id)));
  ipcMain.handle("download:remove", (_, id) => { remove(id); const item = state.items.find((value) => value.id === id); if (item) saveWanted(item.server_id); });
  ipcMain.handle("download:remove-folder", async (_, id) => { const files = descendants(id); files.forEach((item) => remove(item.id)); await Promise.all([...new Set(files.map((item) => item.server_id))].map(saveWanted)); });
  ipcMain.handle("download:prioritize", (_, id) => { queue = [...queue.filter((value) => value !== id), id]; tell(); });
  ipcMain.handle("document:open", (_, id) => { const file = state.files[id]; return file && existsSync(file.path) ? shell.openPath(file.path) : "Arquivo indisponível"; });
  ipcMain.handle("playback:load", (_, id) => loadProgress(id)); ipcMain.handle("playback:save", (_, id, seconds) => saveProgress(id, seconds)); ipcMain.handle("playback:complete", (_, id) => completed(id));
  ipcMain.handle("library:reorder", async (_, folderID, ids) => {
    const item = state.items.find((value) => value.folder_id === folderID); const route = item && routes.get(item.server_id); if (!item || !route) return;
    await request(routeURL(route, "/api/library/order"), { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ folder_id: folderID, media_ids: ids }) });
    const order = new Map(ids.map((id, index) => [id, index])); state.items.sort((a, b) => a.folder_id === folderID && b.folder_id === folderID ? order.get(a.id) - order.get(b.id) : 0); save();
  });
});
app.on("window-all-closed", () => { if (process.platform !== "darwin") app.quit(); });
