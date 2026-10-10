const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("bjorn", {
  load: () => ipcRenderer.invoke("library:load"),
  settings: () => ipcRenderer.invoke("settings:get"),
  saveSettings: (value) => ipcRenderer.invoke("settings:save", value),
  download: (id, priority = false) => ipcRenderer.invoke("download:start", id, priority),
  downloadFolder: (id) => ipcRenderer.invoke("download:folder", id),
  remove: (id) => ipcRenderer.invoke("download:remove", id),
  removeFolder: (id) => ipcRenderer.invoke("download:remove-folder", id),
  prioritize: (id) => ipcRenderer.invoke("download:prioritize", id),
  openDocument: (id) => ipcRenderer.invoke("document:open", id),
  reorder: (folderID, ids) => ipcRenderer.invoke("library:reorder", folderID, ids),
  progress: (id) => ipcRenderer.invoke("playback:load", id),
  saveProgress: (id, seconds) => ipcRenderer.invoke("playback:save", id, seconds),
  complete: (id) => ipcRenderer.invoke("playback:complete", id),
  onDownload: (listener) => ipcRenderer.on("download:progress", (_, update) => listener(update))
});
