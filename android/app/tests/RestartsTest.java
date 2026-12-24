package com.rungic.services;

/** When the launcher starts an ended service again (Restarts), as system/android-device does. */
public final class RestartsTest {
    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    // covers: desktop.rungic-link-nonroot/E1
    public static void main(String[] args) {
        Restarts quick = new Restarts();
        long[] expected = {3_000, 12_000, 27_000, 30_000, -1};
        for (int i = 0; i < expected.length; i++) {
            long delay = quick.next(500);
            check(delay == expected[i], "quick end " + (i + 1) + ": " + delay + " expected " + expected[i]);
        }

        // A run of a minute is healthy: the count starts again.
        Restarts healthy = new Restarts();
        check(healthy.next(1_000) == 3_000 && healthy.next(1_000) == 12_000, "two quick ends");
        check(healthy.next(60_000) == 3_000, "after a healthy run the first delay again");
        check(healthy.next(59_999) == 12_000, "just under a minute is not healthy");
        for (int i = 0; i < 4; i++) check(healthy.next(3_600_000) == 3_000, "every healthy run restarts at once-ish");
        System.out.println("RestartsTest: ok");
    }
}
