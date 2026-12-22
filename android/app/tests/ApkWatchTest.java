// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import java.io.File;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;

/** covers: desktop.host-bridges/E7
 * ApkWatch: a backend whose APK was replaced ends, but only once nothing is in use, and never on a
 * path it cannot check (G100 2026-12-22: the screen server could not start after `pm install -r`). */
public final class ApkWatchTest {
    private static void check(boolean condition,String what) {
        if(!condition)throw new AssertionError(what);
    }

    public static void main(String[] args) throws Exception {
        File dir=Files.createTempDirectory(new File(args[0]).toPath(),"apk").toFile();
        File apk=new File(dir,"base.apk");
        check(apk.createNewFile(),"apk");
        AtomicBoolean idle=new AtomicBoolean(false);
        List<String> log=new ArrayList<>();
        ApkWatch watch=new ApkWatch(apk.getPath(),idle::get,log::add);

        check(!watch.check() && log.isEmpty(),"the APK is there: keep running, say nothing");
        check(apk.delete(),"replace");
        check(!watch.check() && !watch.check(),"gone, a session in use: keep running");
        check(log.equals(List.of("apk-replaced waiting-for-idle")),"one line while waiting: "+log);
        idle.set(true);
        check(watch.check(),"gone and idle: exit");
        check(log.equals(List.of("apk-replaced waiting-for-idle","apk-replaced exiting")),"one line on exit: "+log);

        // Gone at once with nothing in use: exactly one line.
        List<String> quiet=new ArrayList<>();
        check(new ApkWatch(new File(dir,"other.apk").getPath(),() -> true,quiet::add).check(),"gone, idle");
        check(quiet.equals(List.of("apk-replaced exiting")),"one line: "+quiet);

        // A path it may not look into (shell's view of another app's directory) is not a missing one.
        File locked=new File(dir,"locked");
        check(locked.mkdir(),"locked dir");
        File inside=new File(locked,"base.apk");
        check(inside.createNewFile(),"inside");
        check(locked.setExecutable(false,false) && locked.setReadable(false,false),"chmod");
        try {
            if(!inside.exists()) {                      // root reads through permissions: nothing to show
                List<String> none=new ArrayList<>();
                check(!new ApkWatch(inside.getPath(),() -> true,none::add).check() && none.isEmpty(),
                        "no permission counts as present");
            }
        } finally {
            locked.setExecutable(true,false);locked.setReadable(true,false);
        }

        // The lifecycle.log line, in the supervisor's format.
        File lifecycle=new File(dir,"lifecycle.log");
        ApkWatch.lifecycleLog(lifecycle.getPath()).accept("apk-replaced exiting");
        String line=new String(Files.readAllBytes(lifecycle.toPath()),"UTF-8");
        check(line.matches("\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ apk-replaced exiting\n"),"format: "+line);

        // No path (an older supervisor): nothing is watched, no thread.
        ApkWatch.start(null,() -> true,s -> { throw new AssertionError("watched nothing"); });
        ApkWatch.start("",() -> true,s -> { throw new AssertionError("watched nothing"); });
    }
}
