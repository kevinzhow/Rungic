package com.rungic.services;

/** Which identity a service runs as and who may connect to it (ServiceMode). Under root 授权 the rules
 * are main's: root, uid 1000 and the app connect, the screen's viewers are 0:1000, no `mode` in status. */
public final class ServiceModeTest {
    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    static boolean refused(int uid, boolean launched) {
        try { ServiceMode.of(uid, launched); return false; } catch (IllegalArgumentException e) { return true; }
    }

    // covers: desktop.rungic-link-nonroot/E2
    public static void main(String[] args) {
        check(ServiceMode.of(0, false) == ServiceMode.ROOT, "uid 0 under root 授权 runs as root");
        check(ServiceMode.of(2000, true) == ServiceMode.SHELL, "uid 2000 from the launcher runs as shell");
        check(refused(2000, false), "shell without the launcher is refused, as before");
        check(refused(0, true), "root with the launcher's grant is refused");
        for (int uid : new int[]{1000, 10123, -1}) {
            check(refused(uid, false) && refused(uid, true), "uid " + uid + " runs no service");
        }

        // The abstract sockets of root 授权: root, the Linux side (1000) and the named app, as on main.
        for (int uid : new int[]{0, 1000}) {
            check(ServiceMode.client(uid, -1) && ServiceMode.client(uid, 10123), "uid " + uid + " is a client");
        }
        check(ServiceMode.client(10123, 10123), "the named app is a client");
        check(!ServiceMode.client(2000, 10123) && !ServiceMode.client(2000, -1), "shell is not a client");
        check(!ServiceMode.client(10124, 10123), "another app is not");
        check(!ServiceMode.client(10123, -1), "no app without one named");
        check(!ServiceMode.client(1001, -1) && !ServiceMode.client(9999, 9999), "radio, or an appUid below 10000, are not");

        check(ServiceMode.viewers(false).equals("0:1000"), "screen viewers under root 授权 " + ServiceMode.viewers(false));
        check(ServiceMode.viewers(true).equals("0:1000:2000"), "screen viewers from the launcher " + ServiceMode.viewers(true));

        check(ServiceMode.ROOT.reported() == null, "no mode in a root backend's status");
        check("shell".equals(ServiceMode.SHELL.reported()), "mode shell in a shell backend's status");
        System.out.println("ServiceModeTest: ok");
    }
}
