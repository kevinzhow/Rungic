// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.app.KeyguardManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.hardware.display.DisplayManager;
import android.media.AudioManager;
import android.os.PowerManager;
import android.os.SystemClock;
import android.view.Display;
import com.rungic.services.Endpoint;
import com.rungic.services.ServiceMode;
import org.json.JSONObject;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;

/** Android's own screen for a paired computer (docs/124): scrcpy's server (packages/scrcpy-server, an
 * extra dex of this APK) captures display 0 with the hardware encoder and injects the computer's
 * input. The device backend (root, or itself shell without root: docs/126) starts it as Android
 * shell, the identity it is made for, out of the APK's cgroup, with fixed arguments: a profile,
 * never a command line. It serves one viewer (video and control connection on the abstract socket
 * SOCKET, only from root and uid 1000, the Linux side, and without root also shell, the device backend's
 * forward: ServiceMode.viewers)
 * and exits when that viewer goes; its cleanup process restores the screen power. */
public final class AndroidScreen {
    static final int SCID=0x72756e67;                       // "rung"
    public static final String SOCKET=String.format("scrcpy_%08x",SCID);
    private static final String SERVER="com.genymobile.scrcpy.Server";
    private static final long START_WAIT_MS=5000;
    private static final long KEEP_PERIOD_MS=1000;       // display 0 checked this often while a server runs
    private static final long POWER_GAP_MS=10_000;       // the power key at most this often (never a toggle loop)
    private static final long DISPLAY_ON_WAIT_MS=1500;
    private static final String PROXIMITY_DUMP="/system/bin/dumpsys display | /system/bin/grep -E "
            +"'DisplayPowerProximityStateController:|mDisplayId=|mScreenOffBecauseOfProximity='";
    private final Context context;
    private final AndroidNetworkBridge root;
    private final String apk;
    private final File stateDir;
    private final Consumer<String> log;
    private final Object displayLock=new Object();
    private long powerKeyAt=Long.MIN_VALUE/2;
    private String lastNote="";                           // the last display-0 line written (no repeats)
    private int running;                                  // servers started here that have not ended
    private PowerManager.WakeLock keepOn;
    private Thread keeper;

    AndroidScreen(Context context,AndroidNetworkBridge root,String apk) {
        this(context,root,apk,new File("."));
    }

    AndroidScreen(Context context,AndroidNetworkBridge root,String apk,File stateDir) {
        this.context=context;
        this.root=root;
        this.apk=apk;
        this.stateDir=stateDir;
        this.log=ApkWatch.lifecycleLog(new File(stateDir,"lifecycle.log").getPath());
    }

    /** Profiles: lan (local network: 864x1920, 90 fps, 90 Hz display lock, 8 Mb/s),
     * mesh (SwiftWire: 720x1600, 30 fps, 4 Mb/s). Both set operating-rate=240 (keeps the
     * Qualcomm encoder off its 30 fps DVFS OPP) and color-standard=4 (BT.601 VUI so Apple
     * VideoToolbox stays on native NV12). */
    static String arguments(String profile,String version) {
        String size,fps,rate,mirrorRate;
        switch(profile) {
            case "lan": size="1920";fps="90";rate="8000000";mirrorRate=" mirror_refresh_rate=90";break;
            case "mesh": size="1600";fps="30";rate="4000000";mirrorRate="";break;
            default: throw new IllegalArgumentException("Unknown screen profile");
        }
        if(!version.matches("[0-9.]+"))throw new IllegalStateException("Bad screen server version");
        return version+" scid="+String.format("%08x",SCID)+" log_level=info tunnel_forward=true peer_uids="+ServiceMode.viewers(Endpoint.loopback())
                +" audio=false control=true video_codec=h264 max_size="+size+" max_fps="+fps+" video_bit_rate="+rate
                +" video_codec_options=operating-rate:int=240,color-standard:int=4"+mirrorRate
                +" send_dummy_byte=true send_device_meta=false cleanup=true power_on=true stay_awake=false";
    }

