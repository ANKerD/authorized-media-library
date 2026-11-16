package com.andisodantas.bjorn.firetv;

import android.app.DownloadManager;
import android.content.Context;
import android.content.SharedPreferences;
import android.database.Cursor;
import android.net.Uri;
import android.os.Environment;
import java.io.*;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.*;
import org.json.JSONArray;
import org.json.JSONObject;

final class Library {
  private static final long MIN_FREE_BYTES = 500_000_000L;
  final Context context;
  final SharedPreferences preferences;
  final DownloadManager downloads;
  final Map<String, String> routes = new HashMap<>();
  JSONObject state;
  String storageWarning = "";
  private final java.util.concurrent.ExecutorService subtitleWorker = java.util.concurrent.Executors.newSingleThreadExecutor();
  private final Set<String> subtitlePending = new HashSet<>();
  private final Map<String, Long> subtitleAttempts = new HashMap<>();

  Library(Context context) {
    this.context = context;
    preferences = context.getSharedPreferences("bjorn", Context.MODE_PRIVATE);
    downloads = (DownloadManager) context.getSystemService(Context.DOWNLOAD_SERVICE);
    try {
      state = new JSONObject(preferences.getString("library", "{}"));
    } catch (Exception error) {
      state = new JSONObject();
    }
    if (!state.has("device")) put(state, "device", UUID.randomUUID().toString());
  }

  static void put(JSONObject object, String key, Object value) {
    try {
      object.put(key, value);
    } catch (Exception error) {
      throw new IllegalArgumentException(error);
    }
  }

  synchronized JSONObject object(String key) {
    JSONObject value = state.optJSONObject(key);
    if (value == null) {
      value = new JSONObject();
      put(state, key, value);
    }
    return value;
  }

  synchronized List<JSONObject> list(String key) {
    List<JSONObject> result = new ArrayList<>();
    JSONArray values = state.optJSONArray(key);
    if (values != null)
      for (int i = 0; i < values.length(); i++)
        if (values.optJSONObject(i) != null) result.add(values.optJSONObject(i));
    return result;
  }

  synchronized void save() {
    preferences.edit().putString("library", state.toString()).apply();
  }

  static JSONObject http(String base, String path, JSONObject body) throws Exception {
    HttpURLConnection connection = (HttpURLConnection) new URL(base + path).openConnection();
    connection.setConnectTimeout(4000);
    connection.setReadTimeout(path.contains("/subtitle-patch?") ? 300000 : 8000);
    try {
      if (body != null) {
        connection.setRequestMethod("PUT");
        connection.setDoOutput(true);
        connection.setRequestProperty("Content-Type", "application/json");
        try (OutputStream output = connection.getOutputStream()) {
          output.write(body.toString().getBytes(StandardCharsets.UTF_8));
        }
      }
      if (connection.getResponseCode() != 200)
        throw new IOException("HTTP " + connection.getResponseCode());
      try (InputStream input = connection.getInputStream();
          ByteArrayOutputStream bytes = new ByteArrayOutputStream()) {
        byte[] buffer = new byte[8192];
        int count;
        while ((count = input.read(buffer)) != -1) {
          if (bytes.size() + count > 64 * 1024 * 1024)
            throw new IOException("Catálogo muito grande");
          bytes.write(buffer, 0, count);
        }
        return new JSONObject(bytes.toString("UTF-8"));
      }
    } finally {
      connection.disconnect();
    }
  }

