// SPDX-License-Identifier: MIT
package com.rungic.services;

import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;

/** How a client reaches a 本机服务 (docs/126 §3): the one place that knows the transport. It follows
 * the 授权方式 that started the service:
 *
 * root 授权 (the Magisk supervisors, system/android-*): an abstract unix socket named after the
 *   service, the client told by its uid (SO_PEERCRED, ServiceMode.client), as before.
 * 有线授权, 无线授权 (the Launcher; GRANT is in the environment of the services it starts): TCP on
 *   127.0.0.1, a fixed port per service (port), and Token's handshake first: client and service each
 *   prove they know the token. The gateway runs in Appine, an app, which SELinux keeps from shell's
 *   unix sockets; 127.0.0.1 is open to every app of the phone, and a port can be taken by any of them
 *   before the service binds it, so both sides prove themselves.
 *
 * Either way a service gets a Client and speaks its own protocol on it, unchanged. */
public abstract class Endpoint implements Closeable {
    /** In a service's environment when the Launcher started it: wired or wireless. */
    public static final String GRANT="RUNGIC_GRANT";
    static final String HOST="127.0.0.1";
    /** How long a TCP client has for its part of the handshake; the accept loop waits for it. */
    static final int ADMIT_MS=2000;

    /** A connected client, with the calls the services made on a LocalSocket. */
    public interface Client extends Closeable {
        InputStream getInputStream() throws IOException;
        OutputStream getOutputStream() throws IOException;
        void setSoTimeout(int ms) throws IOException;
    }

    /** The next admitted client; any other connection is closed unanswered. */
    public abstract Client accept() throws IOException;

    /** Listens for the service `name` (its socket name) the way its 授权方式 wants; fails when another
     * process holds the name or the port. appUid: the app also admitted under root 授权. */
    public static Endpoint listen(String name,int appUid) throws IOException {
        return loopback()?new Loopback(name):new Unix(name,appUid);
    }

    /** Whether this process was started under 有线授权 or 无线授权 (the Launcher). */
    public static boolean loopback() { return System.getenv(GRANT)!=null; }

    /** The service's 127.0.0.1 port under 有线授权 and 无线授权, by its socket name (CallProtocol.CONTROL,
     * DeviceDaemon.SOCKET, ClipboardDaemon.SOCKET, AndroidScreen.SOCKET). The gateway's side has the
     * same table (shared/platform/rungic_services.py PORTS; tools/tests/test_rungic_services.py checks). */
    public static int port(String name) {
        switch(name) {
            case "com.rungic.calls.v1": return 24860;
            case "com.rungic.device.v1": return 24861;
            case "com.rungic.clipboard.v1": return 24862;
            case "scrcpy_72756e67": return 24863;
            default: throw new IllegalArgumentException("no port for "+name);
        }
    }

    /** A connection to the service `name` as a gateway makes it under 有线/无线授权 (the launcher's
     * own requests): 127.0.0.1 and the handshake; IOException when the service does not prove itself. */
    public static Client connect(String name,int timeoutMs) throws IOException {
        Socket socket=new Socket();
        try {
            socket.connect(new InetSocketAddress(HOST,port(name)),timeoutMs);
            socket.setSoTimeout(timeoutMs);
            if(!Token.proves(socket.getInputStream(),socket.getOutputStream(),Token.read(Launcher.TOKEN),name))
                throw new IOException("the service on port "+port(name)+" did not prove the token");
            return client(socket);
        } catch(IOException e) {
            socket.close();
            throw e;
        }
    }

    /** Under 有线/无线授权: each client admitted on the port of `name` joined to the abstract socket
     * `name` (a server that only listens there: the screen's scrcpy), in the order they come, while
     * this process runs; it ends the process when the port fails, as the services' own accept loops do.
     * Under root 授权 nothing: the Linux side reaches the abstract socket itself. */
    public static void forward(String name) throws IOException {
        if(!loopback())return;
        Endpoint server=listen(name,-1);
        new Thread(() -> {
            for(;;) {
                Client client;
                try { client=server.accept(); }
                catch(IOException e) { System.exit(1);return; }
                LocalSocket local=new LocalSocket();
                try {
                    local.connect(new LocalSocketAddress(name));
                } catch(IOException e) {                    // no server listening: nothing to join
                    quietly(client);quietly(local);
                    continue;
                }
                Client other=client(local);
                pump(client,other);
                pump(other,client);
            }
        },"forward-"+name).start();
    }

    private static void pump(Client from,Client to) {
        new Thread(() -> {
            byte[] buffer=new byte[65536];
            try {
                InputStream in=from.getInputStream();
                OutputStream out=to.getOutputStream();
                for(int n;(n=in.read(buffer))>0;)out.write(buffer,0,n);
            } catch(IOException ignored) {
            } finally {
                quietly(from);quietly(to);
            }
        },"forward").start();
    }

    private static final class Unix extends Endpoint {
        private final LocalServerSocket server;
        private final int appUid;

        Unix(String name,int appUid) throws IOException { server=new LocalServerSocket(name);this.appUid=appUid; }

        @Override public Client accept() throws IOException {
            for(;;) {
                LocalSocket socket=server.accept();
                try {
                    if(ServiceMode.client(socket.getPeerCredentials().getUid(),appUid))return client(socket);
                } catch(IOException ignored) {}
                quietly(socket);
            }
        }

        @Override public void close() throws IOException { server.close(); }
    }

    private static final class Loopback extends Endpoint {
        private final ServerSocket server=new ServerSocket();
        private final String name;
        private final byte[] token;

        Loopback(String name) throws IOException {
            this.name=name;
            try {
                token=Token.read(Launcher.TOKEN);
                server.setReuseAddress(true);
                server.bind(new InetSocketAddress(HOST,port(name)));
            } catch(IOException e) {
                server.close();
                throw e;
            }
        }

        @Override public Client accept() throws IOException {
            for(;;) {
                Socket socket=server.accept();
                try {
                    socket.setSoTimeout(ADMIT_MS);
                    if(Token.admits(socket.getInputStream(),socket.getOutputStream(),token,name)) {
                        socket.setSoTimeout(0);
                        socket.setTcpNoDelay(true);
                        return client(socket);
                    }
                } catch(IOException ignored) {}
                quietly(socket);
            }
        }

        @Override public void close() throws IOException { server.close(); }
    }

    private static Client client(LocalSocket socket) {
        return new Client() {
            @Override public InputStream getInputStream() throws IOException { return socket.getInputStream(); }
            @Override public OutputStream getOutputStream() throws IOException { return socket.getOutputStream(); }
            @Override public void setSoTimeout(int ms) throws IOException { socket.setSoTimeout(ms); }
            @Override public void close() throws IOException { socket.close(); }
        };
    }

    private static Client client(Socket socket) {
        return new Client() {
            @Override public InputStream getInputStream() throws IOException { return socket.getInputStream(); }
            @Override public OutputStream getOutputStream() throws IOException { return socket.getOutputStream(); }
            @Override public void setSoTimeout(int ms) throws IOException { socket.setSoTimeout(ms); }
            @Override public void close() throws IOException { socket.close(); }
        };
    }

    private static void quietly(Closeable closeable) {
        try { closeable.close(); } catch(IOException ignored) {}
    }
}
