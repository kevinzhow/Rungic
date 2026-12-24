// SPDX-License-Identifier: MIT
package com.rungic.services;

/** When the launcher starts a service that ended again, as system/android-device's watch loop does on
 * a rooted phone: after 3 s, 12 s, 27 s, then 30 s; a run of a minute or more counts as healthy and
 * starts the count again; the fifth quick end in a row stops it until the next `start`. Plain Java
 * (tests/RestartsTest). */
final class Restarts {
    static final long HEALTHY_MS=60_000, LONGEST_MS=30_000;
    static final int LIMIT=5;
    private int failures;

    /** After a run of ranMs: how long to wait before starting it again, or -1 to stop. */
    long next(long ranMs) {
        if(ranMs>=HEALTHY_MS)failures=0;
        failures++;
        if(failures>=LIMIT)return -1;
        return Math.min(LONGEST_MS,3_000L*failures*failures);
    }
}
