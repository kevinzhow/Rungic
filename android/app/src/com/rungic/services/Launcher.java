// SPDX-License-Identifier: MIT
package com.rungic.services;

import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileWriter;
import java.io.IOException;
import java.io.InputStream;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardOpenOption;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.TimeZone;

/** The 本机服务 on a phone without root, as Android shell, from one command (docs/126 §4). Whoever has
 * shell runs it: the computer over USB (有线授权) or Rungic 助手 over its own wireless debugging
 * (无线授权). root 授权 keeps the Magisk supervisors (system/android-*).
 *
 *   CLASSPATH=&lt;apk&gt; app_process / com.rungic.services.Launcher start wired|wireless STARTER
 *                                                                 | status | stop | token
 *
 * start   a supervisor (`run`, in its own session, stdio on files: it outlives the adb connection and
 *         does not hold it open) unless one runs from this APK already; returns once the supervisor
 *         holds its lock (START_WAIT_MS), without waiting for the services. Then hands the token to
 *         Rungic 助手 (HELPER, at most HAND_OVER_WAIT_MS; the outcome goes to the log only) and prints
 *         status. STARTER names the starter (STARTER_ID), status shows it with the 授权方式 until the
 *         supervisor ends.
 * status  one JSON line: the supervisor (who started it and since when), each service's endpoint and
 *         its answer to its own status request.
 * stop    the services end and are not started again (their state directories and the token stay).
 * token   the token the gateway proves itself with (Token), for the starter to hand to the gateway.
 * run     the supervisor: each service its own app_process, started again when it ends (Restarts).
 *
 * On a rooted phone whose Magisk supervisors run the services (root 授权, rootServices()) start refuses:
 * one set of services per phone.
 *
 * Exit codes (code()): 0 ok (start: the supervisor runs; status: every service answers; stop: none is
 * left), 1 not so, 2 usage, 3 not Android shell or HOME unusable, 4 status or token before any start,
 * 5 start on a phone where root 授权's services run.
 * The log has lifecycle lines only. */
public final class Launcher {
    static final String HOME="/data/local/tmp/rungic";
    static final File TOKEN=new File(HOME,"token"), SUPERVISOR=new File(HOME,"supervisor.json");
    static final String GRANTS="wired|wireless", STARTER_ID="[A-Za-z0-9._:@-]{1,64}";
    static final long START_WAIT_MS=5_000, STOP_WAIT_MS=8_000, HAND_OVER_WAIT_MS=3_000;
    /** Rungic 助手's provider, the method that takes the token and the Bundle key it is under (docs/126 §10). */
    static final String HELPER="com.rungic.helper.grant", HELPER_SET_TOKEN="set_services_token", HELPER_TOKEN_KEY="token";
    private static final long LOG_MAX=262_144;

    /** A service: its directory under HOME (its cwd: pid, its own state, service.log), class, socket. */
    static final class Service {
        final String name,className,socket,statusOp;final boolean withApk;
        Service(String name,String className,String socket,String statusOp,boolean withApk) {
            this.name=name;this.className=className;this.socket=socket;this.statusOp=statusOp;this.withApk=withApk;
        }
    }
    static final Service[] SERVICES={
        new Service("calls","com.rungic.telephony.CallDaemon",com.rungic.telephony.CallProtocol.CONTROL,"status",false),
        new Service("device","com.rungic.plasma.DeviceDaemon",com.rungic.plasma.DeviceDaemon.SOCKET,"device-status",true),
        new Service("clipboard","com.rungic.clipboard.ClipboardDaemon",com.rungic.clipboard.ClipboardDaemon.SOCKET,"status",false),
    };

    public static void main(String[] args) {
        int code;
        try { code=command(args); }
        catch(Throwable e) { System.err.println("rungic services: "+e.getClass().getSimpleName()+": "+e.getMessage());code=1; }
        System.exit(code);
    }

