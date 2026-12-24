// SPDX-License-Identifier: MIT
package com.rungic.telephony;

import android.content.*;
import android.media.*;
import android.net.*;
import android.os.*;
import android.telecom.*;
import android.telephony.TelephonyManager;
import com.rungic.plasma.DeviceContext;
import com.rungic.services.Endpoint;
import com.rungic.services.ServiceMode;
import org.json.*;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;

/** Privileged, container-lifetime cellular backend. No vendor mixer/Binder transaction numbers.
 * UI and Telecom Call objects live in InCallBridge; only audio and placeCall need this process.
 * A lost PCM client releases both tracks and restores the physical microphone, never redials.
 * As Android shell (no root, docs/126) InCallBridge's part is ShellCalls, in this process. */
public final class CallDaemon {
    private final Context context;
    private final ServiceMode mode;
    private final ShellCalls shell;                      // as Android shell: InCallBridge's part
    private final AudioManager audio;
    private final TelecomManager telecom;
    private final String epoch=UUID.randomUUID().toString();
    private final ExecutorService clients=new ThreadPoolExecutor(0,8,30,TimeUnit.SECONDS,
        new SynchronousQueue<Runnable>(),new ThreadPoolExecutor.AbortPolicy());
    private volatile AudioSession session;
    private final Object tones=new Object();             // one DTMF tone at a time (shell)
    private final ToneGate gate=new ToneGate();          // session speech silent while one plays
    private long pendingAt=-15000;
    private final Set<String> dialTokens=new HashSet<>();
    /** Uplink latency bounds (docs/123 通话延迟): the bounded queue keeps a standing queue of at
     * most UPLINK_TARGET_MS and cuts back to it past UPLINK_LIMIT_MS; AudioTrack's own buffer is
     * asked to be UPLINK_TRACK_MS. */
    static final int UPLINK_TARGET_MS=40,UPLINK_LIMIT_MS=160,UPLINK_TRACK_MS=40,UPLINK_READ_BYTES=1920;
    static final int UPLINK_PERFORMANCE_MODE=AudioTrack.PERFORMANCE_MODE_NONE;
    private CallDaemon(Context c,ServiceMode mode){context=c;this.mode=mode;audio=c.getSystemService(AudioManager.class);telecom=c.getSystemService(TelecomManager.class);
        shell=mode==ServiceMode.SHELL?new ShellCalls(c,telecom,audio):null;
        try(BufferedReader reader=new BufferedReader(new FileReader("dial-tokens"))){
            for(String line;(line=reader.readLine())!=null;)dialTokens.add(line);
        }catch(FileNotFoundException ignored){}catch(IOException e){throw new IllegalStateException("request-cache-unreadable",e);}
    }
    private boolean supported() throws Exception {
        return (Boolean)AudioManager.class.getMethod("isPstnCallAudioInterceptable").invoke(audio);
    }
    private AudioDeviceInfo uplinkDevice() throws IOException {
        AudioDeviceInfo found=null;
        for(AudioDeviceInfo device:audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)){
            if(device.isSink() && device.getType()==AudioDeviceInfo.TYPE_TELEPHONY){
                if(found!=null)throw new IOException("ambiguous-telephony-output");
                found=device;
            }
        }
        if(found==null)throw new IOException("telephony-output-unavailable");
        return found;
    }
    private int phoneState() throws Exception {return (Integer)TelecomManager.class.getMethod("getCallState").invoke(telecom);}
    /** InCallBridge (root), or ShellCalls (shell): the same requests. */
    private JSONObject incallRequest(JSONObject r) throws Exception {return shell!=null?shell.request(r):CallProtocol.request(r);}
    private JSONObject incall() throws Exception {
        try{return incallRequest(new JSONObject().put("op","status"));}
        catch(IOException e){return new JSONObject().put("calls",new JSONArray()).put("available",false);}
    }
    private JSONObject call(String id) throws Exception {
        JSONArray calls=incall().getJSONArray("calls");
        for(int i=0;i<calls.length();i++)if(id.equals(calls.getJSONObject(i).getString("id")))return calls.getJSONObject(i);
        throw new IllegalStateException("stale-call");
    }
    private JSONObject status() throws Exception {
        JSONObject s=incall();JSONArray accounts=new JSONArray();
        List<PhoneAccountHandle> handles=telecom.getCallCapablePhoneAccounts();
        for(int i=0;i<handles.size();i++){
            PhoneAccount account=telecom.getPhoneAccount(handles.get(i));
            accounts.put(new JSONObject().put("id",handles.get(i).getId()).put("label",String.valueOf(account.getLabel())));
        }
        return s.put("protocol",1).put("epoch",epoch).putOpt("mode",mode.reported()).put("phoneState",phoneState()).put("audioMode",audio.getMode())
            .put("audioCapable",supported()).put("accounts",accounts).put("audioActive",session!=null)
            .put("uplinkMode","explicit-telephony")
            .put("audioDiagnostics",audioDiagnostics())
            .put("privateVoiceInstructions",false).put("independentMonitor",false);
    }
    private JSONObject audioDiagnostics() throws Exception {
        AudioSession current=session;
        if(current==null)return new JSONObject();
        JitterBuffer q=current.queue;long now=System.nanoTime(),written=current.received;
        JSONObject d=new JSONObject().put("capturedBytes",current.sent).put("writtenBytes",written)
            .put("writtenPeak",current.peak).put("microphoneMuted",audio.isMicrophoneMute())
            .put("sessionMs",(now-current.started)/1000000)
            // Uplink queues on this phone (docs/123 通话延迟), in bytes of 24 kHz s16le (48 a ms):
            // still in the socket, waiting in the bounded queue, and what that queue dropped.
            .put("readBytes",current.read).put("uplinkQueuedBytes",q.level()).put("uplinkQueuedPeak",q.peak())
            .put("droppedBytes",q.dropped()).put("drops",q.drops());
        try{InputStream in=current.in;if(in!=null)d.put("socketQueuedBytes",in.available());}catch(IOException ignored){}
        // No audio samples are persisted. Write success alone does not prove the remote
        // heard it: expose consumption, negotiated format and actual framework routes.
        try{
            AudioDeviceInfo tx=current.track.getRoutedDevice(),rx=current.record.getRoutedDevice();
            long played=Integer.toUnsignedLong(current.track.getPlaybackHeadPosition());
            d.put("trackRate",current.track.getSampleRate()).put("recordRate",current.record.getSampleRate())
                .put("playedFrames",played)
                .put("underruns",current.track.getUnderrunCount())
                .put("trackQueuedFrames",written/2-played)
                .put("trackBufferFrames",current.track.getBufferSizeInFrames())
                .put("trackCapacityFrames",current.track.getBufferCapacityInFrames())
                .put("trackPerformanceMode",current.track.getPerformanceMode())
                .put("txDeviceType",tx==null?JSONObject.NULL:tx.getType())
                .put("rxDeviceType",rx==null?JSONObject.NULL:rx.getType());
            try{d.put("trackLatencyMs",(Integer)AudioTrack.class.getMethod("getLatency").invoke(current.track));}catch(ReflectiveOperationException ignored){}
            // Written but not yet presented at the telephony sink, from the track's timestamp.
            AudioTimestamp ts=new AudioTimestamp();
            if(current.track.getTimestamp(ts))
                d.put("uplinkPresentLagMs",(written/2-ts.framePosition-(now-ts.nanoTime)*24000/1000000000)/24);
            // How long ago the newest downlink sample read was captured.
            if(current.record.getTimestamp(ts,AudioTimestamp.TIMEBASE_MONOTONIC)==AudioRecord.SUCCESS)
                d.put("downlinkCaptureLagMs",(now-ts.nanoTime)/1000000-(current.sent/2-ts.framePosition)/24);
        }catch(IllegalStateException ignored){d.put("closing",true);}
        return d;
    }
    private synchronized JSONObject dial(JSONObject r) throws Exception {
        String token=r.getString("requestId"),number=r.getString("number");
        if(!token.matches("[A-Za-z0-9_-]{8,80}") || !number.matches("\\+?[0-9]{3,15}"))throw new IllegalArgumentException("invalid-dial-request");
        if(context.getSystemService(TelephonyManager.class).isEmergencyNumber(number))throw new IllegalArgumentException("use-system-emergency-dialer");
        if(dialTokens.contains(token))return new JSONObject().put("accepted",false).put("duplicate",true);
        if(phoneState()!=TelephonyManager.CALL_STATE_IDLE || SystemClock.elapsedRealtime()-pendingAt<15000)
            throw new IllegalStateException("call-already-pending-or-active");
        List<PhoneAccountHandle> accounts=telecom.getCallCapablePhoneAccounts();PhoneAccountHandle selected=null;
        String account=r.optString("account");
        if(!account.isEmpty())for(PhoneAccountHandle a:accounts){if(account.equals(a.getId()))selected=a;}
        if(account.isEmpty()){
            selected=telecom.getDefaultOutgoingPhoneAccount("tel");
            if(selected==null && accounts.size()==1)selected=accounts.get(0);
        }
        if(selected==null)throw new IllegalStateException("select-voice-sim");
        // Remember before invoking Binder: a timeout must not cause a duplicate outbound call.
        if(dialTokens.size()>=4096)throw new IllegalStateException("dial-request-cache-full");
        try(FileOutputStream out=new FileOutputStream("dial-tokens",true)){
            out.write((token+"\n").getBytes(java.nio.charset.StandardCharsets.UTF_8));out.getFD().sync();
        }
        dialTokens.add(token);pendingAt=SystemClock.elapsedRealtime();
        if(shell!=null)shell.dialed(number);
        Bundle extras=new Bundle();extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE,selected);
        telecom.placeCall(Uri.fromParts("tel",number,null),extras);
        return new JSONObject().put("accepted",true).put("requestId",token);
    }
    private JSONObject handle(JSONObject r) throws Exception {
        String op=r.getString("op");
        if(op.equals("status"))return status();
        if(op.equals("dial"))return dial(r);
        if(op.equals("show-linux")){
            call(r.getString("id"));
            if(shell!=null)throw new IllegalStateException("linux-ui-unavailable"); // no Linux desktop without root
            // app_process's system Context cannot attribute an activity launch to
            // this APK. Use the same root shell entry point as the host controller.
            java.lang.Process launch=new ProcessBuilder("/system/bin/am","start","--user","0","-n",
                "com.rungic.plasma/.MainActivity").redirectErrorStream(true).start();
            try(InputStream output=launch.getInputStream()){byte[] b=new byte[1024];while(output.read(b)!=-1){}}
            if(launch.waitFor()!=0)throw new IOException("linux-ui-unavailable");
            return new JSONObject().put("accepted",true);
        }
        if(op.equals("release-audio")){
            if(session!=null && session.id.equals(r.getString("id")))session.close();
            return new JSONObject().put("ok",true);
        }
        if(op.equals("hangup") || op.equals("answer") || op.equals("dtmf")){
            call(r.getString("id"));
            if(op.equals("hangup") && session!=null && session.id.equals(r.getString("id")))session.close();
            JSONObject reply=incallRequest(r);
            // As shell ShellCalls checks the call and the digit; no InCallService signals the tone.
            if(op.equals("dtmf") && shell!=null && !reply.has("error"))tone(r.getString("digit").charAt(0));
            return reply;
        }
        throw new IllegalArgumentException("unknown-operation");
    }
    /** A DTMF digit as shell (docs/126 §7): its tone pair (Dtmf) into the call uplink on the telephony
     * output the audio session uses; a running session's speech is silenced meanwhile (ToneGate), so
     * the tone replaces it. The route is checked on silence first, as the session does. One digit at
     * a time; returns once the tone has played. */
    private void tone(char digit) throws Exception {
        byte[] pcm=Dtmf.pcm(digit,24000),silence=new byte[960];
        synchronized(tones){
            AudioDeviceInfo target=uplinkDevice();
            AudioTrack track=uplinkTrack(target);
            try{
                track.play();
                if(track.write(silence,0,silence.length)<=0)throw new IOException("telephony-prime-failed");
                long deadline=SystemClock.elapsedRealtime()+1000;
                while(track.getRoutedDevice()==null && SystemClock.elapsedRealtime()<deadline)Thread.sleep(20);
                AudioDeviceInfo routed=track.getRoutedDevice();
                if(routed==null || routed.getType()!=AudioDeviceInfo.TYPE_TELEPHONY || routed.getId()!=target.getId())
                    throw new IOException("telephony-route-lost");
                gate.begin(System.nanoTime());                        // a session's speech gives way (ToneGate)
                try{
                    for(byte[] part:new byte[][]{pcm,silence,silence})    // the silence after it pushes the tone out
                        for(int offset=0;offset<part.length;){int n=track.write(part,offset,part.length-offset);if(n<=0)throw new IOException("uplink-ended");offset+=n;}
                    int played=(silence.length+pcm.length)/2;
                    deadline=SystemClock.elapsedRealtime()+Dtmf.MS+1000;
                    while(track.getPlaybackHeadPosition()<played && SystemClock.elapsedRealtime()<deadline)Thread.sleep(10);
                }finally{gate.end(System.nanoTime());}
            }finally{track.release();}
        }
    }
    /** A 24 kHz mono track for the call uplink: voice communication, explicitly on the telephony output. */
    private AudioTrack uplinkTrack(AudioDeviceInfo target) throws IOException {
        AudioFormat tx=new AudioFormat.Builder().setSampleRate(24000).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build();
        AudioTrack track=new AudioTrack.Builder().setAudioAttributes(new AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()).setAudioFormat(tx)
            .setPerformanceMode(UPLINK_PERFORMANCE_MODE).build();
        if(!track.setPreferredDevice(target)){track.release();throw new IOException("telephony-route-rejected");}
        return track;
    }
    private synchronized AudioSession begin(JSONObject r,Endpoint.Client socket) throws Exception {
        if(session!=null)throw new IllegalStateException("audio-already-owned");
        String id=r.getString("id");JSONObject state=incall();JSONArray calls=state.getJSONArray("calls");
        if(calls.length()!=1 || !calls.getJSONObject(0).getString("id").equals(id)
            || calls.getJSONObject(0).getInt("state")!=Call.STATE_ACTIVE
            || calls.getJSONObject(0).optBoolean("emergency"))throw new IllegalStateException("requires-single-active-call");
        AudioSession candidate=new AudioSession(id,socket);
        try{candidate.open();session=candidate;return candidate;}catch(Exception e){candidate.close();throw e;}
    }
    private final class AudioSession {
        final String id;final String lease=UUID.randomUUID().toString();final Endpoint.Client socket;
        volatile boolean closed;AudioRecord record;AudioTrack track;AudioDeviceInfo target;
        volatile long received,sent,read;volatile int peak;volatile InputStream in;
        final long started=System.nanoTime();
        final JitterBuffer queue=new JitterBuffer(UPLINK_TARGET_MS*48,UPLINK_LIMIT_MS*48,1000000000L,UPLINK_READ_BYTES);
        AudioSession(String id,Endpoint.Client s){this.id=id;socket=s;}
        void open() throws Exception {
            AudioFormat rx=new AudioFormat.Builder().setSampleRate(24000).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build();
            record=(AudioRecord)AudioManager.class.getMethod("getCallDownlinkExtractionAudioRecord",AudioFormat.class).invoke(audio,rx);
            // Explicit telephony routing lets AudioPolicy select INCALL_MUSIC for
            // voice communication. CALL_ASSISTANT redirection can instead pick a
            // voice_tx mix that consumes PCM without sending it to the modem.
            // Discover the port on this device; never reuse a model/slot/port ID.
            target=uplinkDevice();
            track=uplinkTrack(target);
            // The track's own buffer is latency too: as small as the output accepts (the
            // framework rounds it up to what its mixer needs; status shows the result).
            track.setBufferSizeInFrames(UPLINK_TRACK_MS*24);
            // Telecom owns microphone mute across route changes. Restored when the lease ends.
            JSONObject muted=incallRequest(new JSONObject().put("op","lease-acquire").put("id",id).put("lease",lease));
            if(muted.has("error"))throw new IOException("microphone-isolation-unavailable");
            long deadline=SystemClock.elapsedRealtime()+1500;
            while(!audio.isMicrophoneMute() || !incall().optBoolean("muted")){
                if(SystemClock.elapsedRealtime()>=deadline)throw new IOException("microphone-mute-not-confirmed");
                Thread.sleep(20);
            }
            track.play();
            // Negotiate with silence before acknowledging the PCM connection. If
            // Android rejects/falls back from this route, no agent speech is sent.
            if(track.write(new byte[960],0,960)<=0)throw new IOException("telephony-prime-failed");
            deadline=SystemClock.elapsedRealtime()+1000;
            while(track.getRoutedDevice()==null && SystemClock.elapsedRealtime()<deadline)Thread.sleep(20);
            checkUplink();
            track.addOnRoutingChangedListener((AudioRouting.OnRoutingChangedListener)routing->{
                if(closed)return;
                try{checkUplink();}catch(IOException e){close();}
            },new Handler(Looper.getMainLooper()));
            record.startRecording();
        }
        void checkUplink() throws IOException {
            AudioDeviceInfo routed=track.getRoutedDevice();
            if(routed==null || routed.getType()!=AudioDeviceInfo.TYPE_TELEPHONY || routed.getId()!=target.getId())
                throw new IOException("telephony-route-lost");
        }
        void stream() throws Exception {
            socket.setSoTimeout(5000);
            CallProtocol.write(socket.getOutputStream(),new JSONObject().put("ok",true).put("rate",24000).put("channels",1).put("format","s16le"));
            Thread reader=new Thread(()->{
                byte[] buffer=new byte[960];
                try{
                    while(!closed){int n=record.read(buffer,0,buffer.length);if(n<=0)throw new IOException("downlink-ended");socket.getOutputStream().write(buffer,0,n);sent+=n;}
                }catch(Exception e){}finally{close();}
            },"call-downlink");reader.start();
            Thread guard=new Thread(()->{
                try{
                    while(!closed){Thread.sleep(1000);
                        JSONObject heartbeat=incallRequest(new JSONObject().put("op","lease-renew").put("id",id).put("lease",lease));
                        if(heartbeat.has("error"))break;
                        JSONObject s=incall();JSONArray cs=s.getJSONArray("calls");
                        if(!s.optBoolean("muted") || cs.length()!=1 || !cs.getJSONObject(0).getString("id").equals(id)
                            || cs.getJSONObject(0).getInt("state")!=Call.STATE_ACTIVE)break;}
                }catch(Exception e){}finally{close();}
            },"call-lifetime");guard.start();
            // The socket is drained as fast as the computer sends (docs/123 通话延迟): a blocking
            // track.write here would leave any burst queued in the sockets upstream for the rest of
            // the call. The bounded queue keeps what waits short; its own thread feeds AudioTrack.
            Thread writer=new Thread(this::play,"call-uplink");writer.start();
            byte[] buffer=new byte[UPLINK_READ_BYTES];InputStream stream=in=socket.getInputStream();
            try{
                while(!closed){
                    int n=stream.read(buffer,0,buffer.length);if(n<0)throw new EOFException();
                    read+=n;queue.put(buffer,0,n,System.nanoTime());
                }
            }finally{close();}
        }
        private void play(){
            byte[] chunk=new byte[960];
            try{
                while(!closed){
                    int count=queue.take(chunk,chunk.length);if(count<0)break;
                    checkUplink();
                    if(gate.silent(System.nanoTime()))Arrays.fill(chunk,0,count,(byte)0);   // a DTMF tone has the uplink
                    for(int i=0;i+1<count;i+=2){
                        int sample=(short)((chunk[i]&255)|(chunk[i+1]<<8));peak=Math.max(peak,Math.abs(sample));
                    }
                    int offset=0;while(offset<count){int n=track.write(chunk,offset,count-offset);if(n<=0)throw new IOException("uplink-ended");offset+=n;received+=n;}
                }
            }catch(Exception e){}finally{close();}
        }
        synchronized void close(){
            if(closed)return;closed=true;
            queue.close();
            try{socket.close();}catch(Exception ignored){}
            if(record!=null){
                try{record.stop();}catch(Exception ignored){}
                try{record.release();}catch(Exception ignored){}
            }
            if(track!=null){
                try{track.pause();track.flush();}catch(Exception ignored){}
                try{track.release();}catch(Exception ignored){}
            }
            try{incallRequest(new JSONObject().put("op","lease-release").put("id",id).put("lease",lease));}catch(Exception ignored){}
            synchronized(CallDaemon.this){if(session==this)session=null;}
        }
    }
    private void answer(Endpoint.Client socket){
        boolean streaming=false;
        try(Endpoint.Client c=socket){
            c.setSoTimeout(3000);JSONObject r=CallProtocol.read(c.getInputStream());
            try{
                if(r.getString("op").equals("audio")){AudioSession a=begin(r,c);streaming=true;try{a.stream();}finally{a.close();}}
                else CallProtocol.write(c.getOutputStream(),handle(r));
            }catch(Exception e){
                if(streaming)return; // Binary PCM has started; EOF is the only valid error indication.
                Throwable cause=e instanceof java.lang.reflect.InvocationTargetException?e.getCause():e;
                CallProtocol.write(c.getOutputStream(),new JSONObject().put("error",cause.getClass().getSimpleName())
                    .put("reason",String.valueOf(cause.getMessage())));
            }
        }catch(Exception ignored){}
    }
    public static void main(String[] args){
        try{
            ServiceMode mode=ServiceMode.of(android.os.Process.myUid(),Endpoint.loopback());
            if(args.length!=1)throw new IllegalArgumentException();
            CallProtocol.appUid=Integer.parseInt(args[0]);
            if(mode==ServiceMode.ROOT && CallProtocol.appUid<10000)throw new IllegalArgumentException();
            Looper.prepareMainLooper();Class<?> at=Class.forName("android.app.ActivityThread");
            // app_process does not run ZygoteInit's telephony module initialization.
            Class<?> init=Class.forName("android.telephony.TelephonyFrameworkInitializer");
            Class<?> manager=Class.forName("android.os.TelephonyServiceManager");
            if(init.getMethod("getTelephonyServiceManager").invoke(null)==null)
                init.getMethod("setTelephonyServiceManager",manager).invoke(null,manager.getConstructor().newInstance());
            Context context;
            if(mode==ServiceMode.ROOT) {
                context=(Context)at.getMethod("getSystemContext").invoke(at.getMethod("systemMain").invoke(null));
                android.app.AppOpsManager.class.getMethod("setMode",String.class,int.class,String.class,int.class)
                    .invoke(context.getSystemService(android.app.AppOpsManager.class),"android:manage_ongoing_calls",
                        CallProtocol.appUid,"com.rungic.plasma",android.app.AppOpsManager.MODE_ALLOWED);
            } else {
                // Shell: the framework attributes this process to com.android.shell (docs/126 §2).
                context=DeviceContext.shell();
            }
            CallDaemon daemon=new CallDaemon(context,mode);Endpoint server=Endpoint.listen(CallProtocol.CONTROL,CallProtocol.appUid);
            try(FileWriter p=new FileWriter("pid")){p.write(Integer.toString(android.os.Process.myPid()));}
            Runtime.getRuntime().addShutdownHook(new Thread(()->{if(daemon.session!=null)daemon.session.close();}));
            new Thread(()->{
                for(;;)try{Endpoint.Client client=server.accept();try{daemon.clients.execute(()->daemon.answer(client));}
                    catch(RejectedExecutionException e){client.close();}}
                catch(IOException e){System.exit(1);}
            },"call-control").start();
            Looper.loop();
        }catch(Throwable e){
            // Without root also a framework refusal's message (which permission, which package), no call data.
            Throwable cause=e instanceof java.lang.reflect.InvocationTargetException?e.getCause():e;
            System.err.println("call backend unavailable: "+(Endpoint.loopback()
                    ?cause.getClass().getSimpleName()+": "+cause.getMessage():e.getClass().getSimpleName()));System.exit(1);
        }
    }
}
