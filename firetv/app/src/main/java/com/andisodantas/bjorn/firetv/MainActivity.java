package com.andisodantas.bjorn.firetv;

import android.app.*;
import android.content.*;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.net.nsd.*;
import android.os.*;
import android.view.*;
import android.widget.*;
import androidx.core.content.FileProvider;
import androidx.media3.common.*;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.session.MediaSession;
import androidx.media3.ui.PlayerView;
import java.util.*;
import java.util.concurrent.*;
import org.json.JSONObject;

@androidx.annotation.OptIn(markerClass = androidx.media3.common.util.UnstableApi.class)
public final class MainActivity extends Activity {
  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final Map<String, String> peers = new ConcurrentHashMap<>();
  private final List<JSONObject> path = new CopyOnWriteArrayList<>();
  private Library library;
  private LinearLayout screen, rows;
  private FrameLayout root, stage;
  private TextView status, heading;
  private PlayerView view;
  private ExoPlayer player;
  private MediaSession session;
  private NsdManager nsd;
  private NsdManager.DiscoveryListener discovery;
  private final ArrayDeque<NsdServiceInfo> resolutions = new ArrayDeque<>();
  private boolean resolving;
  private JSONObject playing, focused;
  private boolean refreshing, visible;
  private long playToken;
  private final Runnable ticker =
      new Runnable() {
        public void run() {
          if (!visible) return;
          savePosition();
          refresh();
          handler.postDelayed(this, 15000);
        }
      };

  private java.io.File pendingAppUpdate;

  private void openAppInstaller() {
    if (pendingAppUpdate == null) return;
    if (Build.VERSION.SDK_INT >= 26 && !getPackageManager().canRequestPackageInstalls()) {
      try {
        startActivityForResult(
            new Intent(
                android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:" + getPackageName())),
            8102);
      } catch (ActivityNotFoundException error) {
        Toast.makeText(
                this,
                "Autorize o Bjorn nas configurações de instalação de aplicativos.",
                Toast.LENGTH_LONG)
            .show();
      }
      return;
    }
    Uri file = FileProvider.getUriForFile(this, getPackageName() + ".files", pendingAppUpdate);
    try {
      startActivity(
          new Intent(Intent.ACTION_VIEW)
              .setDataAndType(file, "application/vnd.android.package-archive")
              .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION));
    } catch (ActivityNotFoundException error) {
      Toast.makeText(this, "Instalador indisponível neste dispositivo.", Toast.LENGTH_LONG).show();
    }
  }

  @Override
  protected void onActivityResult(int requestCode, int resultCode, Intent data) {
    super.onActivityResult(requestCode, resultCode, data);
    if (requestCode == 8102
        && (Build.VERSION.SDK_INT < 26 || getPackageManager().canRequestPackageInstalls()))
      openAppInstaller();
  }

  private void downloadAppUpdate(Uri url, String expectedHash) {
    if (!expectedHash.matches("[a-f0-9]{64}")) return;
    Toast.makeText(this, "Baixando atualização…", Toast.LENGTH_LONG).show();
    ForkJoinPool.commonPool()
        .execute(
            () -> {
              java.net.HttpURLConnection connection = null;
              java.io.File temporary = null;
              try {
                java.io.File directory = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
                if (directory == null) throw new java.io.IOException("Armazenamento indisponível");
                temporary = new java.io.File(directory, "bjorn-update.apk.part");
                java.security.MessageDigest digest =
                    java.security.MessageDigest.getInstance("SHA-256");
                connection =
                    (java.net.HttpURLConnection) new java.net.URL(url.toString()).openConnection();
                connection.setConnectTimeout(10000);
                connection.setReadTimeout(30000);
                try (java.io.InputStream input = connection.getInputStream();
                    java.io.FileOutputStream output = new java.io.FileOutputStream(temporary)) {
                  byte[] buffer = new byte[65536];
                  int count;
                  long total = 0;
                  while ((count = input.read(buffer)) != -1) {
                    total += count;
                    if (total > 268435456) throw new java.io.IOException("APK excede o limite");
                    digest.update(buffer, 0, count);
                    output.write(buffer, 0, count);
                  }
                }
                StringBuilder hash = new StringBuilder();
                for (byte value : digest.digest())
                  hash.append(String.format(java.util.Locale.ROOT, "%02x", value & 255));
                if (!expectedHash.equals(hash.toString()))
                  throw new java.io.IOException("Checksum inválido");
                java.io.File apk = new java.io.File(directory, "bjorn-update.apk");
                if (apk.exists() && !apk.delete())
                  throw new java.io.IOException("Não foi possível substituir o APK");
                if (!temporary.renameTo(apk))
                  throw new java.io.IOException("Não foi possível salvar o APK");
                pendingAppUpdate = apk;
                runOnUiThread(this::openAppInstaller);
              } catch (Exception error) {
                if (temporary != null) temporary.delete();
                runOnUiThread(
                    () ->
                        Toast.makeText(
                                this,
                                "Falha ao baixar atualização. Tente novamente na próxima abertura.",
                                Toast.LENGTH_LONG)
                            .show());
                getSharedPreferences("updates", MODE_PRIVATE).edit().remove("last-check").apply();
              } finally {
                if (connection != null) connection.disconnect();
              }
            });
  }

