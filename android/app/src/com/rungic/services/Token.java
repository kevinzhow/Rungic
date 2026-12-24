// SPDX-License-Identifier: MIT
package com.rungic.services;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.channels.SeekableByteChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.Files;
import java.nio.file.StandardOpenOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import java.util.EnumSet;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/** The token a gateway and a 本机服务 share under 有线授权 and 无线授权, and the handshake that proves it
 * on a 127.0.0.1 connection (Endpoint, docs/126 §3). The launcher's first start makes the token
 * (Launcher.TOKEN, shell's own); it stays across stop, start and reboots.
 *
 * Handshake, before anything else on the connection (NONCE and PROOF bytes, no framing):
 *   client -> service  nc                                  (its nonce, random)
 *   service -> client  ns, proof("service")                (its nonce, then its proof)
 *   client -> service  proof("client")                     (only once the service's proof is right)
 * proof(side) = HMAC-SHA256(token, LABEL + side + "\0" + name + "\0" + nc + ns), name the service's
 * socket name. The service answers requests only after the client's proof, and the client sends
 * nothing but its nonce to a service that has not proven itself: a squatter on the port learns a
 * random nonce. The name keeps a proof for one service from opening another; the side keeps a
 * service's proof from passing as a client's. Same in shared/platform/rungic_services.py (the
 * gateway's side). After a start the launcher hands the token to Rungic 助手, which passes it to the
 * gateway (handOver, docs/126 §10). Plain Java (tests/TokenTest runs without Android). */
public final class Token {
    static final int BYTES=32, NONCE=32, PROOF=32;
    static final String LABEL="rungic-services-v1 ";
    private static final SecureRandom RANDOM=new SecureRandom();

    /** The token in `file`, made first when there is none. */
    static byte[] ensure(File file) throws IOException {
        byte[] line=(Base64.getUrlEncoder().withoutPadding().encodeToString(random(BYTES))+"\n").getBytes(StandardCharsets.US_ASCII);
        try(SeekableByteChannel out=Files.newByteChannel(file.toPath(),EnumSet.of(StandardOpenOption.CREATE_NEW,StandardOpenOption.WRITE),
                PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))) {
            out.write(ByteBuffer.wrap(line));
        } catch(FileAlreadyExistsException kept) {}
        return read(file);
    }

    /** The token in `file`; IOException when no start has made one. */
    static byte[] read(File file) throws IOException {
        byte[] token=new String(Files.readAllBytes(file.toPath()),StandardCharsets.US_ASCII).trim().getBytes(StandardCharsets.US_ASCII);
        if(token.length==0)throw new IOException("empty token");
        return token;
    }

    /** The service's side: whether the client proved the token. Until then it has sent only its own
     * nonce and proof; on false the caller closes without a word. */
    static boolean admits(InputStream in,OutputStream out,byte[] token,String name) throws IOException {
        byte[] nc=exactly(in,NONCE);
        if(nc==null)return false;
        byte[] ns=random(NONCE);
        out.write(ns);
        out.write(proof(token,"service",name,nc,ns));
        out.flush();
        byte[] theirs=exactly(in,PROOF);
        return theirs!=null && MessageDigest.isEqual(theirs,proof(token,"client",name,nc,ns));
    }

    /** The client's side: whether the service proved the token; only then is the client's proof sent.
     * On false the caller closes; the service has had nothing but a random nonce. */
    static boolean proves(InputStream in,OutputStream out,byte[] token,String name) throws IOException {
        byte[] nc=random(NONCE);
        out.write(nc);
        out.flush();
        byte[] reply=exactly(in,NONCE+PROOF);
        if(reply==null)return false;
        byte[] ns=Arrays.copyOfRange(reply,0,NONCE);
        if(!MessageDigest.isEqual(Arrays.copyOfRange(reply,NONCE,NONCE+PROOF),proof(token,"service",name,nc,ns)))return false;
        out.write(proof(token,"client",name,nc,ns));
        out.flush();
        return true;
    }

    /** Who takes the token from the launcher (Launcher: Rungic 助手's provider). */
    interface Recipient { void take(String token) throws Exception; }

    /** Hands the token to the recipient, waiting at most waitMs: the outcome for the launcher's log,
     * without the token. A recipient that is missing, refuses or does not answer changes nothing
     * else: the services run either way. */
    static String handOver(Recipient recipient,String token,long waitMs) {
        FutureTask<Void> task=new FutureTask<>(() -> { recipient.take(token);return null; });
        Thread thread=new Thread(task,"token-hand-over");
        thread.setDaemon(true);                      // one that never answers does not keep the launcher
        thread.start();
        try {
            task.get(waitMs,TimeUnit.MILLISECONDS);
            return "delivered";
        } catch(TimeoutException e) {
            return "not delivered: no answer within "+waitMs+" ms";
        } catch(ExecutionException e) {
            Throwable cause=e.getCause();                // what failed, not the reflection around it
            while(cause instanceof java.lang.reflect.InvocationTargetException && cause.getCause()!=null)cause=cause.getCause();
            String message=cause.getMessage()==null?"":": "+cause.getMessage().replace(token,"<token>");
            return "not delivered: "+cause.getClass().getSimpleName()+message;
        } catch(InterruptedException e) {
            return "not delivered: interrupted";
        }
    }

    static byte[] proof(byte[] token,String side,String name,byte[] nc,byte[] ns) {
        try {
            Mac mac=Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(token,"HmacSHA256"));
            mac.update((LABEL+side+"\u0000"+name+"\u0000").getBytes(StandardCharsets.UTF_8));
            mac.update(nc);
            mac.update(ns);
            return mac.doFinal();
        } catch(GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }

    /** n bytes from `in`, or null when it ends first. */
    private static byte[] exactly(InputStream in,int n) throws IOException {
        byte[] data=new byte[n];
        for(int got=0;got<n;) {
            int k=in.read(data,got,n-got);
            if(k<0)return null;
            got+=k;
        }
        return data;
    }

    private static byte[] random(int n) {
        byte[] data=new byte[n];
        RANDOM.nextBytes(data);
        return data;
    }
}