  synchronized void refresh(List<String> endpoints, Set<String> localEndpoints) {
    Map<String, String> connected = new HashMap<>();
    List<JSONObject> items = list("items"), folders = list("folders");
    JSONObject remembered = object("localServers");
    Map<String, String> expected = new HashMap<>();
    for (Iterator<String> ids = remembered.keys(); ids.hasNext(); ) {
      String id = ids.next();
      expected.put(remembered.optString(id), id);
    }
    LinkedHashSet<String> candidates = new LinkedHashSet<>(endpoints);
    candidates.addAll(expected.keySet());
    for (String endpoint : candidates) {
      try {
        JSONObject catalogue = http(endpoint, "/api/library", null);
        String server = catalogue.getString("server_id");
        if (server.isEmpty() || (expected.containsKey(endpoint) && !server.equals(expected.get(endpoint)))) continue;
        if (connected.containsKey(server)) continue;
        JSONArray media = catalogue.getJSONArray("media"),
            directories = catalogue.getJSONArray("folders");
        if (localEndpoints.contains(endpoint)) put(remembered, server, endpoint);
        Set<String> live = new HashSet<>();
        for (int i = 0; i < media.length(); i++) live.add(media.getJSONObject(i).getString("id"));
        for (JSONObject old : items)
          if (server.equals(old.optString("server_id")) && !live.contains(old.optString("id")))
            remove(old);
        items.removeIf(item -> server.equals(item.optString("server_id")));
        folders.removeIf(folder -> server.equals(folder.optString("server_id")));
        for (int i = 0; i < media.length(); i++) {
          JSONObject item = media.getJSONObject(i);
          put(item, "server_id", server);
          items.add(item);
        }
        for (int i = 0; i < directories.length(); i++) {
          JSONObject folder = directories.getJSONObject(i);
          put(folder, "server_id", server);
          folders.add(folder);
        }
        connected.put(server, endpoint);
      } catch (Exception ignored) {
        /* Keep this server's cached catalogue while offline. */
      }
    }
    routes.clear();
    routes.putAll(connected);
    put(state, "items", new JSONArray(items));
    put(state, "folders", new JSONArray(folders));
    reconcileDownloads();
    syncSubtitleUpdates();
    sync();
    save();
  }

  synchronized boolean online(JSONObject item) {
    return routes.containsKey(item.optString("server_id"));
  }

  synchronized String subtitleError(JSONObject item) {
    return object("subtitleErrors").optString(item.optString("id"));
  }

  private synchronized void syncSubtitleUpdates() {
    for (JSONObject item : list("items")) {
      String id = item.optString("id"), revision = item.optString("revision");
      if (revision.isEmpty() || !online(item) || !local(item) || !item.optString("sort_key").toLowerCase(Locale.ROOT).matches(".*\\.(mp4|mov|m4v)$") || !"ready".equals(item.optString("processing_state")) || revision.equals(object("subtitleRevisions").optString(id)) || subtitlePending.contains(id) || System.currentTimeMillis() - subtitleAttempts.getOrDefault(id, 0L) < 60000) continue;
      String base = routes.get(item.optString("server_id"));
      File local = file(item);
      long size = local.length(), modified = local.lastModified();
      subtitlePending.add(id); subtitleAttempts.put(id, System.currentTimeMillis());
      subtitleWorker.execute(() -> {
        File staged = null;
        try {
          String hash = SubtitleDelta.digest(local);
          JSONObject plan = http(base, "/api/media/" + id + "/subtitle-patch?base=" + hash + "&size=" + size, null);
          if (!hash.equals(plan.getString("base_sha256")) || !revision.equals(plan.getString("revision")) || item.optLong("size") != plan.getLong("size")) throw new IOException("Versão incompatível");
          staged = SubtitleDelta.apply(plan, local, size);
          synchronized (this) {
            if (!object("complete").optBoolean(id) || !local.isFile() || local.length() != size || local.lastModified() != modified) return;
            if (staged != null) android.system.Os.rename(staged.getPath(), local.getPath());
            put(object("subtitleRevisions"), id, revision);
            object("subtitleErrors").remove(id);
            save();
          }
        } catch (Exception error) {
          synchronized (this) { put(object("subtitleErrors"), id, "Não foi possível atualizar legendas; vídeo local preservado."); save(); }
        } finally {
          if (staged != null) staged.delete();
          synchronized (this) { subtitlePending.remove(id); }
        }
      });
    }
  }

  synchronized String remote(JSONObject item) {
    return routes.get(item.optString("server_id")) + "/api/media/" + item.optString("id");
  }

