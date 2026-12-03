package com.andisodantas.bjorn.firetv;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Handler;
import android.os.Looper;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MediaMetadata;
import androidx.media3.common.Player;
import fi.iki.elonen.NanoHTTPD;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InterfaceAddress;
import java.net.NetworkInterface;
import java.net.URI;
import java.util.Collections;
import java.util.HashMap;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;

/** Receiver is available only while the TV app is in the foreground. */
final class Receiver extends NanoHTTPD {
  private final MainActivity activity;
  private final Player player;
  private final Handler main = new Handler(Looper.getMainLooper());
  private final NsdManager nsd;
  private final WifiManager.MulticastLock multicast;
  private final String token = UUID.randomUUID().toString();
  private NsdManager.RegistrationListener registration;

  Receiver(MainActivity activity, Player player) {
    super(0);
    this.activity = activity;
    this.player = player;
    nsd = (NsdManager) activity.getSystemService(Context.NSD_SERVICE);
    WifiManager wifi =
        (WifiManager) activity.getApplicationContext().getSystemService(Context.WIFI_SERVICE);
    multicast = wifi == null ? null : wifi.createMulticastLock("bjorn-receiver");
  }

  void open() throws Exception {
    start(5000, false);
    if (multicast != null) multicast.acquire();
    String id = activity.getPreferences(Context.MODE_PRIVATE).getString("receiver_id", "");
    if (id.isEmpty()) {
      id = UUID.randomUUID().toString();
      activity.getPreferences(Context.MODE_PRIVATE).edit().putString("receiver_id", id).apply();
    }
    NsdServiceInfo info = new NsdServiceInfo();
    info.setServiceName("Bjorn Fire TV");
    info.setServiceType("_bjorncast._tcp.");
    info.setPort(getListeningPort());
    info.setAttribute("id", id);
    info.setAttribute("token", token);
    registration =
        new NsdManager.RegistrationListener() {
          public void onServiceRegistered(NsdServiceInfo service) {}

          public void onRegistrationFailed(NsdServiceInfo service, int code) {
            activity.receiverError("Não foi possível anunciar o receptor na rede (" + code + ").");
          }

          public void onServiceUnregistered(NsdServiceInfo service) {}

          public void onUnregistrationFailed(NsdServiceInfo service, int code) {}
        };
    nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, registration);
  }

  void close() {
    if (registration != null) {
      try {
        nsd.unregisterService(registration);
      } catch (IllegalArgumentException ignored) {
      }
      registration = null;
    }
    if (multicast != null && multicast.isHeld()) multicast.release();
    stop();
  }

  private static boolean onLocalNetwork(String host) {
    try {
      InetAddress peer = InetAddress.getByName(host);
      if (!(peer instanceof Inet4Address)) return false;
      byte[] address = peer.getAddress();
      for (NetworkInterface network : Collections.list(NetworkInterface.getNetworkInterfaces())) {
        if (!network.isUp() || network.isLoopback()) continue;
        for (InterfaceAddress entry : network.getInterfaceAddresses()) {
          if (!(entry.getAddress() instanceof Inet4Address)) continue;
          int prefix = entry.getNetworkPrefixLength();
          if (prefix <= 0 || prefix > 32) continue;
          byte[] own = entry.getAddress().getAddress();
          boolean match = true;
          for (int i = 0; i < 4; i++) {
            int bits = Math.min(8, Math.max(0, prefix - i * 8));
            int mask = (0xff << (8 - bits)) & 0xff;
            if ((address[i] & mask) != (own[i] & mask)) match = false;
          }
          if (match) return true;
        }
      }
    } catch (Exception ignored) {
    }
    return false;
  }

  @Override
  public Response serve(IHTTPSession request) {
    if (!onLocalNetwork(request.getRemoteIpAddress())
        || !token.equals(request.getHeaders().get("x-bjorn-token")))
      return answer(Response.Status.FORBIDDEN, "{}");
    if (!"/receiver".equals(request.getUri())) return answer(Response.Status.NOT_FOUND, "{}");
    JSONObject input = new JSONObject();
    if (request.getMethod() == Method.POST) {
      try {
        int length = Integer.parseInt(request.getHeaders().getOrDefault("content-length", "0"));
        if (length <= 0 || length > 8192) return answer(Response.Status.BAD_REQUEST, "{}");
        HashMap<String, String> files = new HashMap<>();
        request.parseBody(files);
        input = new JSONObject(files.get("postData"));
        String action = input.getString("action");
        if (action.equals("start")) {
          URI uri = new URI(input.getString("url"));
          if (!"http".equals(uri.getScheme())
              || !request.getRemoteIpAddress().equals(uri.getHost())
              || uri.getPort() < 1
              || uri.getUserInfo() != null
              || uri.getQuery() != null
              || uri.getFragment() != null
              || !uri.getPath().matches("/api/media/[a-f0-9]{64}"))
            return answer(Response.Status.BAD_REQUEST, "{}");
        } else if (!action.matches("play|pause|stop|seek"))
          return answer(Response.Status.BAD_REQUEST, "{}");
        double position = input.optDouble("position", 0);
        if (!Double.isFinite(position) || position < 0 || position > Long.MAX_VALUE / 1000.0)
          return answer(Response.Status.BAD_REQUEST, "{}");
      } catch (Exception error) {
        return answer(Response.Status.BAD_REQUEST, "{}");
      }
    } else if (request.getMethod() != Method.GET)
      return answer(Response.Status.METHOD_NOT_ALLOWED, "{}");

    JSONObject command = input;
    JSONObject result = new JSONObject();
    CountDownLatch done = new CountDownLatch(1);
    main.post(
        () -> {
          try {
            if (request.getMethod() == Method.POST) {
              String action = command.getString("action");
              switch (action) {
                case "start":
                  activity.receiveMedia();
                  String url = command.getString("url");
                  String id = url.substring(url.lastIndexOf('/') + 1);
                  player.setMediaItem(
                      new MediaItem.Builder()
                          .setMediaId(id)
                          .setUri(url)
                          .setMediaMetadata(
                              new MediaMetadata.Builder()
                                  .setTitle(command.optString("title", ""))
                                  .build())
                          .build(),
                      (long) (command.optDouble("position", 0) * 1000));
                  player.prepare();
                  player.play();
                  break;
                case "play":
                  player.play();
                  break;
                case "pause":
                  player.pause();
                  break;
                case "stop":
                  player.stop();
                  break;
                case "seek":
                  player.seekTo((long) (command.getDouble("position") * 1000));
                  break;
              }
            }
            String state =
                player.getPlaybackState() == Player.STATE_BUFFERING
                    ? "TRANSITIONING"
                    : player.getPlaybackState() == Player.STATE_READY
                        ? (player.isPlaying()
                            ? "PLAYING"
                            : player.getPlayWhenReady() ? "TRANSITIONING" : "PAUSED_PLAYBACK")
                        : "STOPPED";
            result.put("state", state);
            result.put("position", Math.max(0, player.getCurrentPosition()) / 1000.0);
            long duration = player.getDuration();
            result.put(
                "duration",
                duration == C.TIME_UNSET ? JSONObject.NULL : Math.max(0, duration) / 1000.0);
            if (player.getPlayerError() != null)
              result.put("error", player.getPlayerError().getErrorCodeName());
          } catch (Exception error) {
            try {
              result.put("error", "Comando inválido");
            } catch (Exception ignored) {
            }
          } finally {
            done.countDown();
          }
        });
    try {
      if (!done.await(5, TimeUnit.SECONDS)) return answer(Response.Status.INTERNAL_ERROR, "{}");
    } catch (InterruptedException error) {
      Thread.currentThread().interrupt();
      return answer(Response.Status.INTERNAL_ERROR, "{}");
    }
    return answer(Response.Status.OK, result.toString());
  }

  private static Response answer(Response.Status status, String body) {
    Response response = newFixedLengthResponse(status, "application/json", body);
    response.addHeader("Cache-Control", "no-store");
    return response;
  }
}
