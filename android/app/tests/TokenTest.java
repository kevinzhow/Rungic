package com.rungic.services;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

/** The token and the handshake that admit a gateway to a 本机服务 on 127.0.0.1 under 有线/无线授权
 * (Token, Endpoint): each side proves it knows the token before the other sends anything usable. */
public final class TokenTest {
    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    static final ExecutorService POOL = Executors.newCachedThreadPool();
    static final byte[] TOKEN = "test-token-0123456789abcdefghijklmnopqrstuvw".getBytes(StandardCharsets.US_ASCII);
    static final String NAME = "com.rungic.calls.v1";

    interface Side { Object run(InputStream in, OutputStream out) throws Exception; }

    /** Runs `service` on one end of a loopback TCP connection and `client` on the other: their results. */
    static Object[] pair(Side service, Side client) throws Exception {
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            Future<Object> s = POOL.submit((Callable<Object>) () -> {
                try (Socket socket = server.accept()) {
                    socket.setSoTimeout(5000);
                    return service.run(socket.getInputStream(), socket.getOutputStream());
                }
            });
            Object c;
            try (Socket socket = new Socket(server.getInetAddress(), server.getLocalPort())) {
                socket.setSoTimeout(5000);
                c = client.run(socket.getInputStream(), socket.getOutputStream());
            }
            return new Object[]{s.get(10, TimeUnit.SECONDS), c};
        }
    }

    static byte[] rest(InputStream in) throws IOException {
        ByteArrayOutputStream all = new ByteArrayOutputStream();
        try { for (int b; (b = in.read()) != -1; ) all.write(b); } catch (IOException closed) {}
        return all.toByteArray();
    }

    static String hex(byte[] bytes) {
        StringBuilder s = new StringBuilder();
        for (byte b : bytes) s.append(String.format("%02x", b));
        return s.toString();
    }

    // covers: desktop.rungic-link-nonroot/E5
    public static void main(String[] args) throws Exception {
        File dir = Files.createTempDirectory("token-test").toFile();
        File file = new File(dir, "token");
        try {
            boolean missing = false;
            try { Token.read(file); } catch (IOException e) { missing = true; }
            check(missing, "no token before the first start");
            byte[] token = Token.ensure(file);
            check(token.length >= 43, "32 random bytes, encoded");
            check(Arrays.equals(Token.ensure(file), token), "a second start keeps the token");
            check(Arrays.equals(Token.read(file), token), "the services read the same token");
            check(PosixFilePermissions.toString(Files.getPosixFilePermissions(file.toPath())).equals("rw-------"),
                  "only shell reads the token file");
            check(!Arrays.equals(Token.ensure(new File(dir, "other")), token), "each phone its own token");
        } finally {
            for (File f : dir.listFiles()) f.delete();
            dir.delete();
        }

        // The proofs: HMAC-SHA256 over a direction label, the service's name and both nonces. The same
        // vector is in tools/tests/test_rungic_services.py (the gateway's side, Python).
        byte[] nc = new byte[32], ns = new byte[32];
        for (int i = 0; i < 32; i++) { nc[i] = (byte) i; ns[i] = (byte) (32 + i); }
        check(hex(Token.proof(TOKEN, "service", NAME, nc, ns)).equals(
                "7d759d9411fb802e6ceee6a271aa6f17497de0eeb9ee0b94d62d7c35fafc8415"), "service proof vector");
        check(hex(Token.proof(TOKEN, "client", NAME, nc, ns)).equals(
                "77dfc9edb6adde005e892760d0e69dfdc4cc9ad65def955ffe5282e6414395fb"), "client proof vector");

        // Both know the token: admitted, and the client's request comes after the handshake untouched.
        Object[] r = pair((in, out) -> Token.admits(in, out, TOKEN, NAME) ? new String(rest(in), StandardCharsets.UTF_8) : null,
                          (in, out) -> { boolean ok = Token.proves(in, out, TOKEN, NAME); if (ok) out.write("{\"op\":\"status\"}\n".getBytes(StandardCharsets.UTF_8)); return ok; });
        check(Boolean.TRUE.equals(r[1]), "the client accepts the real service");
        check("{\"op\":\"status\"}\n".equals(r[0]), "the service reads the request after the handshake");

        // A client with another token: it does not accept the service's proof and sends nothing more;
        // the service never admits it.
        byte[] wrong = "wrong-token-0123456789abcdefghijklmnopqrstu".getBytes(StandardCharsets.US_ASCII);
        r = pair((in, out) -> Token.admits(in, out, TOKEN, NAME),
                 (in, out) -> Token.proves(in, out, wrong, NAME));
        check(Boolean.FALSE.equals(r[0]) && Boolean.FALSE.equals(r[1]), "a wrong token is refused on both sides");

        // A squatter on the port, without the token: it gets the client's nonce and nothing else.
        r = pair((in, out) -> {
                     byte[] got = new byte[32];
                     int n = 0;
                     while (n < 32) { int k = in.read(got, n, 32 - n); if (k < 0) break; n += k; }
                     byte[] reply = new byte[64];
                     new SecureRandom().nextBytes(reply);
                     out.write(reply);
                     out.flush();
                     return n + rest(in).length;
                 },
                 (in, out) -> Token.proves(in, out, TOKEN, NAME));
        check(Boolean.FALSE.equals(r[1]), "the client refuses a squatter");
        check(Integer.valueOf(32).equals(r[0]), "a squatter receives the client's 32-byte nonce only");

        // A squatter that replays the real service of another name: refused (the name is in the proof).
        r = pair((in, out) -> Token.admits(in, out, TOKEN, "com.rungic.device.v1"),
                 (in, out) -> Token.proves(in, out, TOKEN, NAME));
        check(Boolean.FALSE.equals(r[1]), "a proof for another service is refused");

        // A client that returns the service's own proof as its proof: refused (direction label).
        r = pair((in, out) -> Token.admits(in, out, TOKEN, NAME),
                 (in, out) -> {
                     out.write(new byte[32]);
                     out.flush();
                     byte[] reply = new byte[64];
                     int n = 0;
                     while (n < 64) { int k = in.read(reply, n, 64 - n); if (k < 0) break; n += k; }
                     out.write(Arrays.copyOfRange(reply, 32, 64));
                     out.flush();
                     return n;
                 });
        check(Boolean.FALSE.equals(r[0]), "the service's proof sent back is not a client proof");

        // A short nonce, then the end: refused without a proof sent.
        r = pair((in, out) -> Token.admits(in, out, TOKEN, NAME),
                 (in, out) -> { out.write(new byte[10]); out.flush(); return 0; });
        check(Boolean.FALSE.equals(r[0]), "a short nonce is refused");

        // Handing the token to Rungic 助手: the outcome is logged, never the token, and the launcher
        // waits a bounded time whatever the recipient does.
        String secret = new String(TOKEN, StandardCharsets.US_ASCII);
        String[] taken = new String[1];
        check(Token.handOver(t -> taken[0] = t, secret, 2000).equals("delivered"), "a recipient that takes it");
        check(secret.equals(taken[0]), "the recipient gets the token itself");
        String missing = Token.handOver(t -> { throw new IllegalStateException("Provider com.rungic.helper.grant unavailable"); }, secret, 2000);
        check(missing.equals("not delivered: IllegalStateException: Provider com.rungic.helper.grant unavailable"),
              "no helper installed: " + missing);
        String refused = Token.handOver(t -> { throw new SecurityException("refused " + t); }, secret, 2000);
        check(refused.startsWith("not delivered: SecurityException") && !refused.contains(secret),
              "a refusal is logged without the token: " + refused);
        String wrapped = Token.handOver(t -> { throw new java.lang.reflect.InvocationTargetException(
                new IllegalStateException("Provider com.rungic.helper.grant unavailable")); }, secret, 2000);
        check(wrapped.equals("not delivered: IllegalStateException: Provider com.rungic.helper.grant unavailable"),
              "what failed, not the reflection around it: " + wrapped);
        long started = System.nanoTime();
        String silent = Token.handOver(t -> Thread.sleep(60_000), secret, 300);
        long waited = (System.nanoTime() - started) / 1_000_000;
        check(silent.equals("not delivered: no answer within 300 ms") && waited < 2000,
              "a recipient that never answers costs the wait only: " + silent + " after " + waited + " ms");

        POOL.shutdownNow();
        System.out.println("TokenTest: ok");
    }
}
