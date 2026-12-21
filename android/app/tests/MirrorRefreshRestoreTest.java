package com.rungic.plasma;

import java.io.File;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.HashMap;
import java.util.Map;

/** Unit tests for persistent refresh-rate restore marker (docs/124, #112); no Android device needed. */
public final class MirrorRefreshRestoreTest {
    private static final class FakeSettings implements MirrorRefreshRestore.SystemSettings {
        final Map<String,String> values=new HashMap<>();
        int getCount,putCount,deleteCount;

        @Override public String get(String key) {
            getCount++;
            return values.containsKey(key)?values.get(key):"null";
        }

        @Override public void put(String key,String value) {
            putCount++;
            values.put(key,value);
        }

        @Override public void delete(String key) {
            deleteCount++;
            values.remove(key);
        }
    }

    static void require(boolean value,String msg) {
        if(!value)throw new AssertionError(msg);
    }

    // covers: desktop.rungic-link-android/E2
    public static void main(String[] args) throws Exception {
        Path root=Files.createTempDirectory(Paths.get(args[0]),"mirror-refresh-");
        File stateDir=root.toFile();
        File marker=new File(stateDir,MirrorRefreshRestore.FILE_NAME);
        FakeSettings settings=new FakeSettings();

        // (c) Clean no-op when no marker exists
        settings.values.put(MirrorRefreshRestore.PEAK_KEY,"120.0");
        require(!MirrorRefreshRestore.restoreIfPending(stateDir,settings),"no-op when no marker");
        require(settings.putCount==0 && settings.deleteCount==0,"no settings writes on no-op");

        // (a) First record saves 120.0 / null; double-start after lock to 90.0 does NOT clobber baseline
        require(MirrorRefreshRestore.recordBeforeLock(stateDir,settings),"first record writes marker");
        require(marker.exists(),"marker created");
        settings.values.put(MirrorRefreshRestore.PEAK_KEY,"90.0");
        settings.values.put(MirrorRefreshRestore.MIN_KEY,"90.0");
        require(!MirrorRefreshRestore.recordBeforeLock(stateDir,settings),"second record does not overwrite marker");

        // (b) Recovery restores saved 120.0, deletes min_refresh_rate (saved as null), and removes marker
        require(MirrorRefreshRestore.restoreIfPending(stateDir,settings),"recovery runs when marker exists");
        require("120.0".equals(settings.values.get(MirrorRefreshRestore.PEAK_KEY)),"peak restored to 120.0");
        require(!settings.values.containsKey(MirrorRefreshRestore.MIN_KEY),"min deleted when saved as null");
        require(!marker.exists(),"marker removed after restore");

        // Second recovery after marker removal is a clean no-op
        int putsAfter=settings.putCount,deletesAfter=settings.deleteCount;
        require(!MirrorRefreshRestore.restoreIfPending(stateDir,settings),"second restore is no-op");
        require(settings.putCount==putsAfter && settings.deleteCount==deletesAfter,"no extra writes");

        // Also test restoring when both peak and min had explicit numeric values
        settings.values.put(MirrorRefreshRestore.PEAK_KEY,"144.0");
        settings.values.put(MirrorRefreshRestore.MIN_KEY,"60.0");
        require(MirrorRefreshRestore.recordBeforeLock(stateDir,settings),"record explicit pair");
        settings.values.put(MirrorRefreshRestore.PEAK_KEY,"90.0");
        settings.values.put(MirrorRefreshRestore.MIN_KEY,"90.0");
        require(MirrorRefreshRestore.restoreIfPending(stateDir,settings),"restore explicit pair");
        require("144.0".equals(settings.values.get(MirrorRefreshRestore.PEAK_KEY)),"peak restored to 144.0");
        require("60.0".equals(settings.values.get(MirrorRefreshRestore.MIN_KEY)),"min restored to 60.0");
        require(!marker.exists(),"marker removed");

        System.out.println("PASS mirror refresh-rate restore marker (no-op, double-start guard, null delete, numeric restore)");
    }
}
