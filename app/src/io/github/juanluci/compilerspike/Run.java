package io.github.juanluci.compilerspike;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Log;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * Runs one command inside this app's own process (its uid and SELinux domain), with ProcessBuilder:
 *
 *   am instrument -w -e cmd 'shell text' PKG/io.github.juanluci.compilerspike.Run      (through /system/bin/sh -c)
 *   am instrument -w -e direct 'libexe_rustc.so -vV' PKG/io.github.juanluci.compilerspike.Run  (no shell at all)
 *
 * The environment names the folders: NLD (this app's native library folder), OTHER_NLD (the host APK's, for the
 * client), FILES, CACHE. The whole output goes to FILES/last.log; its tail comes back in the result.
 */
public class Run extends Instrumentation {
    private static final String HOST = "io.github.juanluci.compilerspike";
    private Bundle args;

    @Override
    public void onCreate(Bundle arguments) {
        args = arguments;
        start();
    }

    @Override
    public void onStart() {
        Bundle result = new Bundle();
        StringBuilder text = new StringBuilder();
        try {
            Context c = getTargetContext();
            String nld = c.getApplicationInfo().nativeLibraryDir;
            String other = "";
            try {
                ApplicationInfo info = c.getPackageManager().getApplicationInfo(HOST, 0);
                other = info.nativeLibraryDir;
            } catch (Exception e) {
                other = "unavailable: " + e;
            }
            String files = c.getFilesDir().getAbsolutePath();
            String cache = c.getCacheDir().getAbsolutePath();
            List<String> command = new ArrayList<>();
            String direct = args.getString("direct");
            if (direct != null) {
                for (String part : direct.trim().split(" +")) command.add(part);
                if (!command.get(0).startsWith("/")) command.set(0, nld + "/" + command.get(0));
            } else {
                command.add("/system/bin/sh");
                command.add("-c");
                command.add(args.getString("cmd", "id"));
            }
            ProcessBuilder pb = new ProcessBuilder(command);
            Map<String, String> env = pb.environment();
            env.put("NLD", nld);
            env.put("OTHER_NLD", other);
            env.put("FILES", files);
            env.put("CACHE", cache);
            env.put("HOME", files);
            env.put("TMPDIR", cache);
            pb.directory(new File(files));
            pb.redirectErrorStream(true);
            long started = SystemClock.elapsedRealtime();
            Process p = pb.start();
            File log = new File(files, "last.log");
            StringBuilder tail = new StringBuilder();
            try (InputStream in = p.getInputStream(); OutputStream out = new FileOutputStream(log)) {
                byte[] buf = new byte[65536];
                int n;
                while ((n = in.read(buf)) > 0) {
                    out.write(buf, 0, n);
                    tail.append(new String(buf, 0, n, StandardCharsets.UTF_8));
                    if (tail.length() > 60000) tail.delete(0, tail.length() - 30000);
                }
            }
            int code = p.waitFor();
            long ms = SystemClock.elapsedRealtime() - started;
            text.append(tail).append("\n[spike] uid=").append(android.os.Process.myUid())
                .append(" exit=").append(code).append(" ms=").append(ms)
                .append(" nld=").append(nld).append(" other=").append(other).append('\n');
        } catch (Throwable t) {
            text.append("[spike] exception: ").append(Log.getStackTraceString(t)).append('\n');
        }
        result.putString("stream", text.toString());
        finish(Activity.RESULT_OK, result);
    }
}