    /** A server listening for the next viewer: the one already waiting, else a new one (an older one
     * still serving a viewer is stopped first: one viewer at a time). */
    synchronized JSONObject start(JSONObject request) throws Exception {
        String profile=request.optString("profile","lan");
        String args=arguments(profile,serverVersion());
        // Display 0 on before the viewer comes: scrcpy's own power_on only looks at whether the phone
        // is awake, and Android can keep display 0 off while it is (DisplayPower).
        try { ensureDisplay("start"); } catch(Exception ignored) {}
        if(listening())return new JSONObject().put("ok",true).put("started",false).put("socket",SOCKET);
        stopServers();
        if("lan".equals(profile)) {
            MirrorRefreshRestore.recordBeforeLock(stateDir,systemSettings());
        } else {
            restoreRefreshRateQuietly();
        }
        String command="CLASSPATH='"+apk.replace("'","")+"' exec app_process / "+SERVER+" "+args;
        ProcessBuilder builder=android.os.Process.myUid()==ServiceMode.SHELL_UID
                ?new ProcessBuilder("/system/bin/sh","-c",command):new ProcessBuilder(RootShell.su(),"2000","-c",command);
        builder.environment().remove("LD_PRELOAD");builder.environment().remove("LD_LIBRARY_PATH");
        // cwd: the device backend's state directory. The server logs device and encoder facts and errors,
        // never what the screen shows; one log per start.
        builder.redirectErrorStream(true).redirectOutput(new File(stateDir,"screen.log")).redirectInput(new File("/dev/null"));
        final Process process;
        try {
            process=builder.start();
        } catch(Exception e) {
            restoreRefreshRateQuietly();
            throw e;
        }
        serving(1);
        Thread reaper=new Thread(() -> {
            try { process.waitFor(); } catch(InterruptedException ignored) {}
            serving(-1);
            onServerExit();
        },"screen-server");
        reaper.setDaemon(true);reaper.start();
        long deadline=SystemClock.uptimeMillis()+START_WAIT_MS;
        while(!listening()) {
            if(!process.isAlive() || SystemClock.uptimeMillis()>deadline) {
                stopServers();
                restoreRefreshRateQuietly();
                throw new IllegalStateException("Screen server did not start");
            }
            Thread.sleep(50);
        }
        return new JSONObject().put("ok",true).put("started",true).put("socket",SOCKET);
    }

    synchronized JSONObject stop() throws Exception {
        int stopped=stopServers();
        if(servers().isEmpty())restoreRefreshRateQuietly();
        return new JSONObject().put("ok",true).put("stopped",stopped);
    }

    synchronized void recoverOnStartup() {
        if(servers().isEmpty())restoreRefreshRateQuietly();
    }

    private synchronized void onServerExit() {
        if(servers().isEmpty())restoreRefreshRateQuietly();
    }

    private void restoreRefreshRateQuietly() {
        try {
            MirrorRefreshRestore.restoreIfPending(stateDir,systemSettings());
        } catch(Exception ignored) {}
    }

    private MirrorRefreshRestore.SystemSettings systemSettings() {
        return new MirrorRefreshRestore.SystemSettings() {
            @Override public String get(String key) throws Exception {
                return root.rootShell("/system/bin/settings get system "+key,3000);
            }
            @Override public void put(String key,String value) throws Exception {
                root.rootShell("/system/bin/settings put system "+key+" "+value,3000);
            }
            @Override public void delete(String key) throws Exception {
                root.rootShell("/system/bin/settings delete system "+key,3000);
            }
        };
    }

    /** interactive: the phone is awake; displayOn: display 0 itself is on (it can be off while the
     * phone is awake, DisplayPower), absent when it cannot be read. */
    JSONObject state() throws Exception {
        PowerManager power=context.getSystemService(PowerManager.class);
        KeyguardManager keyguard=context.getSystemService(KeyguardManager.class);
        Integer display=displayState();
        return new JSONObject().putOpt("interactive",power.isInteractive()).putOpt("locked",keyguard.isKeyguardLocked())
                .putOpt("secure",keyguard.isDeviceSecure()).putOpt("serving",servers().size()>0)
                .putOpt("displayOn",display==null?null:DisplayPower.on(display));
    }

