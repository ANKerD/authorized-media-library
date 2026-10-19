package com.andisodantas.bjorn.firetv;

import android.util.Base64;
import java.io.*;
import java.security.MessageDigest;
import org.json.*;

final class SubtitleDelta {
  static String hex(byte[] bytes) {
    StringBuilder value = new StringBuilder();
    for (byte b : bytes) value.append(String.format("%02x", b & 255));
    return value.toString();
  }
  static String digest(File file) throws Exception {
    MessageDigest hash = MessageDigest.getInstance("SHA-256");
    try (InputStream input = new FileInputStream(file)) {
      byte[] buffer = new byte[1048576];
      int count;
      while ((count = input.read(buffer)) != -1) hash.update(buffer, 0, count);
    }
    return hex(hash.digest());
  }
  static File apply(JSONObject plan, File file, long baseSize) throws Exception {
    long size = plan.getLong("size");
    JSONArray operations = plan.getJSONArray("operations");
    if (size <= 0) throw new IOException("Atualização inválida");
    if (operations.length() == 0) {
      if (size != baseSize || !plan.getString("sha256").equals(plan.getString("base_sha256"))) throw new IOException("Versão incompatível");
      return null;
    }
    if (file.getParentFile().getUsableSpace() < size) throw new IOException("Espaço insuficiente");
    File staged = File.createTempFile(".subtitle-", ".mp4", file.getParentFile());
    boolean complete = false;
    try (RandomAccessFile source = new RandomAccessFile(file, "r"); FileOutputStream output = new FileOutputStream(staged)) {
      MessageDigest hash = MessageDigest.getInstance("SHA-256");
      byte[] buffer = new byte[1048576];
      long written = 0;
      for (int i = 0; i < operations.length(); i++) {
        JSONObject operation = operations.getJSONObject(i);
        if (operation.has("copy")) {
          JSONArray range = operation.getJSONArray("copy");
          long offset = range.getLong(0), remaining = range.getLong(1);
          if (range.length() != 2 || operation.has("data") || offset < 0 || remaining <= 0 || offset > baseSize || remaining > baseSize - offset || remaining > size - written) throw new IOException("Intervalo inválido");
          source.seek(offset);
          while (remaining > 0) {
            int count = source.read(buffer, 0, (int) Math.min(buffer.length, remaining));
            if (count <= 0) throw new IOException("Vídeo local incompleto");
            output.write(buffer, 0, count); hash.update(buffer, 0, count);
            remaining -= count; written += count;
          }
        } else {
          byte[] data = Base64.decode(operation.getString("data"), Base64.DEFAULT);
          if (data.length > size - written) throw new IOException("Tamanho inválido");
          output.write(data); hash.update(data); written += data.length;
        }
      }
      if (written != size || !hex(hash.digest()).equals(plan.getString("sha256"))) throw new IOException("Hash inválido");
      output.getFD().sync(); complete = true;
      return staged;
    } finally { if (!complete) staged.delete(); }
  }
}
