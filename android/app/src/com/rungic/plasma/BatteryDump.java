// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import java.util.HashMap;
import java.util.Map;

/** The battery as Android shell sees it (docs/126 §7): ActivityManager gives an app_process no sticky
 * ACTION_BATTERY_CHANGED (registerReceiver answers null, with or without a caller: X70 and an API 37
 * emulator, 2026-12-23), so DeviceStatus reads `dumpsys battery`, BatteryService's own account of the
 * values that broadcast carries. Pure Java (tests/BatteryDumpTest). */
final class BatteryDump {
    /** BatteryManager.BATTERY_PLUGGED_AC, _USB, _WIRELESS, _DOCK. */
    static final int AC=1, USB=2, WIRELESS=4, DOCK=8;
    final int percent, status, plugged;
    final double temperature;                                 // degrees Celsius

    private BatteryDump(int percent,int status,int plugged,double temperature) {
        this.percent=percent;this.status=status;this.plugged=plugged;this.temperature=temperature;
    }

    /** The values from the dump's own lines, or null when one is missing. EXTRA_PLUGGED is one charger:
     * BatteryService takes the first of AC, USB, wireless, dock that is online. */
    static BatteryDump parse(String dump) {
        Map<String,String> values=new HashMap<>();
        for(String line:dump.split("\n")) {
            if(!line.startsWith("  ") || line.startsWith("   "))continue;         // the state's own lines
            int colon=line.indexOf(':');
            if(colon>0)values.putIfAbsent(line.substring(2,colon),line.substring(colon+1).trim());
        }
        if(!values.containsKey("AC powered"))return null;
        try {
            int level=Integer.parseInt(values.get("level")),scale=Integer.parseInt(values.get("scale"));
            int plugged="true".equals(values.get("AC powered"))?AC:"true".equals(values.get("USB powered"))?USB
                    :"true".equals(values.get("Wireless powered"))?WIRELESS:"true".equals(values.get("Dock powered"))?DOCK:0;
            return new BatteryDump(100*level/Math.max(1,scale),Integer.parseInt(values.get("status")),plugged,
                    Integer.parseInt(values.get("temperature"))/10.0);
        } catch(RuntimeException e) {                          // a value missing or not a number
            return null;
        }
    }
}
