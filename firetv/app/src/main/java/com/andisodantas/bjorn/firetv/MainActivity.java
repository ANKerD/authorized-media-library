package com.andisodantas.bjorn.firetv;

import android.app.*;
import android.content.*;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.Bitmap;
import android.graphics.drawable.GradientDrawable;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.net.nsd.*;
import android.os.*;
import android.view.*;
import android.widget.*;
import android.util.LruCache;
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
  private final ExecutorService previews = Executors.newSingleThreadExecutor();
  private final LruCache<String, Bitmap> previewCache = new LruCache<>(5);
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final Map<String, String> peers = new ConcurrentHashMap<>();
  private final List<JSONObject> path = new CopyOnWriteArrayList<>();
  private Library library;
  private LinearLayout screen, rows;
  private FrameLayout root, stage;
  private TextView status, heading, playerTitle, seekIndicator;
  private LinearLayout queuePanel;
  private View queueButton;
  private PlayerView view;
  private ExoPlayer player;
  private MediaSession session;
  private Receiver receiver;
  private NsdManager nsd;
  private NsdManager.DiscoveryListener discovery;
  private final ArrayDeque<NsdServiceInfo> resolutions = new ArrayDeque<>();
  private boolean resolving;
  private JSONObject focused;
  private boolean refreshing, visible;
  private long playToken;
  private long pendingSeekMs = C.TIME_UNSET, seekStartMs;
  private final Runnable applySeek = () -> {
    long target = pendingSeekMs;
    pendingSeekMs = C.TIME_UNSET;
    seekIndicator.setVisibility(View.GONE);
    if (target != C.TIME_UNSET) player.seekTo(target);
  };
  private final Runnable ticker =
      new Runnable() {
        public void run() {
          if (!visible) return;
          savePosition();
          refresh();
          handler.postDelayed(this, 15000);
        }
      };

  @Override
  public void onCreate(Bundle saved) {
    super.onCreate(saved);
    if (saved != null) {
      ArrayList<String> folders = saved.getStringArrayList("path");
      if (folders != null)
        for (String folder : folders)
          try {
            path.add(new JSONObject(folder));
          } catch (org.json.JSONException ignored) {
            path.clear();
            break;
          }
    }
    library = new Library(this);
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
    player =
        new ExoPlayer.Builder(this)
            .setSeekBackIncrementMs(15000)
            .setSeekForwardIncrementMs(15000)
            .build();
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
    view.setControllerAutoShow(false);
    view.setShowBuffering(PlayerView.SHOW_BUFFERING_WHEN_PLAYING);
    view.setKeepScreenOn(true);
    view.setShowSubtitleButton(true);
    stage.addView(view, new FrameLayout.LayoutParams(-1, -1));
    playerTitle = text("", 20);
    playerTitle.setTypeface(null, Typeface.BOLD);
    playerTitle.setPadding(dp(24), dp(16), dp(24), dp(16));
    playerTitle.setShadowLayer(dp(3), 0, dp(1), Color.BLACK);
    playerTitle.setMaxLines(2);
    playerTitle.setEllipsize(android.text.TextUtils.TruncateAt.END);
    FrameLayout.LayoutParams titleParams = new FrameLayout.LayoutParams(-1, -2, Gravity.TOP);
    titleParams.setMarginEnd(dp(32));
    stage.addView(playerTitle, titleParams);
    seekIndicator = text("", 20);
    seekIndicator.setTypeface(null, Typeface.BOLD);
    seekIndicator.setShadowLayer(dp(3), 0, dp(1), Color.BLACK);
    seekIndicator.setVisibility(View.GONE);
    FrameLayout.LayoutParams seekParams = new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER);
    seekParams.bottomMargin = dp(96);
    stage.addView(seekIndicator, seekParams);
    view.setControllerVisibilityListener((PlayerView.ControllerVisibilityListener) visibility ->
        playerTitle.setVisibility(visibility));
    LinearLayout controls = view.findViewById(androidx.media3.ui.R.id.exo_basic_controls);
    queueButton = getLayoutInflater().inflate(R.layout.queue_button, controls, false);
    queueButton.setOnClickListener(v -> showQueue());
    controls.addView(queueButton, 0);
    view.findViewById(androidx.media3.ui.R.id.exo_rew_with_amount)
        .setOnClickListener(v -> queueSeek(-15000));
    view.findViewById(androidx.media3.ui.R.id.exo_ffwd_with_amount)
        .setOnClickListener(v -> queueSeek(15000));
    queuePanel = column();
    queuePanel.setPadding(dp(20), dp(20), dp(20), dp(20));
    queuePanel.setBackgroundColor(Color.rgb(20, 28, 36));
    queuePanel.setVisibility(View.GONE);
    stage.addView(queuePanel, new FrameLayout.LayoutParams(dp(360), -1, Gravity.END));
    player.addListener(
        new Player.Listener() {
          @Override
          public void onMediaItemTransition(MediaItem item, int reason) {
            cancelSeek();
            CharSequence title = item == null ? null : item.mediaMetadata.title;
            playerTitle.setText(title == null ? "" : title);
            if (queuePanel.getVisibility() == View.VISIBLE) showQueue();
          }

          @Override
          public void onPositionDiscontinuity(
              Player.PositionInfo oldPosition, Player.PositionInfo nextPosition, int reason) {
            if (pendingSeekMs != C.TIME_UNSET) cancelSeek();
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
    List<JSONObject> watching = new ArrayList<>();
    if (path.isEmpty()) {
      for (JSONObject item : library.list("items")) {
        double position = library.progress(item);
        if (item.optString("content_type").startsWith("video/") && position > 0) watching.add(item);
      }
      watching.sort((a, b) -> Long.compare(
          library.object("lastPlayed").optLong(b.optString("id")),
          library.object("lastPlayed").optLong(a.optString("id"))));
      Set<String> seenFolders = new HashSet<>();
      Map<String, String> parents = new HashMap<>();
      for (JSONObject directory : library.list("folders"))
        parents.put(directory.optString("id"), directory.isNull("parent_id") ? "" : directory.optString("parent_id"));
      watching.removeIf(item -> {
        String root = item.isNull("folder_id") ? item.optString("id") : item.optString("folder_id");
        Set<String> visited = new HashSet<>();
        while (visited.add(root) && parents.containsKey(root) && !parents.get(root).isEmpty()) root = parents.get(root);
        return !seenFolders.add(item.optString("server_id") + ":" + root);
      });
      watching.removeIf(item -> {
        double duration = library.object("duration").optDouble(item.optString("id"), 0);
        return duration <= 0 || library.progress(item) / duration >= .9
            || !(library.local(item) || (library.online(item)
                && (item.isNull("processing_state") || "ready".equals(item.optString("processing_state")))));
      });
      if (watching.size() > 5) watching.subList(5, watching.size()).clear();
    }
    for (JSONObject value : library.list("folders"))
      if (parent.equals(value.isNull("parent_id") ? "" : value.optString("parent_id")))
        folders.add(value);
    folders.sort(
        Comparator.comparing(value -> value.optString("name"), String.CASE_INSENSITIVE_ORDER));
    for (JSONObject item : library.list("items"))
      if (parent.equals(item.isNull("folder_id") ? "" : item.optString("folder_id")))
        items.add(item);
    List<String> labels = new ArrayList<>();
    List<Double> progressValues = new ArrayList<>();
    List<Boolean> directories = new ArrayList<>();
    List<JSONObject> values = new ArrayList<>();
    for (JSONObject value : folders) {
      values.add(value);
      directories.add(true);
      labels.add("▸  " + value.optString("name"));
      progressValues.add(0.0);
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
                ? "Download anterior não concluído"
                : download[2] > 0
                    ? String.format(Locale.US, "Baixando %.0f%%", 100.0 * download[1] / download[2])
                    : "Aguardando download";
      double duration = library.object("duration").optDouble(item.optString("id"), 0);
      double progress = library.progress(item);
      progressValues.add(!library.kind(item).equals("music") && duration > 0 && progress > 0
          ? Math.min(1, progress / duration) : 0.0);
      values.add(item);
      directories.add(false);
      labels.add(item.optString("title") + "\n" + detail);
    }
    boolean online = !library.routes.isEmpty();
    String storageWarning = library.storageWarning;
    String title = path.isEmpty() ? "Bjorn Fire TV" : path.get(path.size() - 1).optString("name");
    runOnUiThread(
        () -> {
          if (isFinishing()) return;
          String focus = focused == null ? "" : focused.optString("id");
          rows.removeAllViews();
          heading.setText(title);
          status.setText(
              !storageWarning.isEmpty()
                  ? storageWarning
                  : online ? "Conectado" : "Offline — biblioteca e downloads preservados");
          status.setTextColor(
              online && storageWarning.isEmpty()
                  ? Color.rgb(96, 223, 145)
                  : Color.rgb(255, 92, 115));
          if (!watching.isEmpty()) {
            TextView label = text("Continuar assistindo", 20);
            label.setTypeface(null, Typeface.BOLD);
            label.setPadding(0, dp(8), 0, dp(8));
            rows.addView(label);
            HorizontalScrollView scroll = new HorizontalScrollView(this);
            scroll.setFillViewport(false);
            LinearLayout cards = new LinearLayout(this);
            scroll.addView(cards);
            LinearLayout.LayoutParams scrollParams = new LinearLayout.LayoutParams(-1, -2);
            scrollParams.bottomMargin = dp(16);
            rows.addView(scroll, scrollParams);
            for (JSONObject item : watching) {
              LinearLayout card = column();
              card.setPadding(dp(6), dp(6), dp(6), dp(6));
              card.setFocusable(true);
              card.setContentDescription("Continuar assistindo " + item.optString("title"));
              card.setOnClickListener(v -> open(item));
              card.setOnFocusChangeListener((v, hasFocus) -> {
                if (hasFocus) focused = item;
                v.setBackgroundColor(hasFocus ? Color.rgb(87, 29, 47) : Color.rgb(28, 39, 50));
              });
              card.getOnFocusChangeListener().onFocusChange(card, false);
              ImageView image = new ImageView(this);
              image.setBackgroundColor(Color.rgb(45, 55, 65));
              image.setImageResource(android.R.drawable.ic_media_play);
              image.setScaleType(ImageView.ScaleType.CENTER_INSIDE);
              card.addView(image, new LinearLayout.LayoutParams(-1, dp(100)));
              TextView name = text(item.optString("title"), 16);
              name.setSingleLine(true);
              name.setEllipsize(android.text.TextUtils.TruncateAt.END);
              card.addView(name);
              ProgressBar progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
              progress.setProgress((int) (100 * library.progress(item)
                  / library.object("duration").optDouble(item.optString("id"))));
              card.addView(progress, new LinearLayout.LayoutParams(-1, dp(6)));
              LinearLayout.LayoutParams cardParams = new LinearLayout.LayoutParams(dp(192), -2);
              cardParams.setMarginEnd(dp(8));
              cards.addView(card, cardParams);
              if (focus.equals(item.optString("id"))) card.requestFocus();
              loadPreview(item, image);
            }
          }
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
            row.setOnFocusChangeListener(
                (v, hasFocus) -> {
                  if (hasFocus) focused = value;
                  v.setBackgroundColor(hasFocus ? Color.rgb(87, 29, 47) : Color.rgb(28, 39, 50));
                });
            FrameLayout container = new FrameLayout(this);
            container.addView(row, new FrameLayout.LayoutParams(-1, -2));
            double progress = progressValues.get(i);
            if (progress > 0) {
              row.setPadding(dp(16), dp(8), dp(168), dp(8));
              row.setContentDescription(labels.get(i).replace('\n', ' ') +
                  (progress >= .9 ? ", Visto" : ", " + Math.round(progress * 100) + "% assistido"));
              FrameLayout.LayoutParams indicator =
                  new FrameLayout.LayoutParams(progress >= .9 ? -2 : dp(120), -2, Gravity.END | Gravity.CENTER_VERTICAL);
              indicator.setMarginEnd(dp(16));
              if (progress >= .9) {
                TextView chip = text("Visto", 14);
                chip.setTextColor(Color.rgb(178, 226, 193));
                chip.setPadding(dp(12), dp(4), dp(12), dp(4));
                GradientDrawable background = new GradientDrawable();
                background.setColor(Color.rgb(38, 72, 56));
                background.setCornerRadius(dp(16));
                chip.setBackground(background);
                chip.setElevation(dp(8));
                container.addView(chip, indicator);
              } else {
                ProgressBar bar = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
                bar.setProgressTintList(android.content.res.ColorStateList.valueOf(Color.rgb(255, 88, 122)));
                bar.setProgressBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(85, 99, 110)));
                bar.setProgress((int) Math.round(progress * 100));
                bar.setElevation(dp(8));
                indicator.height = dp(6);
                container.addView(bar, indicator);
              }
            }
            LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
            params.bottomMargin = dp(8);
            rows.addView(container, params);
            if (focus.equals(value.optString("id")) && watching.stream().noneMatch(item -> item.optString("id").equals(focus))) row.requestFocus();
          }
          if (values.isEmpty()) rows.addView(text("Nenhum arquivo nesta pasta", 18));
        });
  }

  private void loadPreview(JSONObject item, ImageView image) {
    double position = library.progress(item);
    String key = item.optString("id") + ":" + item.optString("revision") + ":" + (long) (position / 30);
    Bitmap cached = previewCache.get(key);
    if (cached != null) { image.setScaleType(ImageView.ScaleType.CENTER_CROP); image.setImageBitmap(cached); return; }
    String source = library.local(item) ? library.file(item).getAbsolutePath() : library.remote(item);
    previews.execute(() -> {
      if (!image.isAttachedToWindow()) return;
      MediaMetadataRetriever retriever = new MediaMetadataRetriever();
      try {
        if (source.startsWith("http")) retriever.setDataSource(source, new HashMap<>());
        else retriever.setDataSource(source);
        Bitmap bitmap = android.os.Build.VERSION.SDK_INT >= 27
            ? retriever.getScaledFrameAtTime((long) (position * 1_000_000), MediaMetadataRetriever.OPTION_CLOSEST_SYNC, dp(192), dp(100))
            : retriever.getFrameAtTime((long) (position * 1_000_000), MediaMetadataRetriever.OPTION_CLOSEST_SYNC);
        if (bitmap != null) runOnUiThread(() -> {
          previewCache.put(key, bitmap);
          image.setScaleType(ImageView.ScaleType.CENTER_CROP);
          image.setImageBitmap(bitmap);
        });
      } catch (Exception ignored) { }
      finally { try { retriever.release(); } catch (java.io.IOException ignored) { } }
    });
  }

  private void open(JSONObject item) {
    long token = ++playToken;
    work(
        () -> {
          if (!library.local(item) && !library.online(item)) {
            message("Arquivo indisponível offline");
            return;
          }
          if (library.kind(item).equals("document")) {
            if (!library.local(item)) {
              message("Este documento não está disponível na TV.");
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
          boolean after = false;
          for (JSONObject next : library.list("items")) {
            if (next.optString("id").equals(item.optString("id"))) {
              after = true;
              continue;
            }
            if (after
                && next.optString("folder_id").equals(item.optString("folder_id"))
                && (next.optString("content_type").startsWith("video/")
                    || next.optString("content_type").startsWith("audio/"))
                && (library.local(next) || library.online(next))) selected.add(next);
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

  void receiverError(String text) {
    message(text);
  }

  void receiveMedia() {
    playToken++;
    savePosition();
    player.setShuffleModeEnabled(false);
    screen.setVisibility(View.GONE);
    stage.setVisibility(View.VISIBLE);
    view.requestFocus();
    view.showController();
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
    cancelSeek();
    savePosition();
    queuePanel.setVisibility(View.GONE);
    stage.setVisibility(View.GONE);
    screen.setVisibility(View.VISIBLE);
    work(this::render);
  }

  private void queueSeek(long offset) {
    if (pendingSeekMs == C.TIME_UNSET) seekStartMs = pendingSeekMs = player.getCurrentPosition();
    long duration = player.getDuration();
    pendingSeekMs = Math.max(0, pendingSeekMs + offset);
    if (duration != C.TIME_UNSET) pendingSeekMs = Math.min(duration, pendingSeekMs);
    long seconds = (pendingSeekMs - seekStartMs) / 1000;
    seekIndicator.setText((seconds > 0 ? "+" : "") + seconds + " s");
    seekIndicator.setVisibility(View.VISIBLE);
    handler.removeCallbacks(applySeek);
    handler.postDelayed(applySeek, 500);
  }

  private void cancelSeek() {
    handler.removeCallbacks(applySeek);
    pendingSeekMs = C.TIME_UNSET;
    seekIndicator.setVisibility(View.GONE);
  }

  private void showQueue() {
    queuePanel.removeAllViews();
    TextView label = text("Fila de reprodução", 22);
    label.setTypeface(null, Typeface.BOLD);
    label.setPadding(0, 0, 0, dp(16));
    queuePanel.addView(label);
    ScrollView scroll = new ScrollView(this);
    LinearLayout items = column();
    scroll.addView(items);
    queuePanel.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
    View current = null;
    for (int i = 0; i < player.getMediaItemCount(); i++) {
      final int index = i;
      CharSequence title = player.getMediaItemAt(i).mediaMetadata.title;
      String name = title == null || title.length() == 0 ? "Mídia " + (i + 1) : title.toString();
      boolean playing = i == player.getCurrentMediaItemIndex();
      Button row = button((playing ? "▶  " : "") + name, () -> {
        if (index != player.getCurrentMediaItemIndex()) player.seekTo(index, 0);
        closeQueue();
      });
      row.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
      row.setAllCaps(false);
      row.setFocusableInTouchMode(true);
      items.addView(row, new LinearLayout.LayoutParams(-1, -2));
      if (playing) current = row;
    }
    queuePanel.setVisibility(View.VISIBLE);
    if (current != null) current.requestFocus();
  }

  private void closeQueue() {
    queuePanel.setVisibility(View.GONE);
    view.showController();
    queueButton.requestFocus();
  }

  private void settings() {
    LinearLayout form = column();
    form.setPadding(dp(24), dp(8), dp(24), 0);
    TextView discoveryHelp = new TextView(this);
    discoveryHelp.setText(
        "Servidores da rede são descobertos e salvos automaticamente. O app tenta reconectar ao"
            + " abrir novamente.");
    form.addView(discoveryHelp);
    EditText urls = new EditText(this);
    urls.setText(library.preferences.getString("servers", ""));
    urls.setHint("http://192.168.x.x:8081\nhttp://IP-TAILSCALE:8081");
    urls.setInputType(
        android.text.InputType.TYPE_CLASS_TEXT | android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE);
    form.addView(urls);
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
              library.preferences.edit().putString("servers", value).apply();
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
      if (queuePanel.getVisibility() == View.VISIBLE) return super.dispatchKeyEvent(event);
      if (view.dispatchKeyEvent(event)) return true;
      if (event.getAction() == KeyEvent.ACTION_DOWN
          && event.getKeyCode() == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE) {
        if (player.isPlaying()) player.pause();
        else player.play();
        return true;
      }
    }
    return super.dispatchKeyEvent(event);
  }

  @Override
  public void onBackPressed() {
    if (queuePanel.getVisibility() == View.VISIBLE) {
      closeQueue();
      return;
    }
    playToken++;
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
  protected void onSaveInstanceState(Bundle state) {
    ArrayList<String> folders = new ArrayList<>();
    for (JSONObject folder : path) folders.add(folder.toString());
    state.putStringArrayList("path", folders);
    super.onSaveInstanceState(state);
  }

  @Override
  protected void onStart() {
    super.onStart();
    visible = true;
    receiver = new Receiver(this, player);
    try {
      receiver.open();
    } catch (Exception error) {
      receiver.close();
      receiver = null;
      message("Não foi possível iniciar o receptor na rede.");
    }
    handler.post(ticker);
  }

  @Override
  protected void onStop() {
    visible = false;
    if (receiver != null) {
      receiver.close();
      receiver = null;
    }
    handler.removeCallbacks(ticker);
    savePosition();
    player.pause();
    super.onStop();
  }

  @Override
  protected void onDestroy() {
    cancelSeek();
    try {
      nsd.stopServiceDiscovery(discovery);
    } catch (Exception ignored) {
    }
    session.release();
    player.release();
    worker.shutdown();
    previews.shutdownNow();
    super.onDestroy();
  }
}
