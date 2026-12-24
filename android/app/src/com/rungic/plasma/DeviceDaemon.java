// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.app.KeyguardManager;
import android.content.Context;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import com.rungic.services.Endpoint;
import com.rungic.services.ServiceMode;
import org.json.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.*;

/** Android hardware backend, supervised by the root controller, not an application component.
 * The desktop APK is only a compatibility client. No UI objects or automatic SMS replay.
 * Without root it runs as Android shell (docs/126): the same requests, but none for the Linux
 * desktop and its container (ROOT_ONLY), and `status` (DeviceStatus) for want of the platform bridge. */
public final class DeviceDaemon {
    public static final String SOCKET="com.rungic.device.v1";
    /** The Linux desktop's: there is none without root. */
    static final java.util.Set<String> ROOT_ONLY=new java.util.HashSet<>(java.util.Arrays.asList(
            "desktop-boost","desktop-show","container-memory"));
    private final ServiceMode mode;
    private final int appUid;
    private final Context context;
    private final AndroidNetworkBridge network;
    private final AndroidBluetoothBridge bluetooth;
    private final AndroidTelephonyBridge telephony;
    private final AndroidSmsBridge sms;
    private final AndroidScreen screen;
    private final SharedFiles files=new SharedFiles();
    private final ThreadPoolExecutor clients=pool(8), watches=pool(4);
    private static ThreadPoolExecutor pool(int size) {
        return new ThreadPoolExecutor(0,size,30,TimeUnit.SECONDS,new SynchronousQueue<Runnable>(),
                new ThreadPoolExecutor.AbortPolicy());
    }
    private DeviceDaemon(Context context,ServiceMode mode,int appUid,String apkPath) {
        this.mode=mode;
        this.appUid=appUid;
        this.context=context;
        network=new AndroidNetworkBridge(context,apkPath);
        bluetooth=new AndroidBluetoothBridge(context,network);
        telephony=new AndroidTelephonyBridge(context,network);
        sms=new AndroidSmsBridge(context,network);
        screen=new AndroidScreen(context,network,apkPath);
    }
    private JSONObject handle(JSONObject request) throws Exception {
        String op=request.optString("op");
        if(mode==ServiceMode.SHELL) {
            if(ROOT_ONLY.contains(op))throw new IllegalStateException("Needs root: "+op);
            if(op.equals("status"))return DeviceStatus.put(context,new JSONObject());   // the platform bridge's
        }
        switch(op) {
            case "network-get": return network.snapshot();
            case "wifi": return network.wifi(request);
            case "network-wifi": return network.setEnabled(request.getBoolean("enabled"));
            case "bluetooth": return bluetooth.handle(request);
            case "telephony": return telephony.handle(request);
            case "sms": return sms.handle(request);
            case "container-memory": return network.containerMemory(request);
            case "screen-timeout": return network.screenTimeout(request);
            case "desktop-boost":
                network.rootShell("/data/adb/rungic-plasma/rungic-plasma boost "+(request.getBoolean("enabled")?"on":"off"),10000);
                return new JSONObject().put("ok",true);
            case "desktop-show": return desktopShow();
            case "keyguard-key": return keyguardKey(request.getString("key"));
            // Android's own screen for a paired computer (docs/124).
            case "screen-start": return screen.start(request);
            case "screen-stop": return screen.stop();
            case "display-state": return screen.state();
            case "display-wake": return screen.wake();
            // A paired computer's files in shared storage (docs/124 §7.4); files-read/-write stream (answer).
            case "files-list": return files.list(request);
            case "device-status":
                return new JSONObject().put("protocol",1).put("uid",android.os.Process.myUid())
                        .put("pid",android.os.Process.myPid()).put("epoch",HostEvents.EPOCH)
                        .put("independent",true).putOpt("mode",mode.reported());
            case "watch":
                JSONArray topics=request.getJSONArray("topics");
                if(topics.length()<1 || topics.length()>4)throw new IllegalArgumentException("Invalid device topics");
                for(int i=0;i<topics.length();i++)if(!DeviceOperations.topic(topics.getString(i)))
                    throw new IllegalArgumentException("UI topic belongs to the presentation bridge");
                return HostEvents.await(request,Math.max(1,Math.min(60000,request.optLong("timeout",30000))));
            default: throw new IllegalArgumentException("Unsupported device operation");
        }
    }
    /** A paired computer opens the phone's desktop (Rungic Link, docs/123 §5.4). It has a picture only
     * while MainActivity is in front: KWin draws into that window, and Android stops its frames behind
     * another app, the lock screen or a dark screen (docs/research/97 §5). So: wake the screen, put away
     * a lock screen that asks for nothing (swipe or none) and bring the activity forward. A lock screen
     * with a PIN, pattern or password stays (secure, locked), showing its entry: the person at the
     * computer may type the PIN there (keyguard-key). A power-manager wake, a keyguard request and an
     * activity start, no input event: nothing on the screen is tapped. */
    private JSONObject desktopShow() throws Exception {
        PowerManager power=context.getSystemService(PowerManager.class);
        KeyguardManager keyguard=context.getSystemService(KeyguardManager.class);
        boolean woke=!power.isInteractive();
        if(woke)network.rootShell("/system/bin/cmd power wakeup",5000);
        boolean secure=keyguard.isDeviceSecure();
        // Insecure: this dismisses it. Secure: it brings up the PIN entry, for keyguard-key.
        if(keyguard.isKeyguardLocked())network.rootShell("/system/bin/cmd window dismiss-keyguard",5000);
        // FLAG_ACTIVITY_NEW_TASK | FLAG_ACTIVITY_REORDER_TO_FRONT: the running desktop, not a new one.
        network.rootShell("/system/bin/am start -n com.rungic.plasma/.MainActivity -f 0x10020000",10000);
        return new JSONObject().put("ok",true).put("woke",woke).put("secure",secure)
                .put("locked",keyguard.isKeyguardLocked());
    }
    /** One key of the lock screen's PIN typed on a paired computer (Rungic Link desktop.unlock): a
     * digit, "backspace" or "enter", injected as a key press only while the lock screen is up, so it
     * cannot type into anything else. The key is never kept or logged. After "enter" waits briefly for
     * the lock screen to go, then brings the desktop forward. */
    private JSONObject keyguardKey(String key) throws Exception {
        KeyguardManager keyguard=context.getSystemService(KeyguardManager.class);
        int code;
        if(key.length()==1 && key.charAt(0)>='0' && key.charAt(0)<='9')code=KeyEvent.KEYCODE_0+(key.charAt(0)-'0');
        else if(key.equals("backspace"))code=KeyEvent.KEYCODE_DEL;
        else if(key.equals("enter"))code=KeyEvent.KEYCODE_ENTER;
        else throw new IllegalArgumentException("Invalid key");
        if(!keyguard.isKeyguardLocked())return new JSONObject().put("locked",false);
        PowerManager power=context.getSystemService(PowerManager.class);
        if(!power.isInteractive()) {         // the entry went away with the screen: bring it back first
            network.rootShell("/system/bin/cmd power wakeup",5000);
            network.rootShell("/system/bin/cmd window dismiss-keyguard",5000);
        }
        long now=SystemClock.uptimeMillis();
        inject(new KeyEvent(now,now,KeyEvent.ACTION_DOWN,code,0,0,KeyCharacterMap.VIRTUAL_KEYBOARD,0,0,InputDevice.SOURCE_KEYBOARD));
        inject(new KeyEvent(now,SystemClock.uptimeMillis(),KeyEvent.ACTION_UP,code,0,0,KeyCharacterMap.VIRTUAL_KEYBOARD,0,0,InputDevice.SOURCE_KEYBOARD));
        boolean locked=keyguard.isKeyguardLocked();
        for(int i=0;code==KeyEvent.KEYCODE_ENTER && locked && i<15;i++) {
            Thread.sleep(100);
            locked=keyguard.isKeyguardLocked();
        }
        if(code==KeyEvent.KEYCODE_ENTER && !locked && mode==ServiceMode.ROOT)
            network.rootShell("/system/bin/am start -n com.rungic.plasma/.MainActivity -f 0x10020000",10000);
        return new JSONObject().put("locked",locked);
    }
    /** InputManagerGlobal (Android 14+) or InputManager: injectInputEvent is hidden; root and shell
     * (INJECT_EVENTS) may inject. */
    private static void inject(KeyEvent event) throws Exception {
        Object manager;
        try {
            Class<?> global=Class.forName("android.hardware.input.InputManagerGlobal");
            manager=global.getMethod("getInstance").invoke(null);
        } catch(ClassNotFoundException e) {
            manager=Class.forName("android.hardware.input.InputManager").getMethod("getInstance").invoke(null);
        }
        java.lang.reflect.Method method=manager.getClass().getMethod("injectInputEvent",InputEvent.class,int.class);
        if(!(Boolean)method.invoke(manager,event,2))throw new IllegalStateException("Key not injected"); // WAIT_FOR_FINISH
    }
    private void write(Endpoint.Client socket,JSONObject reply) throws IOException {
        socket.getOutputStream().write((reply.toString()+"\n").getBytes(StandardCharsets.UTF_8));
    }
    private void answer(Endpoint.Client socket,JSONObject request) {
        try(Endpoint.Client client=socket) {
            String op=request.optString("op");
            if(op.equals("files-read") || op.equals("files-write")) {
                try {
                    if(op.equals("files-read"))files.read(client,request);else files.write(client,request);
                } catch(Exception e) {
                    write(client,new JSONObject().put("error",e.getMessage()==null?e.getClass().getSimpleName():e.getMessage()));
                }
                return;
            }
            JSONObject result;
            try { result=handle(request); }
            catch(Exception e) { result=new JSONObject().put("error",e.getMessage()==null?e.getClass().getSimpleName():e.getMessage()); }
            write(client,result);
        } catch(Exception ignored) {} // Never log message text, Wi-Fi credentials or provider contents.
    }
    private void accept(Endpoint.Client socket) {
        boolean handed=false;
        try {
            socket.setSoTimeout(3000);
            ByteArrayOutputStream data=new ByteArrayOutputStream();int b;
            while((b=socket.getInputStream().read())!=-1 && b!='\n') {
                if(data.size()>=524288)throw new IOException("Request too large");data.write(b);
            }
            if(b!='\n')throw new IOException("Incomplete request");
            JSONObject request=new JSONObject(data.toString("UTF-8"));
            ExecutorService pool=request.optString("op").equals("watch")?watches:clients;
            try { pool.execute(()->answer(socket,request));handed=true; }
            catch(RejectedExecutionException e) { write(socket,new JSONObject().put("error","Device backend busy; request not submitted")); }
        } catch(Exception ignored) {}
        finally { if(!handed)try { socket.close(); } catch(IOException ignored) {} }
    }
    public static void main(String[] args) {
        try {
            ServiceMode mode=ServiceMode.of(android.os.Process.myUid(),Endpoint.loopback());
            if(args.length!=2)throw new IllegalArgumentException();
            int appUid=Integer.parseInt(args[0]);
            if(mode==ServiceMode.ROOT && appUid<10000)throw new IllegalArgumentException();
            Looper.prepareMainLooper();
            // app_process does not run the telephony/Bluetooth Zygote initializers.
            initialize("android.telephony.TelephonyFrameworkInitializer","android.os.TelephonyServiceManager",
                    "getTelephonyServiceManager","setTelephonyServiceManager");
            initialize("android.bluetooth.BluetoothFrameworkInitializer","android.os.BluetoothServiceManager",
                    "getBluetoothServiceManager","setBluetoothServiceManager");
            Context context=mode==ServiceMode.ROOT?DeviceContext.create():DeviceContext.shell();
            DeviceDaemon daemon=new DeviceDaemon(context,mode,appUid,args[1]);
            Endpoint server=Endpoint.listen(SOCKET,appUid);
            Endpoint.forward(AndroidScreen.SOCKET);   // the screen server's viewers (docs/126 §3)
            // Publish ownership only after binding; a second instance cannot replace a live PID.
            try(FileWriter pid=new FileWriter("pid")) { pid.write(Integer.toString(android.os.Process.myPid())); }
            daemon.network.start();
            daemon.screen.recoverOnStartup();
            daemon.screen.watch();
            // A replaced APK: end once no screen server runs and no request is being answered; the
            // supervisor starts this backend again from the new path (ApkWatch). Event watches resume.
            ApkWatch.start(args[1],() -> AndroidScreen.servers().isEmpty() && daemon.clients.getActiveCount()==0,
                    ApkWatch.lifecycleLog("lifecycle.log"));
            new Thread(()->{
                for(;;)try { daemon.accept(server.accept()); }
                catch(IOException e) { System.exit(1); }
            },"device-socket").start();
            Looper.loop();
        } catch(Throwable e) {
            // Without root also a framework refusal's message (which permission, which package), no request data.
            Throwable cause=e instanceof java.lang.reflect.InvocationTargetException?e.getCause():e;
            System.err.println("device backend unavailable: "+(Endpoint.loopback()
                    ?cause.getClass().getSimpleName()+": "+cause.getMessage():e.getClass().getSimpleName()));System.exit(1);
        }
    }
    private static void initialize(String initializer,String manager,String getter,String setter) throws Exception {
        Class<?> init=Class.forName(initializer),type=Class.forName(manager);
        // Bluetooth's getter is hidden on some framework versions.
        java.lang.reflect.Method get=init.getDeclaredMethod(getter);get.setAccessible(true);
        if(get.invoke(null)==null) {
            java.lang.reflect.Method set=init.getDeclaredMethod(setter,type);set.setAccessible(true);
            set.invoke(null,type.getConstructor().newInstance());
        }
    }
}