  File file(JSONObject item) {
    String id = item.optString("id");
    if (!id.matches("[a-f0-9]{64}")) throw new IllegalArgumentException("ID inválido");
    String name = item.optString("sort_key"),
        extension = name.substring(Math.max(0, name.lastIndexOf('.')));
    if (!extension.matches("\\.[A-Za-z0-9]{1,8}")) extension = ".media";
    return new File(context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), id + extension);
  }

  synchronized boolean local(JSONObject item) {
    if (!object("complete").optBoolean(item.optString("id"))) {
      long[] status = downloadStatus(item);
      if (status != null && status[0] == DownloadManager.STATUS_SUCCESSFUL && file(item).isFile()) {
        put(object("complete"), item.optString("id"), true);
        save();
      }
    }
    return object("complete").optBoolean(item.optString("id")) && file(item).isFile();
  }

  synchronized long downloadID(JSONObject item) {
    return object("downloads").optLong(item.optString("id"), -1);
  }

  synchronized long[] downloadStatus(JSONObject item) {
    long id = downloadID(item);
    return downloadStatus(id);
  }

  private long[] downloadStatus(long id) {
    if (id < 0) return null;
    try (Cursor cursor = downloads.query(new DownloadManager.Query().setFilterById(id))) {
      if (cursor != null && cursor.moveToFirst())
        return new long[] {
          cursor.getInt(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS)),
          cursor.getLong(
              cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)),
          cursor.getLong(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
        };
    }
    return null;
  }

  synchronized void reconcileDownloads() {
    for (JSONObject item : list("items")) {
      long[] status = downloadStatus(item);
      if (status != null && status[0] == DownloadManager.STATUS_SUCCESSFUL && file(item).isFile())
        put(object("complete"), item.optString("id"), true);
    }
  }

  synchronized void download(JSONObject item) {
    if (local(item)) return;
    if (!online(item)) throw new IllegalStateException("Servidor indisponível");
    long[] status = downloadStatus(item);
    if (status != null
        && status[0] != DownloadManager.STATUS_FAILED
        && status[0] != DownloadManager.STATUS_SUCCESSFUL) return;
    long size = item.optLong("size", -1);
    if (size <= 0) throw new IllegalStateException("Não é possível baixar: tamanho do arquivo desconhecido.");
    File directory = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
    if (directory == null) throw new IllegalStateException("Armazenamento da TV indisponível.");
    long available = directory.getUsableSpace() - MIN_FREE_BYTES;
    JSONObject active = object("downloads");
    for (Iterator<String> keys = active.keys(); keys.hasNext(); ) {
      String key = keys.next();
      long[] pending = downloadStatus(active.optLong(key, -1));
      if (pending == null || pending[0] == DownloadManager.STATUS_FAILED || pending[0] == DownloadManager.STATUS_SUCCESSFUL) continue;
      long expected = object("downloadSizes").optLong(key, -1);
      for (JSONObject cached : list("items"))
        if (key.equals(cached.optString("id"))) expected = Math.max(expected, cached.optLong("size", -1));
      expected = Math.max(expected, pending[2]);
      if (expected <= 0) throw new IllegalStateException("Não é possível reservar espaço para um download em andamento.");
      long remaining = Math.max(0, expected - Math.max(0, pending[1]));
      if (remaining > available) throw new IllegalStateException("Espaço insuficiente: mantenha 500 MB livres na TV.");
      available -= remaining;
    }
    if (size > available) throw new IllegalStateException("Espaço insuficiente: mantenha 500 MB livres na TV.");
    long old = downloadID(item);
    if (old >= 0) downloads.remove(old);
    if (file(item).exists() && !file(item).delete())
      throw new IllegalStateException("Não foi possível substituir o download");
    DownloadManager.Request request =
        new DownloadManager.Request(Uri.parse(remote(item)))
            .setTitle(item.optString("title"))
            .setMimeType(item.optString("content_type"))
            .setDestinationUri(Uri.fromFile(file(item)))
            .setAllowedOverMetered(preferences.getBoolean("metered", false));
    long id = downloads.enqueue(request);
    put(object("downloads"), item.optString("id"), id);
    put(object("downloadSizes"), item.optString("id"), size);
    put(object("subtitleRevisions"), item.optString("id"), item.optString("revision"));
    put(object("wanted"), item.optString("id"), true);
    put(object("dirtyWanted"), item.optString("server_id"), true);
    save();
  }

  synchronized void remove(JSONObject item) {
    long id = downloadID(item);
    if (id >= 0) downloads.remove(id);
    if (file(item).exists() && !file(item).delete())
      throw new IllegalStateException("Não foi possível remover o arquivo");
    String key = item.optString("id");
    object("downloads").remove(key);
    object("downloadSizes").remove(key);
    object("complete").remove(key);
    object("subtitleRevisions").remove(key);
    object("subtitleErrors").remove(key);
    object("wanted").remove(key);
    put(object("dirtyWanted"), item.optString("server_id"), true);
    save();
  }

  synchronized String kind(JSONObject item) {
    if (item.optString("content_type").startsWith("application/")) return "document";
    String folder = item.optString("folder_id");
    Set<String> visited = new HashSet<>();
    while (!folder.isEmpty() && visited.add(folder)) {
      JSONObject found = null;
      for (JSONObject value : list("folders"))
        if (folder.equals(value.optString("id"))) {
          found = value;
          break;
        }
      if (found == null) break;
      if (!found.optString("media_kind").isEmpty()) return found.optString("media_kind");
      folder = found.optString("parent_id");
    }
    return item.optString("content_type").startsWith("video/") ? "video" : "podcast";
  }

  synchronized double progress(JSONObject item) {
    return object("progress").optDouble(item.optString("id"), 0);
  }

  synchronized double resume(JSONObject item) {
    if (online(item) && !object("pending").optBoolean(item.optString("id")))
      try {
        double seconds =
            http(
                    routes.get(item.optString("server_id")),
                    "/api/media/"
                        + item.optString("id")
                        + "/progress?owner_id="
                        + Uri.encode(item.optString("server_id")),
                    null)
                .optDouble("seconds", 0);
        put(object("progress"), item.optString("id"), seconds);
        save();
      } catch (Exception ignored) {
      }
    return progress(item);
  }

  synchronized void progress(JSONObject item, double seconds, double duration) {
    if (!Double.isFinite(seconds) || seconds < 0) return;
    String id = item.optString("id");
    put(object("progress"), id, seconds);
    if (Double.isFinite(duration) && duration > 0) put(object("duration"), id, duration);
    put(object("pending"), id, true);
    save();
  }

  synchronized void sync() {
    storageWarning = "";
    for (JSONObject item : list("items")) {
      String id = item.optString("id"), server = item.optString("server_id");
      if (!online(item) || !object("pending").optBoolean(id)) continue;
      try {
        JSONObject body = new JSONObject();
        put(body, "owner_id", server);
        put(body, "seconds", progress(item));
        http(routes.get(server), "/api/media/" + id + "/progress", body);
        object("pending").remove(id);
      } catch (Exception ignored) {
      }
    }
    for (String server : routes.keySet())
      try {
        String path = "/api/devices/" + state.optString("device") + "/downloads";
        if (!object("dirtyWanted").optBoolean(server)) {
          JSONObject remote =
              http(routes.get(server), path + "?owner_id=" + Uri.encode(server), null);
          JSONArray ids = remote.optJSONArray("media_ids");
          if (ids != null)
            for (int i = 0; i < ids.length(); i++) put(object("wanted"), ids.optString(i), true);
        }
        JSONArray wanted = new JSONArray();
        for (JSONObject item : list("items"))
          if (server.equals(item.optString("server_id"))
              && object("wanted").optBoolean(item.optString("id"))) {
            wanted.put(item.optString("id"));
            long[] status = downloadStatus(item);
            if (preferences.getBoolean("autoSync", true)
                && !local(item)
                && (status == null || status[0] == DownloadManager.STATUS_SUCCESSFUL))
              try { download(item); }
              catch (IllegalStateException error) { storageWarning = error.getMessage(); }
          }
        JSONObject body = new JSONObject();
        put(body, "owner_id", server);
        put(body, "media_ids", wanted);
        http(routes.get(server), path, body);
        object("dirtyWanted").remove(server);
      } catch (Exception ignored) {
      }
    save();
  }
}
