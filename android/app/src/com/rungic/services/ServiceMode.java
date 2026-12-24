// SPDX-License-Identifier: MIT
package com.rungic.services;

/** The identity a Rungic Android service runs as (docs/126). ROOT: started by the Magisk supervisors
 * (system/android-*) on a rooted phone, under root 授权, exactly as before. SHELL: Android's shell uid,
 * started by the Launcher (有线/无线授权) on a phone without root. A service takes its code paths from
 * this. Plain Java (tests/ServiceModeTest runs without Android). */
public enum ServiceMode {
    ROOT, SHELL;

    public static final int ROOT_UID=0, SYSTEM_UID=1000, SHELL_UID=2000;

    /** The mode of a call or device backend running as `uid`; launched: started by the Launcher
     * (Endpoint.loopback()). Root only under root 授权, shell only from the Launcher; any other start
     * is refused, as before. */
    public static ServiceMode of(int uid,boolean launched) {
        if(uid==ROOT_UID && !launched)return ROOT;
        if(uid==SHELL_UID && launched)return SHELL;
        throw new IllegalArgumentException("Rungic services run as root, or as Android shell from the launcher");
    }

    /** Who may connect to a service on its abstract socket (root 授权; the Launcher's services take the
     * token instead, Endpoint): root, uid 1000 (the Linux side) and the app the services came with
     * (appUid; below 10000: none). No other uid: an abstract socket is open to every process of the phone. */
    public static boolean client(int uid,int appUid) {
        return uid==ROOT_UID || uid==SYSTEM_UID || (appUid>=10000 && uid==appUid);
    }

    /** The screen server's peer_uids (packages/scrcpy-server 02-peer-uids): its viewers come through
     * the Linux side (root's relay, uid 1000), never from an app; launched: also shell, the device
     * backend's forward from its 127.0.0.1 port (Endpoint.forward). */
    public static String viewers(boolean launched) {
        return ROOT_UID+":"+SYSTEM_UID+(launched?":"+SHELL_UID:"");
    }

    /** The `mode` a backend puts in its status: only "shell"; under root none, as before. */
    public String reported() {
        return this==SHELL?"shell":null;
    }
}