    /** Wake the screen; a lock screen that asks for nothing goes, one with a PIN shows its entry (for
     * keyguard-key). No input event, nothing is tapped; the app in front stays in front. Display 0 off
     * while the phone is awake because of the proximity sensor gets the power key (DisplayPower). */
    JSONObject wake() throws Exception {
        KeyguardManager keyguard=context.getSystemService(KeyguardManager.class);
        DisplayPower.Action action=ensureDisplay("wake");
        boolean woke=action==DisplayPower.Action.WAKE_UP || action==DisplayPower.Action.POWER_KEY;
        if(keyguard.isKeyguardLocked())root.rootShell("/system/bin/cmd window dismiss-keyguard",5000);
        return state().put("woke",woke);
    }

    /** A call (or VoIP) holds the audio mode: the phone may be at someone's ear. */
    private boolean inCall() {
        try {
            int mode=context.getSystemService(AudioManager.class).getMode();
            return mode==AudioManager.MODE_IN_CALL || mode==AudioManager.MODE_IN_COMMUNICATION || mode==AudioManager.MODE_CALL_SCREENING;
        } catch(RuntimeException e) {
            return true;                                      // cannot tell: as if in a call (no key)
        }
    }

    /** display 0's state (android.view.Display.STATE_*), null when it cannot be read. */
    private Integer displayState() {
        try {
            Display display=context.getSystemService(DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY);
            return display==null?null:display.getState();
        } catch(RuntimeException e) {
            return null;
        }
    }

    /** Display 0 on: a phone asleep is woken; one awake with display 0 off because of the proximity
     * sensor gets the power key, at most once per POWER_GAP_MS; any other display that is off is left
     * alone (the key would put an awake phone to sleep). Each action is one lifecycle.log line, with
     * whether display 0 came on; an unchanged finding is not written again. While viewing, a phone
     * that went to sleep is left asleep (its power key was pressed, or the gateway's screens.state ends
     * the view): only display 0 off on an awake phone is put right. -> what was done. */
    DisplayPower.Action ensureDisplay(String why) throws Exception {
        synchronized(displayLock) {
            PowerManager power=context.getSystemService(PowerManager.class);
            boolean interactive=power.isInteractive();
            if(!interactive && why.equals("viewing"))return DisplayPower.Action.NONE;
            Integer state=displayState();
            boolean on=state==null || DisplayPower.on(state);          // unreadable: nothing to fix here
            boolean proximity=interactive && !on && DisplayPower.offForProximity(root.rootShell(PROXIMITY_DUMP,5000),Display.DEFAULT_DISPLAY);
            DisplayPower.Action action=DisplayPower.action(interactive,on,proximity,proximity && inCall());
            switch(action) {
                case NONE:
                    lastNote="";
                    return action;
                case WAKE_UP:
                    root.rootShell("/system/bin/cmd power wakeup",5000);
                    break;
                case POWER_KEY:
                    long now=SystemClock.uptimeMillis();
                    if(now-powerKeyAt<POWER_GAP_MS) {
                        return DisplayPower.Action.UNKNOWN;
                    }
                    powerKeyAt=now;
                    root.rootShell("/system/bin/input keyevent 26",5000);
                    break;
                case UNKNOWN:
                    break;
            }
            long deadline=SystemClock.uptimeMillis()+DISPLAY_ON_WAIT_MS;
            Integer after=displayState();
            while(action!=DisplayPower.Action.UNKNOWN && (after!=null && !DisplayPower.on(after)) && SystemClock.uptimeMillis()<deadline) {
                SystemClock.sleep(100);
                after=displayState();
            }
            String note="interactive="+interactive+" state="+state+" proximity="+proximity+" action="+action+" after="+after;
            if(action!=DisplayPower.Action.UNKNOWN || !note.equals(lastNote)) {
                log.accept("display0 "+why+" "+note);
                HostEvents.bump(HostEvents.DISPLAY);
            }
            lastNote=note;
            return action;
        }
    }

