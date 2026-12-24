// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.wifi.WifiInfo;
import android.net.wifi.WifiManager;
import android.os.BatteryManager;
import android.os.Build;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.util.TimeZone;

/** The phone itself for `status`: model, Android, time zone, the active network and the battery.
 * The platform bridge adds what its window knows; without root (docs/126) the device backend
 * answers `status` with this alone. */
final class DeviceStatus {
    private DeviceStatus() {}

    static JSONObject put(Context context,JSONObject out) throws Exception {
        out.put("version",1).put("model",Build.MODEL).put("manufacturer",Build.MANUFACTURER)
            .put("android",Build.VERSION.RELEASE).put("sdk",Build.VERSION.SDK_INT).put("timezone",TimeZone.getDefault().getID());
        ConnectivityManager cm=context.getSystemService(ConnectivityManager.class);
        Network network=cm.getActiveNetwork(); NetworkCapabilities nc=network==null?null:cm.getNetworkCapabilities(network);
        JSONObject net=new JSONObject().put("connected",network!=null);
        if(nc!=null) {
            net.put("transport",nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)?"Wi-Fi":nc.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)?"移动网络":nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)?"以太网":"其他")
                .put("validated",nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)).put("metered",cm.isActiveNetworkMetered());
            LinkProperties lp=cm.getLinkProperties(network);
            if(lp!=null) { JSONArray ips=new JSONArray(),dns=new JSONArray();for(LinkAddress a:lp.getLinkAddresses())ips.put(a.toString());for(InetAddress a:lp.getDnsServers())dns.put(a.getHostAddress());net.put("addresses",ips).put("dns",dns).put("interface",lp.getInterfaceName()); }
            if(nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                WifiInfo wifi=context.getApplicationContext().getSystemService(WifiManager.class).getConnectionInfo();
                if(wifi!=null)net.put("ssid",wifi.getSSID()).put("rssi",wifi.getRssi()).put("frequency",wifi.getFrequency()).put("linkMbps",wifi.getLinkSpeed());
            }
        }
        out.put("network",net);
        Intent battery=context.registerReceiver(null,new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if(battery!=null)out.put("battery",new JSONObject().put("percent",100*battery.getIntExtra(BatteryManager.EXTRA_LEVEL,0)/Math.max(1,battery.getIntExtra(BatteryManager.EXTRA_SCALE,100)))
            .put("temperature",battery.getIntExtra(BatteryManager.EXTRA_TEMPERATURE,0)/10.0).put("status",battery.getIntExtra(BatteryManager.EXTRA_STATUS,1)).put("plugged",battery.getIntExtra(BatteryManager.EXTRA_PLUGGED,0)));
        else {
            // app_process as Android shell: ActivityManager registers no receiver, not even for a
            // sticky broadcast, for a process it has no app for ("registerReceiverWithFeature: no
            // app for", X70 2026-12-23). BatteryService's dump has the same values (BatteryDump).
            BatteryDump dump=BatteryDump.parse(dumpsys("battery"));
            if(dump!=null)out.put("battery",new JSONObject().put("percent",dump.percent).put("temperature",dump.temperature)
                    .put("status",dump.status).put("plugged",dump.plugged));
        }
        return out;
    }

    /** `dumpsys SERVICE` as this process (Android shell holds DUMP; dumpsys bounds its own wait); "" on failure. */
    private static String dumpsys(String service) {
        try {
            Process process=new ProcessBuilder("/system/bin/dumpsys",service).redirectErrorStream(true).start();
            ByteArrayOutputStream text=new ByteArrayOutputStream();
            try(InputStream in=process.getInputStream()) { byte[] b=new byte[4096];for(int n;(n=in.read(b))>0;)text.write(b,0,n); }
            process.waitFor();
            return text.toString("UTF-8");
        } catch(IOException|InterruptedException e) {
            return "";
        }
    }
}
