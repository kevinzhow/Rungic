// SPDX-License-Identifier: MIT
package com.rungic.telephony;

/** While a DTMF tone goes into the call uplink as Android shell (docs/126 §5), the audio session's
 * speech is silenced, so the tone replaces it instead of being mixed with it: a receiver hears the
 * digit as clearly as root's network signalling. From begin (just before the tone is written: the
 * tone track's own buffer makes the guard before it) until GUARD_NS after end (once the tone track
 * has played the tone out). Holds no session: a session that starts during a tone is silent for the
 * rest of it, one that ends during a tone changes nothing. Clock: System.nanoTime(). Pure Java
 * (tests/ToneGateTest). */
final class ToneGate {
    static final long GUARD_NS=10_000_000L;                 // 10 ms
    private int tones;
    private long until=Long.MIN_VALUE;

    synchronized void begin(long now) { tones++; }

    synchronized void end(long now) {
        if(tones>0)tones--;
        until=Math.max(until,now+GUARD_NS);
    }

    /** Whether session speech at `now` gives way to a tone. */
    synchronized boolean silent(long now) { return tones>0 || now<until; }
}
