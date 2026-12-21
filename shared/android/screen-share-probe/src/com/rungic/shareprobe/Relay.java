package com.rungic.shareprobe;

import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;

/**
 * Probe only (docs/research/android-screen-share-probe.md): TCP to scrcpy-server's abstract socket.
 * scrcpy-server listens only on an abstract Unix socket (tunnel_forward=true), which belongs to
 * Android's network namespace; Linux runs in its own (own-network mode, docs/116). Linux reaches
 * Android's 127.0.0.1 through pasta (-T auto), so this listens there; a second instance on the Wi-Fi
 * address gives the baseline without Linux and the gateway.
 * With a SPAWN script, a connection that finds no scrcpy-server runs it (it starts one session's
 * server in the background) and waits up to 5 s for the socket: the viewer's Host needs no adb.
 *   CLASSPATH=probe.jar app_process / com.rungic.shareprobe.Relay HOST PORT ABSTRACT_NAME [SPAWN]
 */
public final class Relay {
    public static void main(String[] args) throws Exception {
        ServerSocket server = new ServerSocket(Integer.parseInt(args[1]), 8, InetAddress.getByName(args[0]));
        System.out.println("relay " + args[0] + ":" + args[1] + " -> @" + args[2]);
        while (true) {
            Socket client = server.accept();
            client.setTcpNoDelay(true);
            LocalSocket local = connect(args[2], args.length > 3 ? args[3] : null);
            if (local == null) {
                System.out.println("no @" + args[2]);
                client.close();
                continue;
            }
            pump(client.getInputStream(), local.getOutputStream(), client, local);
            pump(local.getInputStream(), client.getOutputStream(), client, local);
        }
    }

    private static LocalSocket connect(String name, String spawn) throws Exception {
        long deadline = 0;
        while (true) {
            LocalSocket local = new LocalSocket();
            try {
                local.connect(new LocalSocketAddress(name));
                return local;
            } catch (Exception e) {
                local.close();
            }
            if (spawn == null) {
                return null;
            }
            if (deadline == 0) {
                System.out.println("starting scrcpy-server: " + spawn);
                new ProcessBuilder("sh", spawn).inheritIO().start().waitFor();
                deadline = System.currentTimeMillis() + 5000;
            } else if (System.currentTimeMillis() > deadline) {
                return null;
            }
            Thread.sleep(50);
        }
    }

    private static void pump(InputStream in, OutputStream out, Socket tcp, LocalSocket local) {
        Thread t = new Thread(() -> {
            byte[] buffer = new byte[1 << 16];
            try {
                int n;
                while ((n = in.read(buffer)) > 0) {
                    out.write(buffer, 0, n);
                    out.flush();
                }
            } catch (Exception ignored) {
            } finally {
                try { tcp.close(); } catch (Exception ignored) {}
                try { local.close(); } catch (Exception ignored) {}
            }
        });
        t.setDaemon(true);
        t.start();
    }
}