    static int command(String[] args) throws Exception {
        boolean usage=args.length==0 || (args[0].matches("start|run")
                ?args.length!=3 || !args[1].matches(GRANTS) || !args[2].matches(STARTER_ID)
                :args.length!=1 || !args[0].matches("status|stop|token"));
        if(usage) {
            System.err.println("usage: CLASSPATH=<apk> app_process / "+Launcher.class.getName()
                    +" start wired|wireless STARTER | status | stop | token");
            return 2;
        }
        if(android.os.Process.myUid()!=ServiceMode.SHELL_UID) {
            System.err.println("run as Android shell (adb shell), not uid "+android.os.Process.myUid());
            return 3;
        }
        if(args[0].equals("start")) {                                // before anything is written
            List<String> root=rootServices();
            if(!root.isEmpty()) {
                System.err.println("root 授权's 本机服务 already run on this phone ("+String.join(", ",root)
                        +"): not starting a second set; they serve the gateway as they are");
                return 5;
            }
        }
        File home=new File(HOME);
        if(!home.isDirectory() && !home.mkdirs()) {
            System.err.println("cannot create "+HOME);
            return 3;
        }
        android.system.Os.chmod(HOME,0700);                          // shell's own
        switch(args[0]) {
            case "start": return start(args[1],args[2]);
            case "status": { JSONObject s=status();System.out.println(s);return code("status",s); }
            case "stop": return stop();
            case "token": return token();
            default: return supervise(args[1],args[2]);
        }
    }

    /** The exit code of a command given the status it ends with (stop: after stopping). */
    static int code(String command,JSONObject status) {
        boolean running=status.optBoolean("running"),all=true,any=false;
        JSONObject services=status.optJSONObject("services");
        for(Service s:SERVICES) {
            boolean ok=services!=null && services.optJSONObject(s.name)!=null && services.optJSONObject(s.name).optBoolean("ok");
            all&=ok;any|=ok;
        }
        if(command.equals("stop"))return running || any?1:0;
        if(command.equals("start"))return running?0:1;
        if(!running)return 4;
        return all?0:1;
    }

    /** The services the Magisk supervisors run (system/android-*: `app_process /system/bin <class>`, the
     * command line their own stop matches), as "pid class", from /proc (shell may read it: readproc). */
    static List<String> rootServices() {
        List<String> found=new ArrayList<>();
        File[] processes=new File("/proc").listFiles((dir,name)->name.matches("[0-9]+"));
        for(File process:processes==null?new File[0]:processes) {
            String[] argv;
            try { argv=new String(Files.readAllBytes(new File(process,"cmdline").toPath()),StandardCharsets.UTF_8).split("\0"); }
            catch(IOException e) { continue; }                     // ended meanwhile, or not readable
            if(rootService(argv))found.add(process.getName()+" "+argv[2]);
        }
        return found;
    }

    /** Whether a command line is one of SERVICES as the Magisk supervisors start it. */
    static boolean rootService(String[] argv) {
        if(argv.length<3 || !argv[0].replaceFirst(".*/","").startsWith("app_process") || !argv[1].equals("/system/bin"))return false;
        for(Service s:SERVICES)if(s.className.equals(argv[2]))return true;
        return false;
    }

    static String apk() {
        String path=System.getProperty("java.class.path","");
        int colon=path.indexOf(':');
        return colon<0?path:path.substring(0,colon);
    }

