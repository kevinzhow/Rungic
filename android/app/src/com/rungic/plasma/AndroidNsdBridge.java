// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.util.Log;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * DNS-SD registrations for Linux services the local network reaches (docs/123 §2). The container's
 * pasta neither sends nor receives multicast, so Linux asks the app over the platform bridge:
 * <pre>
 * {"op":"nsd-register","type":"_rungic-link._tcp","name":"G100","port":47390,"txt":{"v":"1","id":"…","name":"G100"}}
 *   → {"ok":true,"type":…,"state":"registering"|"registered"|"failed","name":…,"port":…[,"code":n]}
 * {"op":"nsd-unregister","type":"_rungic-link._tcp"} → {"ok":true,"type":…,"state":"unregistered"}
 * </pre>
 * One registration per type, of the types listed here only. Registering again with the same name,
 * port and TXT answers what is held (the caller repeats it periodically: Android drops the
 * registration when this process ends); anything else, or a failed registration, is replaced.
 * "name" in the reply is the one NSD registered (it renames on a conflict). Registration is
 * asynchronous: the first reply says "registering", a later one "registered".
 */
final class AndroidNsdBridge implements java.io.Closeable {
    private static final String TAG = "RungicNsd";
    private static final List<String> TYPES = Collections.singletonList("_rungic-link._tcp");

    private static final class Entry {
        final String key; final int port;
        volatile String state = "registering", name; volatile int code;
        NsdManager.RegistrationListener listener;
        Entry(String key, String name, int port) { this.key = key; this.name = name; this.port = port; }
        JSONObject reply(String type) throws JSONException {
            JSONObject out = new JSONObject().put("ok", true).put("type", type).put("state", state).put("name", name).put("port", port);
            if (state.equals("failed")) out.put("code", code);
            return out;
        }
    }

    private final Context context;
    private final Map<String, Entry> entries = new HashMap<>();

    AndroidNsdBridge(Context context) { this.context = context.getApplicationContext(); }

    static boolean handles(String op) { return op.equals("nsd-register") || op.equals("nsd-unregister"); }

    synchronized JSONObject request(JSONObject request) throws JSONException {
        String op = request.optString("op"), type = request.optString("type");
        if (!TYPES.contains(type)) return new JSONObject().put("error", "Unsupported service type");
        if (op.equals("nsd-unregister")) {
            unregister(entries.remove(type));
            return new JSONObject().put("ok", true).put("type", type).put("state", "unregistered");
        }
        String name = request.optString("name");
        int port = request.optInt("port", 0);
        JSONObject txt = request.optJSONObject("txt");
        if (name.isEmpty() || name.getBytes(StandardCharsets.UTF_8).length > 63)
            return new JSONObject().put("error", "name: 1 to 63 UTF-8 bytes");
        if (port < 1 || port > 65535) return new JSONObject().put("error", "port: 1 to 65535");
        NsdServiceInfo info = new NsdServiceInfo();
        info.setServiceName(name);
        info.setServiceType(type);
        info.setPort(port);
        // The key is the request with its TXT in a fixed order: an unchanged repeat is recognised.
        List<String> keys = new ArrayList<>();
        if (txt != null) for (Iterator<String> it = txt.keys(); it.hasNext(); ) keys.add(it.next());
        Collections.sort(keys);
        StringBuilder key = new StringBuilder(name).append('\0').append(port);
        try {
            for (String k : keys) {
                String value = txt.getString(k);
                info.setAttribute(k, value);       // checks the key and the entry's length
                key.append('\0').append(k).append('=').append(value);
            }
        } catch (IllegalArgumentException e) {
            return new JSONObject().put("error", "txt: " + e.getMessage());
        }
        Entry held = entries.get(type);
        if (held != null && held.key.equals(key.toString()) && !held.state.equals("failed")) return held.reply(type);
        unregister(entries.remove(type));
        NsdManager nsd = context.getSystemService(NsdManager.class);
        if (nsd == null) return new JSONObject().put("error", "NSD is not available");
        Entry entry = new Entry(key.toString(), name, port);
        entry.listener = new NsdManager.RegistrationListener() {
            @Override public void onServiceRegistered(NsdServiceInfo registered) {
                entry.name = registered.getServiceName(); entry.state = "registered";
                Log.i(TAG, type + " registered as " + entry.name + " on port " + port);
            }
            @Override public void onRegistrationFailed(NsdServiceInfo failed, int errorCode) {
                entry.code = errorCode; entry.state = "failed";
                Log.w(TAG, type + " registration failed: " + errorCode);
            }
            @Override public void onServiceUnregistered(NsdServiceInfo gone) { entry.state = "unregistered"; }
            @Override public void onUnregistrationFailed(NsdServiceInfo gone, int errorCode) {
                Log.w(TAG, type + " unregistration failed: " + errorCode);
            }
        };
        try { nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, entry.listener); }
        catch (RuntimeException e) { return new JSONObject().put("error", "NSD registration: " + e.getMessage()); }
        entries.put(type, entry);
        return entry.reply(type);
    }

    private void unregister(Entry entry) {
        if (entry == null || entry.state.equals("failed")) return;     // a failed listener is not registered
        try { context.getSystemService(NsdManager.class).unregisterService(entry.listener); }
        catch (RuntimeException e) { Log.w(TAG, "unregister: " + e.getMessage()); }
    }

    /** The platform bridge closes: nobody can refresh or withdraw the registrations any more. */
    @Override public synchronized void close() {
        for (Entry entry : entries.values()) unregister(entry);
        entries.clear();
    }
}