    /** While one of our servers runs: display 0 kept on (a dim-screen wake lock: no time-out while
     * someone watches; the lock goes with this process) and checked every KEEP_PERIOD_MS. */
    @SuppressWarnings("deprecation")
    private synchronized void serving(int delta) {
        running=Math.max(0,running+delta);
        if(running>0 && keeper==null) {
            try {
                keepOn=context.getSystemService(PowerManager.class).newWakeLock(PowerManager.SCREEN_DIM_WAKE_LOCK,"rungic:screen-viewer");
                keepOn.setReferenceCounted(false);
                keepOn.acquire();
            } catch(RuntimeException e) {
                keepOn=null;
                log.accept("display0 wake-lock failed "+e.getClass().getSimpleName());
            }
            Thread thread=new Thread(() -> {
                while(!Thread.currentThread().isInterrupted()) {
                    try { Thread.sleep(KEEP_PERIOD_MS); } catch(InterruptedException e) { return; }
                    try { ensureDisplay("viewing"); } catch(Exception ignored) {}
                }
            },"screen-keeper");
            thread.setDaemon(true);
            keeper=thread;
            thread.start();
        } else if(running==0 && keeper!=null) {
            keeper.interrupt();
            keeper=null;
            if(keepOn!=null && keepOn.isHeld())keepOn.release();
            keepOn=null;
        }
    }

    /** Screen on/off and unlock bump the `display` topic (HostEvents): the gateway pushes the state. */
    void watch() {
        IntentFilter filter=new IntentFilter();
        filter.addAction(Intent.ACTION_SCREEN_ON);filter.addAction(Intent.ACTION_SCREEN_OFF);
        filter.addAction(Intent.ACTION_USER_PRESENT);
        context.getApplicationContext().registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c,Intent intent) { HostEvents.bump(HostEvents.DISPLAY); }
        },filter,Context.RECEIVER_NOT_EXPORTED);
        // The lock screen may lock some seconds after the screen went off, without a broadcast.
        if(android.os.Build.VERSION.SDK_INT>=33)try {
            context.getSystemService(KeyguardManager.class).addKeyguardLockedStateListener(
                    context.getMainExecutor(),locked -> HostEvents.bump(HostEvents.DISPLAY));
        } catch(RuntimeException ignored) {}            // not permitted on this build: broadcasts only
    }

    /** The server's version as packaged (its BuildConfig, in this APK): the first argument it checks. */
    private static String serverVersion() throws Exception {
        return (String)Class.forName("com.genymobile.scrcpy.BuildConfig").getField("VERSION_NAME").get(null);
    }

    /** Whether SOCKET is listening in this network namespace (/proc/net/unix: flag __SO_ACCEPTCON). */
    static boolean listening() throws IOException {
        for(String line:Files.readAllLines(new File("/proc/net/unix").toPath(),StandardCharsets.UTF_8)) {
            String[] f=line.trim().split("\\s+");
            if(f.length>=8 && f[7].equals("@"+SOCKET) && f[3].equals("00010000"))return true;
        }
        return false;
    }

    /** Our servers: shell's app_process running SERVER with our scid. Their cleanup processes stay and
     * restore the screen power when a server ends. */
    static List<Integer> servers() {
        List<Integer> found=new ArrayList<>();
        File[] all=new File("/proc").listFiles();
        if(all==null)return found;
        String mark="scid="+String.format("%08x",SCID);
        for(File dir:all) {
            if(!dir.getName().matches("[0-9]+"))continue;
            try {
                String cmdline=new String(Files.readAllBytes(new File(dir,"cmdline").toPath()),StandardCharsets.UTF_8);
                String[] argv=cmdline.split("\u0000");
                if(argv.length>3 && argv[0].equals("app_process") && argv[2].equals(SERVER)
                        && java.util.Arrays.asList(argv).contains(mark))found.add(Integer.parseInt(dir.getName()));
            } catch(IOException|RuntimeException ignored) {}
        }
        return found;
    }

    private static int stopServers() throws IOException {
        List<Integer> pids=servers();
        for(int pid:pids)android.os.Process.sendSignal(pid,15);
        long deadline=SystemClock.uptimeMillis()+2000;
        while(!servers().isEmpty() && SystemClock.uptimeMillis()<deadline)SystemClock.sleep(50);
        for(int pid:servers())android.os.Process.sendSignal(pid,9);
        return pids.size();
    }
}
