// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.app.KeyguardManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.PowerManager;
import android.os.SystemClock;
import org.json.JSONObject;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;

/** Android's own screen for a paired computer (docs/124): scrcpy's server (packages/scrcpy-server, an
 * extra dex of this APK) captures display 0 with the hardware encoder and injects the computer's
 * input. The device backend (root) starts it as Android shell, the identity it is made for, out of
 * the APK's cgroup, with fixed arguments: a profile, never a command line. It serves one viewer
 * (video and control connection on the abstract socket SOCKET, only from root and uid 1000, the
 * Linux side) and exits when that viewer goes; its cleanup process restores the screen power. */
final class AndroidScreen {
    static final int SCID=0x72756e67;                       // "rung"
    static final String SOCKET=String.format("scrcpy_%08x",SCID);
    private static final String SERVER="com.genymobile.scrcpy.Server";
    private static final long START_WAIT_MS=5000;
    private final Context context;
    private final AndroidNetworkBridge root;
    private final String apk;
    private final File stateDir;

    AndroidScreen(Context context,AndroidNetworkBridge root,String apk) {
        this(context,root,apk,new File("."));
    }

    AndroidScreen(Context context,AndroidNetworkBridge root,String apk,File stateDir) {
        this.context=context;
        this.root=root;
        this.apk=apk;
        this.stateDir=stateDir;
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
        return version+" scid="+String.format("%08x",SCID)+" log_level=info tunnel_forward=true peer_uids=0:1000"
                +" audio=false control=true video_codec=h264 max_size="+size+" max_fps="+fps+" video_bit_rate="+rate
                +" video_codec_options=operating-rate:int=240,color-standard:int=4"+mirrorRate
                +" send_dummy_byte=true send_device_meta=false cleanup=true power_on=true stay_awake=false";
    }

    /** A server listening for the next viewer: the one already waiting, else a new one (an older one
     * still serving a viewer is stopped first: one viewer at a time). */
    synchronized JSONObject start(JSONObject request) throws Exception {
        String profile=request.optString("profile","lan");
        String args=arguments(profile,serverVersion());
        if(listening())return new JSONObject().put("ok",true).put("started",false).put("socket",SOCKET);
        stopServers();
        if("lan".equals(profile)) {
            MirrorRefreshRestore.recordBeforeLock(stateDir,systemSettings());
        } else {
            restoreRefreshRateQuietly();
        }
        String command="CLASSPATH='"+apk.replace("'","")+"' exec app_process / "+SERVER+" "+args;
        ProcessBuilder builder=new ProcessBuilder(RootShell.su(),"2000","-c",command);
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
        Thread reaper=new Thread(() -> {
            try { process.waitFor(); } catch(InterruptedException ignored) {}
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

    JSONObject state() throws Exception {
        PowerManager power=context.getSystemService(PowerManager.class);
        KeyguardManager keyguard=context.getSystemService(KeyguardManager.class);
        return new JSONObject().putOpt("interactive",power.isInteractive()).putOpt("locked",keyguard.isKeyguardLocked())
                .putOpt("secure",keyguard.isDeviceSecure()).putOpt("serving",servers().size()>0);
    }

    /** Wake the screen; a lock screen that asks for nothing goes, one with a PIN shows its entry (for
     * keyguard-key). No input event, nothing is tapped; the app in front stays in front. */
    JSONObject wake() throws Exception {
        PowerManager power=context.getSystemService(PowerManager.class);
        KeyguardManager keyguard=context.getSystemService(KeyguardManager.class);
        boolean woke=!power.isInteractive();
        if(woke)root.rootShell("/system/bin/cmd power wakeup",5000);
        if(keyguard.isKeyguardLocked())root.rootShell("/system/bin/cmd window dismiss-keyguard",5000);
        return state().put("woke",woke);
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