  private void checkAppUpdate() {
    android.content.SharedPreferences preferences = getSharedPreferences("updates", MODE_PRIVATE);
    if (System.currentTimeMillis() - preferences.getLong("last-check", 0) < 86400000L) return;
    java.util.concurrent.ForkJoinPool.commonPool()
        .execute(
            () -> {
              java.net.HttpURLConnection connection = null;
              try {
                connection =
                    (java.net.HttpURLConnection)
                        new java.net.URL(
                                "https://storage.googleapis.com/bjorn-app-ankerd-downloads/latest.json")
                            .openConnection();
                connection.setConnectTimeout(10000);
                connection.setReadTimeout(10000);
                JSONObject release;
                try (java.io.InputStream input = connection.getInputStream()) {
                  java.io.ByteArrayOutputStream output = new java.io.ByteArrayOutputStream();
                  byte[] buffer = new byte[4096];
                  int count;
                  while ((count = input.read(buffer)) != -1) {
                    if (output.size() + count > 1048576)
                      throw new java.io.IOException("Manifesto inválido");
                    output.write(buffer, 0, count);
                  }
                  release = new JSONObject(output.toString("UTF-8"));
                }
                JSONObject apk = release.getJSONObject("artifacts").getJSONObject("firetv");
                Uri url = Uri.parse(apk.getString("url"));
                if (!"https".equals(url.getScheme())
                    || !"storage.googleapis.com".equals(url.getHost())
                    || !url.getPath().startsWith("/bjorn-app-ankerd-downloads/releases/")) return;
                preferences.edit().putLong("last-check", System.currentTimeMillis()).apply();
                if (release.getLong("build")
                    <= getPackageManager().getPackageInfo(getPackageName(), 0).versionCode) return;
                runOnUiThread(
                    () -> {
                      if (!isFinishing())
                        new AlertDialog.Builder(this)
                            .setTitle("Atualização do Bjorn")
                            .setMessage(
                                "Há uma nova versão disponível. O Fire TV pedirá sua confirmação"
                                    + " para instalar.")
                            .setNegativeButton("Depois", null)
                            .setPositiveButton(
                                "Baixar",
                                (dialog, which) -> {
                                  downloadAppUpdate(url, apk.optString("sha256"));
                                })
                            .show();
                    });
              } catch (Exception error) {
                android.util.Log.w("Bjorn", "Não foi possível verificar atualização", error);
              } finally {
                if (connection != null) connection.disconnect();
              }
            });
  }

