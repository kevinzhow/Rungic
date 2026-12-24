package com.rungic.plasma;

/** The battery as Android shell reads it (BatteryDump): `dumpsys battery` gives the values the sticky
 * ACTION_BATTERY_CHANGED gives an app, so `status` has the same fields with and without root. */
public final class BatteryDumpTest {
    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    /** An API 37 emulator's `dumpsys battery` as Android shell (2026-12-23T06:05Z). */
    static final String EMULATOR = String.join("\n",
            "Current Battery Service state:",
            "  AC powered: true",
            "  USB powered: false",
            "  Wireless powered: false",
            "  Dock powered: false",
            "  Max charging current: 5000000",
            " Time when the latest updated value of the Max charging current was sent via battery changed broadcast: +1m15s777ms",
            "  Max charging voltage: 5000000",
            "  Charge counter: 10000",
            "  status: 2",
            "  health: 2",
            "  present: true",
            "  level: 100",
            "  scale: 100",
            "  voltage: 5000",
            " Time when the latest updated value of the voltage was sent via battery changed broadcast: +1m15s777ms",
            " The last voltage value sent via the battery changed broadcast: 5000",
            "  temperature: 250",
            "  technology: Li-ion",
            "  Charging state: 0",
            "");

    // covers: desktop.rungic-link-nonroot/E4
    public static void main(String[] args) {
        BatteryDump b = BatteryDump.parse(EMULATOR);
        check(b != null, "the emulator's dump reads");
        check(b.percent == 100 && b.status == 2 && b.temperature == 25.0, "percent, status, temperature as the broadcast's");
        check(b.plugged == BatteryDump.AC, "on AC: EXTRA_PLUGGED 1");
        check(BatteryDump.parse(EMULATOR.replace("USB powered: false", "USB powered: true")).plugged == BatteryDump.AC,
              "AC and USB: AC, as BatteryService picks");

        String usb = EMULATOR.replace("AC powered: true", "AC powered: false").replace("USB powered: false", "USB powered: true")
                .replace("level: 100", "level: 57").replace("temperature: 250", "temperature: 312").replace("status: 2", "status: 3");
        b = BatteryDump.parse(usb);
        check(b.plugged == BatteryDump.USB && b.percent == 57 && b.temperature == 31.2 && b.status == 3, "on USB, discharging values");

        String both = usb.replace("Wireless powered: false", "Wireless powered: true").replace("USB powered: true", "USB powered: false")
                .replace("Dock powered: false", "Dock powered: true");
        check(BatteryDump.parse(both).plugged == BatteryDump.WIRELESS, "wireless before dock, as BatteryService picks");
        String none = usb.replace("USB powered: true", "USB powered: false");
        check(BatteryDump.parse(none).plugged == 0, "on battery: 0");
        check(BatteryDump.parse(usb.replace("scale: 100", "scale: 200")).percent == 28, "level against scale");

        check(BatteryDump.parse("") == null, "an empty dump: no battery");
        check(BatteryDump.parse(EMULATOR.replace("  level: 100\n", "")) == null, "no level: no battery");
        check(BatteryDump.parse(EMULATOR.replace("  AC powered: true\n", "")) == null, "no charger lines: no battery");
        check(BatteryDump.parse(EMULATOR.replace("temperature: 250", "temperature: hot")) == null, "not a number: no battery");
        System.out.println("BatteryDumpTest: ok");
    }
}