    // ---- start, status, stop -------------------------------------------------------------------
    private static int start(String grant,String starter) throws Exception {
        String apk=apk();
        if(apk.isEmpty() || !new File(apk).isFile()) {
            System.err.println("CLASSPATH must name the APK");
            return 2;
        }
        String token=new String(Token.ensure(TOKEN),StandardCharsets.US_ASCII);
        Integer running=settled();                        // a supervisor just started by another start
        if(running!=null && !apk.equals(started().optString("apk"))) {
            log("start apk-changed: restarting");
            stopAll();
            running=supervisor();
        }
        File enabled=new File(HOME,"enabled");
        enabled.createNewFile();
        enabled.setLastModified(System.currentTimeMillis());      // a service that gave up starts again
        if(running==null) {
            log("start grant="+grant+" starter="+starter);
            ProcessBuilder builder=new ProcessBuilder("/system/bin/setsid","/system/bin/app_process","/",
                    Launcher.class.getName(),"run",grant,starter);
            builder.environment().put("CLASSPATH",apk);
            builder.environment().put(Endpoint.GRANT,grant);      // the services' transport (Endpoint)
            builder.directory(new File(HOME)).redirectInput(new File("/dev/null"))
                    .redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.appendTo(new File(HOME,"launcher.log")));
            builder.start();   // not waited for: setsid's child is the supervisor, in its own session
            long deadline=System.currentTimeMillis()+START_WAIT_MS;
            while(supervisor()==null && System.currentTimeMillis()<deadline)Thread.sleep(100);
            settled();
        }
        JSONObject status=status().put("started",running==null);
        int code=code("start",status);
        if(code==0)log("helper-token "+Token.handOver(Launcher::toHelper,token,HAND_OVER_WAIT_MS));
        System.out.println(status);
        return code;
    }

    /** Rungic 助手 takes the token in a Bundle over Binder, never on a command line. app_process has no
     * app record for ContentResolver: the provider is acquired as SystemProvider does for the SMS one. */
    private static void toHelper(String token) throws Exception {
        android.os.Looper.prepareMainLooper();             // its own thread (handOver): ActivityThread needs a looper
        android.os.Bundle extras=new android.os.Bundle();
        extras.putString(HELPER_TOKEN_KEY,token);
        try(com.rungic.plasma.SystemProvider helper=new com.rungic.plasma.SystemProvider(com.rungic.plasma.DeviceContext.shell(),HELPER)) {
            helper.call(HELPER_SET_TOKEN,null,extras);
        }
    }

    private static int token() throws IOException {
        if(!TOKEN.isFile()) {
            System.err.println("no token yet: start the services first");
            return 4;
        }
        System.out.println(new String(Token.read(TOKEN),StandardCharsets.US_ASCII));
        return 0;
    }

    /** What the running supervisor wrote when it started: pid, apk, grant, starter, since. */
    static JSONObject started() {
        try { return new JSONObject(read(SUPERVISOR)); }
        catch(Exception e) { return new JSONObject(); }
    }

    static JSONObject status() throws Exception {
        Integer supervisor=supervisor();
        JSONObject started=supervisor==null?new JSONObject():started();
        JSONObject services=new JSONObject(),endpoints=new JSONObject();
        for(Service s:SERVICES)endpoints.put(s.name,Endpoint.HOST+":"+Endpoint.port(s.socket));
        endpoints.put("screen",Endpoint.HOST+":"+Endpoint.port(com.rungic.plasma.AndroidScreen.SOCKET));
        for(Service s:SERVICES) {
            JSONObject entry=new JSONObject();
            try {
                JSONObject reply=request(s.socket,new JSONObject().put("op",s.statusOp),3000);
                entry.put("ok",!reply.has("error"));
                for(String key:new String[]{"uid","pid","mode","protocol"})if(reply.has(key))entry.put(key,reply.get(key));
            } catch(IOException e) {
                entry.put("ok",false).put("error",e.getMessage()==null?e.getClass().getSimpleName():e.getMessage());
            }
            Integer pid=pid(s);
            if(pid!=null && !entry.has("pid"))entry.put("pid",pid);
            services.put(s.name,entry);
        }
        JSONObject status=new JSONObject().put("running",supervisor!=null).putOpt("supervisor",supervisor);
        for(String key:new String[]{"grant","starter","since","apk"})status.putOpt(key,started.opt(key));
        return status.put("services",services).put("endpoints",endpoints).put("log",HOME+"/launcher.log");
    }

    private static int stop() throws Exception {
        stopAll();
        JSONObject status=status();
        System.out.println(status);
        return code("stop",status);
    }

    /** The services end in order: the screen server through the device backend (it restores the
     * screen's settings), the call audio through the call backend (it restores the microphone), then
     * each service by its pid, the supervisor last. */
    private static void stopAll() throws Exception {
        new File(HOME,"enabled").delete();
        log("stop");
        try { request(com.rungic.plasma.DeviceDaemon.SOCKET,new JSONObject().put("op","screen-stop"),5000); } catch(Exception ignored) {}
        try {
            JSONObject calls=request(com.rungic.telephony.CallProtocol.CONTROL,new JSONObject().put("op","status"),3000);
            if(calls.optBoolean("audioActive") && calls.optJSONArray("calls")!=null)
                for(int i=0;i<calls.getJSONArray("calls").length();i++)
                    request(com.rungic.telephony.CallProtocol.CONTROL,new JSONObject().put("op","release-audio")
                            .put("id",calls.getJSONArray("calls").getJSONObject(i).getString("id")),3000);
        } catch(Exception ignored) {}
        List<Integer> left=new ArrayList<>();
        for(Service s:SERVICES) {
            Integer pid=pid(s);
            if(pid!=null) { android.os.Process.sendSignal(pid,15);left.add(pid); }
        }
        long deadline=System.currentTimeMillis()+STOP_WAIT_MS;
        while(System.currentTimeMillis()<deadline && (supervisor()!=null || anyAlive(left)))Thread.sleep(100);
        for(Service s:SERVICES) { Integer pid=pid(s);if(pid!=null)android.os.Process.sendSignal(pid,9); }
        Integer supervisor=supervisor();
        if(supervisor!=null && ours(supervisor,Launcher.class.getName())) {
            android.os.Process.sendSignal(supervisor,15);
            for(int i=0;i<30 && supervisor()!=null;i++)Thread.sleep(100);
        }
    }

    private static boolean anyAlive(List<Integer> pids) {
        for(int pid:pids)if(new File("/proc/"+pid).exists())return true;
        return false;
    }

    /** The supervisor's pid while it holds launcher.lock, else null. */
    static Integer supervisor() throws IOException {
        try(FileChannel channel=FileChannel.open(new File(HOME,"launcher.lock").toPath(),StandardOpenOption.CREATE,StandardOpenOption.WRITE)) {
            FileLock lock=channel.tryLock();
            if(lock!=null) { lock.release();return null; }
        }
        int pid=started().optInt("pid",-1);                  // -1: it has not written supervisor.json yet
        return Integer.valueOf(pid);
    }

    /** supervisor(), once a supervisor holding the lock has written who it is (up to START_WAIT_MS;
     * one that never does, from an older launcher, stays -1). */
    static Integer settled() throws Exception {
        long deadline=System.currentTimeMillis()+START_WAIT_MS;
        Integer pid=supervisor();
        while(pid!=null && pid<0 && System.currentTimeMillis()<deadline) { Thread.sleep(100);pid=supervisor(); }
        return pid;
    }

    /** A service's pid from its pid file while that process still runs its class. */
    static Integer pid(Service s) {
        String pid=read(new File(new File(HOME,s.name),"pid"));
        if(pid==null || !pid.matches("[0-9]+"))return null;
        int value=Integer.parseInt(pid);
        return ours(value,s.className)?value:null;
    }

    /** Whether pid is an app_process running className (its command line, not a reused pid). */
    static boolean ours(int pid,String className) {
        try {
            String[] argv=new String(Files.readAllBytes(new File("/proc/"+pid+"/cmdline").toPath()),StandardCharsets.UTF_8).split("\u0000");
            return argv.length>=3 && (argv[0].equals("app_process") || argv[0].endsWith("/app_process")) && argv[2].equals(className);
        } catch(IOException e) {
            return false;
        }
    }

    /** One request line to a service, its reply line. */
    static JSONObject request(String socket,JSONObject request,int timeoutMs) throws Exception {
        try(Endpoint.Client client=Endpoint.connect(socket,timeoutMs)) {
            client.getOutputStream().write((request.toString()+"\n").getBytes(StandardCharsets.UTF_8));
            InputStream in=client.getInputStream();
            ByteArrayOutputStream line=new ByteArrayOutputStream();
            for(int b;(b=in.read())!=-1 && b!='\n';) { if(line.size()>=65536)throw new IOException("reply too long");line.write(b); }
            if(line.size()==0)throw new IOException("no reply");
            return new JSONObject(line.toString("UTF-8"));
        }
    }

    // ---- run: the supervisor --------------------------------------------------------------------
    private static int supervise(String grant,String starter) throws Exception {
        try(FileChannel channel=FileChannel.open(new File(HOME,"launcher.lock").toPath(),StandardOpenOption.CREATE,StandardOpenOption.WRITE)) {
            FileLock lock=channel.tryLock();
            if(lock==null)return 0;                          // another supervisor runs
            rotate(new File(HOME,"launcher.log"));
            String apk=apk();
            write(SUPERVISOR,new JSONObject().put("pid",android.os.Process.myPid()).put("apk",apk)
                    .put("grant",grant).put("starter",starter).put("since",utc(System.currentTimeMillis())).toString());
            log("supervisor-start pid="+android.os.Process.myPid()+" grant="+grant+" starter="+starter);
            List<Thread> threads=new ArrayList<>();
            for(Service s:SERVICES) {
                Thread thread=new Thread(() -> keep(s,apk),"keep-"+s.name);
                thread.start();threads.add(thread);
            }
            for(Thread thread:threads)thread.join();
            log("supervisor-stopped");
            SUPERVISOR.delete();
            lock.release();
        }
        return 0;
    }

    /** One service for as long as `enabled` is there and the APK is. */
    private static void keep(Service s,String apk) {
        File dir=new File(HOME,s.name);
        dir.mkdirs();
        Restarts restarts=new Restarts();
        try {
            while(enabled()) {
                if(!new File(apk).isFile()) { log(s.name+" apk-gone: not started again");return; }
                Integer earlier=pid(s);
                if(earlier!=null) {                          // left by an earlier supervisor: wait for it
                    log(s.name+" running pid="+earlier);
                    while(enabled() && new File("/proc/"+earlier).exists())Thread.sleep(1000);
                    continue;
                }
                List<String> argv=new ArrayList<>();
                argv.add("/system/bin/app_process");argv.add("/");argv.add(s.className);
                argv.add("-1");                              // no app client (ServiceMode.client)
                if(s.withApk)argv.add(apk);
                File out=new File(dir,"service.log");
                rotate(out);
                ProcessBuilder builder=new ProcessBuilder(argv).directory(dir).redirectInput(new File("/dev/null"))
                        .redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.appendTo(out));
                builder.environment().put("CLASSPATH",apk);
                long started=System.currentTimeMillis();
                Process process=builder.start();
                log(s.name+" start");
                int code=process.waitFor();
                long ran=System.currentTimeMillis()-started;
                log(s.name+" exit code="+code+" seconds="+ran/1000);
                if(!enabled())return;
                long delay=restarts.next(ran);
                if(delay<0) {
                    log(s.name+" restart-limit: not started again until the next start");
                    long kicked=new File(HOME,"enabled").lastModified();
                    while(enabled() && new File(HOME,"enabled").lastModified()==kicked)Thread.sleep(1000);
                    restarts=new Restarts();
                    continue;
                }
                for(long waited=0;waited<delay && enabled();waited+=250)Thread.sleep(250);
            }
        } catch(Exception e) {
            log(s.name+" supervisor-error "+e.getClass().getSimpleName());
        }
    }

    private static boolean enabled() { return new File(HOME,"enabled").exists(); }

    // ---- files ----------------------------------------------------------------------------------
    static synchronized void log(String line) {
        try(FileWriter out=new FileWriter(new File(HOME,"launcher.log"),true)) { out.write(utc(System.currentTimeMillis())+" "+line+"\n"); }
        catch(IOException ignored) {}
    }

    static String utc(long millis) {
        SimpleDateFormat utc=new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'",Locale.ROOT);
        utc.setTimeZone(TimeZone.getTimeZone("UTC"));
        return utc.format(new Date(millis));
    }

    private static void rotate(File file) {
        if(file.length()>LOG_MAX)file.renameTo(new File(file.getParentFile(),file.getName().replace(".log",".previous.log")));
    }

    private static String read(File file) {
        try { return new String(Files.readAllBytes(file.toPath()),StandardCharsets.UTF_8).trim(); }
        catch(IOException e) { return null; }
    }

    private static void write(File file,String text) throws IOException {
        Files.write(file.toPath(),(text+"\n").getBytes(StandardCharsets.UTF_8));
    }
}