  @Override
  public void onCreate(Bundle saved) {
    super.onCreate(saved);
    library = new Library(this);
    checkAppUpdate();
    getWindow()
        .getDecorView()
        .setSystemUiVisibility(
            View.SYSTEM_UI_FLAG_FULLSCREEN
                | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY);
    root = new FrameLayout(this);
    root.setBackgroundColor(Color.rgb(16, 24, 32));
    setContentView(root);
    screen = column();
    screen.setPadding(dp(32), dp(24), dp(32), dp(24));
    root.addView(screen);
    LinearLayout top = new LinearLayout(this);
    top.setGravity(Gravity.CENTER_VERTICAL);
    screen.addView(top);
    heading = text("Bjorn Fire TV", 26);
    heading.setTypeface(null, Typeface.BOLD);
    top.addView(heading, new LinearLayout.LayoutParams(0, -2, 1));
    top.addView(button("Atualizar", this::refresh));
    top.addView(button("Downloads", this::downloadQueue));
    top.addView(button("Servidores", this::settings));
    status = text("Carregando biblioteca…", 15);
    status.setPadding(0, dp(8), 0, dp(16));
    screen.addView(status);
    ScrollView scroll = new ScrollView(this);
    screen.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
    rows = column();
    scroll.addView(rows);
    stage = new FrameLayout(this);
    stage.setBackgroundColor(Color.BLACK);
    stage.setVisibility(View.GONE);
    root.addView(stage, new FrameLayout.LayoutParams(-1, -1));
    player = new ExoPlayer.Builder(this).build();
    player.setPauseAtEndOfMediaItems(!library.preferences.getBoolean("autoplay", true));
    player.setTrackSelectionParameters(
        player
            .getTrackSelectionParameters()
            .buildUpon()
            .setPreferredTextLanguages("pt-BR", "pt", "en")
            .build());
    session = new MediaSession.Builder(this, player).build();
    view = new PlayerView(this);
    view.setPlayer(player);
    view.setControllerShowTimeoutMs(3000);
    view.setShowBuffering(PlayerView.SHOW_BUFFERING_WHEN_PLAYING);
    view.setKeepScreenOn(true);
    view.setShowSubtitleButton(true);
    stage.addView(view, new FrameLayout.LayoutParams(-1, -1));
    LinearLayout tools = new LinearLayout(this);
    tools.setPadding(dp(16), dp(8), dp(16), 0);
    tools.addView(button("Biblioteca", this::leavePlayer));
    tools.addView(button("Fila", this::playbackQueue));
    tools.addView(button("Velocidade", this::speed));
    tools.addView(
        button(
            "Aleatório",
            () -> {
              if (playing != null)
                work(
                    () -> {
                      if (library.kind(playing).equals("music"))
                        runOnUiThread(
                            () -> player.setShuffleModeEnabled(!player.getShuffleModeEnabled()));
                    });
            }));
    FrameLayout.LayoutParams toolParams =
        new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.END);
    stage.addView(tools, toolParams);
    view.setControllerVisibilityListener(
        (PlayerView.ControllerVisibilityListener) visibility -> tools.setVisibility(visibility));
    player.addListener(
        new Player.Listener() {
          @Override
          public void onPositionDiscontinuity(
              Player.PositionInfo oldPosition, Player.PositionInfo nextPosition, int reason) {
            if (oldPosition.mediaItem == null) return;
            String id = oldPosition.mediaItem.mediaId;
            double seconds = oldPosition.positionMs / 1000.0;
            work(
                () -> {
                  JSONObject item = find(id);
                  if (item != null)
                    library.progress(item, seconds, library.object("duration").optDouble(id, 0));
                });
          }

          @Override
          public void onMediaItemTransition(MediaItem item, int reason) {
            if (item == null) return;
            work(
                () -> {
                  JSONObject next = find(item.mediaId);
                  if (next != null)
                    runOnUiThread(
                        () -> {
                          MediaItem current = player.getCurrentMediaItem();
                          if (current != null && current.mediaId.equals(item.mediaId))
                            playing = next;
                        });
                });
          }

          @Override
          public void onPlayerError(PlaybackException error) {
            message("Falha na reprodução: " + error.getErrorCodeName());
          }

          @Override
          public void onPlaybackStateChanged(int state) {
            if (state == Player.STATE_ENDED) savePosition();
          }
        });
    discover();
    work(this::render);
  }

  private int dp(int value) {
    return Math.round(value * getResources().getDisplayMetrics().density);
  }

  private LinearLayout column() {
    LinearLayout layout = new LinearLayout(this);
    layout.setOrientation(LinearLayout.VERTICAL);
    return layout;
  }

  private TextView text(String value, int size) {
    TextView text = new TextView(this);
    text.setText(value);
    text.setTextColor(Color.WHITE);
    text.setTextSize(size);
    return text;
  }

  private Button button(String title, Runnable action) {
    Button button = new Button(this);
    button.setText(title);
    button.setTextSize(16);
    button.setAllCaps(false);
    button.setTextColor(Color.WHITE);
    button.setMinHeight(dp(48));
    button.setPadding(dp(16), dp(8), dp(16), dp(8));
    button.setOnClickListener(v -> action.run());
    button.setOnFocusChangeListener(
        (v, focus) -> {
          GradientDrawable background = new GradientDrawable();
          background.setCornerRadius(dp(8));
          background.setColor(focus ? Color.rgb(255, 53, 94) : Color.rgb(28, 39, 50));
          button.setBackground(background);
        });
    button.getOnFocusChangeListener().onFocusChange(button, false);
    return button;
  }

  private void work(Runnable task) {
    if (!worker.isShutdown())
      worker.execute(
          () -> {
            try {
              task.run();
            } catch (Exception error) {
              message(error.getMessage() == null ? error.toString() : error.getMessage());
            }
          });
  }

  private void message(String value) {
    runOnUiThread(
        () -> {
          status.setText(value);
          Toast.makeText(this, value, Toast.LENGTH_LONG).show();
        });
  }

  private JSONObject find(String id) {
    for (JSONObject item : library.list("items")) if (id.equals(item.optString("id"))) return item;
    return null;
  }

  private String folder() {
    return path.isEmpty() ? "" : path.get(path.size() - 1).optString("id");
  }

  private List<JSONObject> contents(JSONObject value, boolean directory) {
    if (!directory) return Collections.singletonList(value);
    Set<String> ids = new HashSet<>();
    ids.add(value.optString("id"));
    boolean changed;
    do {
      changed = false;
      for (JSONObject entry : library.list("folders"))
        if (ids.contains(entry.optString("parent_id"))) changed |= ids.add(entry.optString("id"));
    } while (changed);
    List<JSONObject> result = new ArrayList<>();
    for (JSONObject item : library.list("items"))
      if (ids.contains(item.optString("folder_id"))) result.add(item);
    return result;
  }

  private void refresh() {
    if (refreshing) return;
    refreshing = true;
    Set<String> localEndpoints = new HashSet<>(peers.values());
    List<String> endpoints = new ArrayList<>(localEndpoints);
    for (String url : library.preferences.getString("servers", "").split("[\\s,]+"))
      if (url.matches("https?://[^/]+/?")) endpoints.add(url.replaceAll("/$", ""));
    work(
        () -> {
          try {
            library.refresh(endpoints, localEndpoints);
            render();
          } finally {
            runOnUiThread(() -> refreshing = false);
          }
        });
  }

  private void render() {
    List<JSONObject> folders = new ArrayList<>(), items = new ArrayList<>();
    String parent = folder();
    for (JSONObject value : library.list("folders"))
      if (parent.equals(value.isNull("parent_id") ? "" : value.optString("parent_id")))
        folders.add(value);
    folders.sort(
        Comparator.comparing(value -> value.optString("name"), String.CASE_INSENSITIVE_ORDER));
    for (JSONObject item : library.list("items"))
      if (parent.equals(item.isNull("folder_id") ? "" : item.optString("folder_id")))
        items.add(item);
    List<String> labels = new ArrayList<>();
    List<Boolean> directories = new ArrayList<>();
    List<JSONObject> values = new ArrayList<>();
    for (JSONObject value : folders) {
      values.add(value);
      directories.add(true);
      labels.add("▸  " + value.optString("name"));
    }
    for (JSONObject item : items) {
      boolean local = library.local(item);
      String detail =
          local
              ? "Disponível offline"
              : library.online(item)
                  ? String.format(Locale.US, "%.1f MB", item.optLong("size") / 1048576.0)
                  : "Indisponível offline";
      if (!library.subtitleError(item).isEmpty()) detail = library.subtitleError(item);
      long[] download = library.downloadStatus(item);
      if (!local && download != null)
        detail =
            download[0] == DownloadManager.STATUS_FAILED
                ? "Falha ao baixar — segure para tentar novamente"
                : download[2] > 0
                    ? String.format(Locale.US, "Baixando %.0f%%", 100.0 * download[1] / download[2])
                    : "Aguardando download";
      double duration = library.object("duration").optDouble(item.optString("id"), 0);
      if (!library.kind(item).equals("music") && duration > 0)
        detail +=
            library.progress(item) / duration >= .9
                ? " · Visto"
                : String.format(
                    Locale.US, " · Assistido %.0f%%", 100 * library.progress(item) / duration);
      values.add(item);
      directories.add(false);
      labels.add(item.optString("title") + "\n" + detail);
    }
    boolean online = !library.routes.isEmpty();
    String title = path.isEmpty() ? "Bjorn Fire TV" : path.get(path.size() - 1).optString("name");
    runOnUiThread(
        () -> {
          if (isFinishing()) return;
          String focus = focused == null ? "" : focused.optString("id");
          rows.removeAllViews();
          heading.setText(title);
          status.setText(online ? "Conectado" : "Offline — biblioteca e downloads preservados");
          status.setTextColor(online ? Color.rgb(96, 223, 145) : Color.rgb(255, 92, 115));
          if (!path.isEmpty())
            rows.addView(
                button(
                    "← Voltar",
                    () -> {
                      path.remove(path.size() - 1);
                      work(this::render);
                    }));
          for (int i = 0; i < values.size(); i++) {
            JSONObject value = values.get(i);
            boolean directory = directories.get(i);
            Button row =
                button(
                    labels.get(i),
                    () -> {
                      if (directory) {
                        path.add(value);
                        work(this::render);
                      } else open(value);
                    });
            row.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
            row.setOnLongClickListener(
                v -> {
                  context(value, directory);
                  return true;
                });
            row.setOnFocusChangeListener(
                (v, hasFocus) -> {
                  if (hasFocus) focused = value;
                  v.setBackgroundColor(hasFocus ? Color.rgb(87, 29, 47) : Color.rgb(28, 39, 50));
                });
            LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
            params.bottomMargin = dp(8);
            rows.addView(row, params);
            if (focus.equals(value.optString("id"))) row.requestFocus();
          }
          if (values.isEmpty()) rows.addView(text("Nenhum arquivo nesta pasta", 18));
        });
  }

  private void open(JSONObject item) {
    open(item, true);
  }

  private void open(JSONObject item, boolean followingMusic) {
    long token = ++playToken;
    work(
        () -> {
          if (!library.local(item) && !library.online(item)) {
            message("Arquivo indisponível offline");
            return;
          }
          if (library.kind(item).equals("document")) {
            if (!library.local(item)) {
              library.download(item);
              message("Baixando documento. Abra-o após a conclusão.");
              render();
              return;
            }
            Uri uri =
                FileProvider.getUriForFile(this, getPackageName() + ".files", library.file(item));
            runOnUiThread(
                () -> {
                  try {
                    startActivity(
                        new Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, item.optString("content_type"))
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION));
                  } catch (ActivityNotFoundException error) {
                    message("Instale um leitor compatível no Fire TV");
                  }
                });
            return;
          }
          List<MediaItem> queue = new ArrayList<>();
          List<JSONObject> selected = new ArrayList<>();
          selected.add(item);
          if (followingMusic && library.kind(item).equals("music")) {
            boolean after = false;
            for (JSONObject next : library.list("items")) {
              if (next.optString("id").equals(item.optString("id"))) {
                after = true;
                continue;
              }
              if (after
                  && next.optString("folder_id").equals(item.optString("folder_id"))
                  && library.kind(next).equals("music")
                  && (library.local(next) || library.online(next))) selected.add(next);
            }
          }
          for (JSONObject next : selected) queue.add(media(next));
          double position = library.kind(item).equals("music") ? 0 : library.resume(item);
          double duration = library.object("duration").optDouble(item.optString("id"), 0);
          if (duration > 0 && position / duration >= .9) position = 0;
          long resume = (long) (position * 1000);
          runOnUiThread(
              () -> {
                if (token != playToken) return;
                savePosition();
                playing = item;
                player.setShuffleModeEnabled(false);
                player.setMediaItems(queue, 0, resume);
                player.prepare();
                player.play();
                screen.setVisibility(View.GONE);
                stage.setVisibility(View.VISIBLE);
                view.requestFocus();
                view.showController();
              });
        });
  }

  private MediaItem media(JSONObject item) {
    return new MediaItem.Builder()
        .setMediaId(item.optString("id"))
        .setUri(
            library.local(item)
                ? Uri.fromFile(library.file(item))
                : Uri.parse(library.remote(item)))
        .setMediaMetadata(new MediaMetadata.Builder().setTitle(item.optString("title")).build())
        .build();
  }

  private void savePosition() {
    MediaItem current = player.getCurrentMediaItem();
    if (current == null) return;
    String id = current.mediaId;
    double seconds = player.getCurrentPosition() / 1000.0, duration = player.getDuration() / 1000.0;
    work(
        () -> {
          JSONObject item = find(id);
          if (item != null) library.progress(item, seconds, duration);
        });
  }

  private void leavePlayer() {
    savePosition();
    stage.setVisibility(View.GONE);
    screen.setVisibility(View.VISIBLE);
    work(this::render);
  }

  private void panel(
      String title, String[] options, android.content.DialogInterface.OnClickListener action) {
    AlertDialog dialog =
        new AlertDialog.Builder(this)
            .setTitle(title)
            .setItems(options, action)
            .setNegativeButton("Fechar", null)
            .create();
    dialog.show();
    Window window = dialog.getWindow();
    if (window != null) {
      window.setLayout(dp(420), -2);
      window.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
    }
  }

  private void context(JSONObject value, boolean directory) {
    work(
        () -> {
          List<JSONObject> files = contents(value, directory);
          String[] actions = {
            "Abrir",
            "Baixar" + (directory ? " tudo" : " arquivo"),
            "Adicionar à fila",
            "Remover downloads"
          };
          runOnUiThread(
              () ->
                  panel(
                      directory ? value.optString("name") : value.optString("title"),
                      actions,
                      (dialog, index) -> {
                        if (index == 0) {
                          if (directory) {
                            path.add(value);
                            work(this::render);
                          } else open(value);
                        } else if (index == 1) batch(files);
                        else if (index == 2) enqueue(files);
                        else
                          new AlertDialog.Builder(this)
                              .setMessage("Remover as cópias locais? O servidor não será alterado.")
                              .setNegativeButton("Cancelar", null)
                              .setPositiveButton(
                                  "Remover",
                                  (d, w) ->
                                      work(
                                          () -> {
                                            for (JSONObject item : files) library.remove(item);
                                            library.sync();
                                            render();
                                          }))
                              .show();
                      }));
        });
  }

  private void batch(List<JSONObject> files) {
    work(
        () -> {
          long bytes = 0;
          for (JSONObject item : files) if (!library.local(item)) bytes += item.optLong("size");
          Runnable download =
              () ->
                  work(
                      () -> {
                        for (JSONObject item : files)
                          if (library.online(item)) library.download(item);
                        library.sync();
                        render();
                      });
          if (bytes > 1_000_000_000L) {
            String message = String.format(Locale.US, "Baixar %.2f GB?", bytes / 1e9);
            runOnUiThread(
                () ->
                    new AlertDialog.Builder(this)
                        .setMessage(message)
                        .setNegativeButton("Cancelar", null)
                        .setPositiveButton("Baixar", (d, w) -> download.run())
                        .show());
          } else download.run();
        });
  }

  private void enqueue(List<JSONObject> files) {
    JSONObject current = playing;
    work(
        () -> {
          if (current == null) {
            if (!files.isEmpty()) runOnUiThread(() -> open(files.get(0), false));
            return;
          }
          List<MediaItem> additions = new ArrayList<>();
          for (JSONObject item : files) {
            if (!library.kind(item).equals(library.kind(current))
                || library.kind(item).equals("document")) {
              message("A fila aceita apenas o tipo em reprodução");
              return;
            }
            if (library.local(item) || library.online(item)) additions.add(media(item));
          }
          runOnUiThread(() -> player.addMediaItems(additions));
        });
  }

  private void playbackQueue() {
    String[] names = new String[player.getMediaItemCount()];
    for (int i = 0; i < names.length; i++)
      names[i] = String.valueOf(player.getMediaItemAt(i).mediaMetadata.title);
    panel(
        "Fila de reprodução",
        names,
        (d, index) -> {
          savePosition();
          player.seekTo(index, 0);
          player.play();
        });
  }

  private void speed() {
    String[] rates = {"0,5×", "0,75×", "1×", "1,25×", "1,5×", "2×", "3×", "4×"};
    float[] values = {.5f, .75f, 1, 1.25f, 1.5f, 2, 3, 4};
    panel("Velocidade", rates, (d, index) -> player.setPlaybackSpeed(values[index]));
  }

  private void downloadQueue() {
    work(
        () -> {
          library.reconcileDownloads();
          List<JSONObject> files = new ArrayList<>();
          List<String> names = new ArrayList<>();
          for (JSONObject item : library.list("items")) {
            long[] value = library.downloadStatus(item);
            if (value != null && !library.local(item)) {
              files.add(item);
              names.add(
                  item.optString("title")
                      + " · "
                      + (value[2] > 0 ? (100 * value[1] / value[2]) + "%" : "aguardando"));
            }
          }
          runOnUiThread(
              () ->
                  panel(
                      "Downloads — selecione para cancelar",
                      names.toArray(new String[0]),
                      (d, index) ->
                          work(
                              () -> {
                                library.remove(files.get(index));
                                library.sync();
                                render();
                              })));
        });
  }

  private void settings() {
    LinearLayout form = column();
    form.setPadding(dp(24), dp(8), dp(24), 0);
    TextView discoveryHelp = new TextView(this);
    discoveryHelp.setText("Servidores da rede são descobertos e salvos automaticamente. O app tenta reconectar ao abrir novamente.");
    form.addView(discoveryHelp);
    EditText urls = new EditText(this);
    urls.setText(library.preferences.getString("servers", ""));
    urls.setHint("http://192.168.x.x:8081\nhttp://IP-TAILSCALE:8081");
    urls.setInputType(
        android.text.InputType.TYPE_CLASS_TEXT | android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE);
    form.addView(urls);
    Switch auto = new Switch(this);
    auto.setText("Restaurar downloads automaticamente");
    auto.setChecked(library.preferences.getBoolean("autoSync", true));
    form.addView(auto);
    Switch autoplay = new Switch(this);
    autoplay.setText("Reproduzir próximo automaticamente");
    autoplay.setChecked(library.preferences.getBoolean("autoplay", true));
    form.addView(autoplay);
    Switch metered = new Switch(this);
    metered.setText("Permitir novos downloads em rede tarifada");
    metered.setChecked(library.preferences.getBoolean("metered", false));
    form.addView(metered);
    metered.setOnCheckedChangeListener(
        (button, checked) -> {
          if (checked)
            new AlertDialog.Builder(this)
                .setMessage("Downloads podem consumir sua franquia de dados. Permitir?")
                .setNegativeButton("Cancelar", (d, w) -> metered.setChecked(false))
                .setOnCancelListener(d -> metered.setChecked(false))
                .setPositiveButton("Permitir", null)
                .show();
        });
    new AlertDialog.Builder(this)
        .setTitle("Servidores — um endereço por linha")
        .setView(form)
        .setNegativeButton("Cancelar", null)
        .setPositiveButton(
            "Salvar",
            (d, w) -> {
              String value = urls.getText().toString().trim();
              for (String url : value.split("[\\s,]+"))
                if (!url.isEmpty() && !url.matches("https?://[^/]+/?")) {
                  message("Use http://endereço:8081 sem caminhos adicionais");
                  return;
                }
              library
                  .preferences
                  .edit()
                  .putString("servers", value)
                  .putBoolean("autoSync", auto.isChecked())
                  .putBoolean("autoplay", autoplay.isChecked())
                  .putBoolean("metered", metered.isChecked())
                  .apply();
              player.setPauseAtEndOfMediaItems(!autoplay.isChecked());
              refresh();
            })
        .show();
  }

  private void discover() {
    nsd = (NsdManager) getSystemService(NSD_SERVICE);
    discovery =
        new NsdManager.DiscoveryListener() {
          public void onDiscoveryStarted(String type) {}

          public void onDiscoveryStopped(String type) {}

          public void onStartDiscoveryFailed(String type, int code) {
            message("Descoberta local indisponível; configure o endereço do servidor");
          }

          public void onStopDiscoveryFailed(String type, int code) {}

          public void onServiceLost(NsdServiceInfo service) {
            peers.remove(service.getServiceName());
          }

          public void onServiceFound(NsdServiceInfo service) {
            handler.post(
                () -> {
                  resolutions.add(service);
                  resolveNext();
                });
          }
        };
    try {
      nsd.discoverServices("_bjorn._tcp.", NsdManager.PROTOCOL_DNS_SD, discovery);
    } catch (Exception error) {
      message("Configure o endereço do servidor para conectar");
    }
  }

  private void resolveNext() {
    if (resolving || resolutions.isEmpty()) return;
    resolving = true;
    nsd.resolveService(
        resolutions.remove(),
        new NsdManager.ResolveListener() {
          public void onResolveFailed(NsdServiceInfo info, int code) {
            handler.post(
                () -> {
                  resolving = false;
                  resolveNext();
                });
          }

          public void onServiceResolved(NsdServiceInfo info) {
            handler.post(
                () -> {
                  if (info.getHost() != null) {
                    String host = info.getHost().getHostAddress();
                    if (host.contains(":")) host = "[" + host + "]";
                    peers.put(info.getServiceName(), "http://" + host + ":" + info.getPort());
                    refresh();
                  }
                  resolving = false;
                  resolveNext();
                });
          }
        });
  }

  @Override
  public boolean dispatchKeyEvent(KeyEvent event) {
    if (stage.getVisibility() == View.VISIBLE) {
      if (view.dispatchKeyEvent(event)) return true;
      if (event.getAction() == KeyEvent.ACTION_DOWN
          && event.getKeyCode() == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE) {
        if (player.isPlaying()) player.pause();
        else player.play();
        return true;
      }
    }
    if (event.getAction() == KeyEvent.ACTION_DOWN
        && event.getKeyCode() == KeyEvent.KEYCODE_MENU
        && focused != null) {
      JSONObject value = focused;
      work(
          () -> {
            boolean folder = false;
            for (JSONObject entry : library.list("folders"))
              if (value.optString("id").equals(entry.optString("id"))) folder = true;
            boolean directory = folder;
            runOnUiThread(() -> context(value, directory));
          });
      return true;
    }
    return super.dispatchKeyEvent(event);
  }

  @Override
  public void onBackPressed() {
    if (stage.getVisibility() == View.VISIBLE) {
      leavePlayer();
      return;
    }
    if (!path.isEmpty()) {
      path.remove(path.size() - 1);
      work(this::render);
      return;
    }
    super.onBackPressed();
  }

  @Override
  protected void onStart() {
    super.onStart();
    visible = true;
    handler.post(ticker);
  }

  @Override
  protected void onStop() {
    visible = false;
    handler.removeCallbacks(ticker);
    savePosition();
    player.pause();
    super.onStop();
  }

  @Override
  protected void onDestroy() {
    try {
      nsd.stopServiceDiscovery(discovery);
    } catch (Exception ignored) {
    }
    session.release();
    player.release();
    worker.shutdown();
    super.onDestroy();
  }
}
