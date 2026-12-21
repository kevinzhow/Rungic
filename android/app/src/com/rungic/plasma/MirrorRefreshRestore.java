// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.List;

/** Persistent crash/reboot-safe restore marker for Android display refresh-rate locking during
 * scrcpy lan mirroring (docs/124). Plain Java (tests/MirrorRefreshRestoreTest runs without Android). */
final class MirrorRefreshRestore {
    static final String FILE_NAME="mirror-refresh-rate.restore";
    static final String PEAK_KEY="peak_refresh_rate";
    static final String MIN_KEY="min_refresh_rate";

    interface SystemSettings {
        String get(String key) throws Exception;
        void put(String key,String value) throws Exception;
        void delete(String key) throws Exception;
    }

    private MirrorRefreshRestore() {}

    /** Atomically record current peak/min refresh rate before locking, unless a restore marker
     * already exists from an active or crashed session (never clobber the saved baseline with 90). */
    static boolean recordBeforeLock(File stateDir,SystemSettings settings) throws Exception {
        File marker=new File(stateDir,FILE_NAME);
        if(marker.exists())return false;
        String peak=normalizeValue(settings.get(PEAK_KEY));
        String min=normalizeValue(settings.get(MIN_KEY));
        String content=PEAK_KEY+"="+(peak==null?"null":peak)+"\n"
                +MIN_KEY+"="+(min==null?"null":min)+"\n";
        Path tmp=new File(stateDir,FILE_NAME+".tmp").toPath();
        Files.write(tmp,content.getBytes(StandardCharsets.UTF_8));
        try {
            Files.move(tmp,marker.toPath(),StandardCopyOption.REPLACE_EXISTING,StandardCopyOption.ATOMIC_MOVE);
        } catch(AtomicMoveNotSupportedException e) {
            Files.move(tmp,marker.toPath(),StandardCopyOption.REPLACE_EXISTING);
        }
        return true;
    }

    /** Restore saved refresh-rate settings if a marker exists, then remove the marker. Clean no-op
     * when no marker is present. */
    static boolean restoreIfPending(File stateDir,SystemSettings settings) throws Exception {
        File marker=new File(stateDir,FILE_NAME);
        if(!marker.exists())return false;
        List<String> lines=Files.readAllLines(marker.toPath(),StandardCharsets.UTF_8);
        boolean hasPeak=false,hasMin=false;
        String peak=null,min=null;
        for(String line:lines) {
            int eq=line.indexOf('=');
            if(eq<=0)continue;
            String key=line.substring(0,eq).trim();
            String val=normalizeValue(line.substring(eq+1));
            if(PEAK_KEY.equals(key)) { hasPeak=true;peak=val; }
            else if(MIN_KEY.equals(key)) { hasMin=true;min=val; }
        }
        if(hasPeak)applySetting(settings,PEAK_KEY,peak);
        if(hasMin)applySetting(settings,MIN_KEY,min);
        Files.deleteIfExists(marker.toPath());
        return true;
    }

    private static void applySetting(SystemSettings settings,String key,String value) throws Exception {
        if(value==null) {
            settings.delete(key);
        } else if(isValidRate(value)) {
            settings.put(key,value);
        }
    }

    private static String normalizeValue(String raw) {
        if(raw==null)return null;
        String trimmed=raw.trim();
        if(trimmed.isEmpty() || "null".equalsIgnoreCase(trimmed))return null;
        return isValidRate(trimmed)?trimmed:null;
    }

    private static boolean isValidRate(String value) {
        return value.matches("[0-9]+(\\.[0-9]+)?");
    }
}
