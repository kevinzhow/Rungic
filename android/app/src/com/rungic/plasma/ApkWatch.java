// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import java.io.FileWriter;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.attribute.BasicFileAttributes;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.TimeZone;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/** A root backend (DeviceDaemon, MediaDaemon, ClipboardDaemon) runs the code of the APK path it was
 * started with, and the device backend starts the screen server from that path too. `pm install -r`
 * deletes the file; the backend kept running the old code and could not start the screen server any
 * more (G100, 2026-12-22: "Screen server did not start" after 2.48 was installed, until
 * android-device was started again). Its supervisor (system/android-{device,media,clipboard} watch)
 * reads `pm path` again before every start, so the backend only has to end: every [PERIOD_MS] it
 * checks its path, and once the file is gone and nothing is in use it writes one line and exits 0.
 * While something is in use (a screen session, a call's audio, a request) it waits for it to end.
 * A path it cannot check (no permission) counts as present: no exit on a guess. */
public final class ApkWatch {
    public static final long PERIOD_MS=10_000;
    private final Path apk;
    private final BooleanSupplier idle;
    private final Consumer<String> log;
    private boolean waiting;

    ApkWatch(String apk,BooleanSupplier idle,Consumer<String> log) {
        this.apk=Paths.get(apk);this.idle=idle;this.log=log;
    }

    /** Whether the backend should exit now. */
    boolean check() {
        if(!gone(apk))return false;
        if(!idle.getAsBoolean()) {
            if(!waiting)log.accept("apk-replaced waiting-for-idle");
            waiting=true;
            return false;
        }
        log.accept("apk-replaced exiting");
        return true;
    }

    /** Only "no such file" means gone; a permission or I/O error does not. */
    static boolean gone(Path path) {
        try {
            Files.readAttributes(path,BasicFileAttributes.class);
            return false;
        } catch(NoSuchFileException e) {
            return true;
        } catch(IOException|RuntimeException e) {
            return false;
        }
    }

    /** Checks [apk] on a daemon thread for the life of the process. No path (an old supervisor that
     * does not pass one): nothing is watched. */
    public static void start(String apk,BooleanSupplier idle,Consumer<String> log) {
        if(apk==null || apk.isEmpty())return;
        ApkWatch watch=new ApkWatch(apk,idle,log);
        Thread thread=new Thread(() -> {
            for(;;) {
                try { Thread.sleep(PERIOD_MS); } catch(InterruptedException e) { return; }
                if(watch.check())System.exit(0);
            }
        },"apk-watch");
        thread.setDaemon(true);
        thread.start();
    }

    /** A line in the supervisor's lifecycle.log (the backend's cwd), in its format: UTC time, words. */
    public static Consumer<String> lifecycleLog(String file) {
        return line -> {
            SimpleDateFormat utc=new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'",Locale.ROOT);
            utc.setTimeZone(TimeZone.getTimeZone("UTC"));
            try(FileWriter out=new FileWriter(file,true)) { out.write(utc.format(new Date())+" "+line+"\n"); }
            catch(IOException ignored) {}
        };
    }
}
