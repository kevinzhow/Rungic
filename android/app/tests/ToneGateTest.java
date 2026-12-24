package com.rungic.telephony;

/** The audio session's speech gives way to a DTMF tone (ToneGate): silent from the tone's begin until
 * GUARD_NS after its end, whether or not a session runs, across back-to-back keys. */
public final class ToneGateTest {
    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    static final long MS = 1_000_000L, GUARD = ToneGate.GUARD_NS;

    // covers: desktop.rungic-link-nonroot/E3
    public static void main(String[] args) {
        // Timing: one key (begin at 1000 ms, the tone played out 200 ms later).
        ToneGate g = new ToneGate();
        check(!g.silent(0), "speech passes before any tone");
        check(!g.silent(999 * MS), "speech passes up to the tone");
        g.begin(1000 * MS);
        check(g.silent(1000 * MS) && g.silent(1100 * MS) && g.silent(5000 * MS), "silent while the tone plays, however long");
        g.end(1200 * MS);
        check(g.silent(1200 * MS) && g.silent(1200 * MS + GUARD - 1), "silent for the guard after the tone");
        check(!g.silent(1200 * MS + GUARD), "speech back once the guard is over");
        check(GUARD >= 5 * MS && GUARD <= 20 * MS, "a few ms of guard, not a gap in speech");

        // Back-to-back keys: the next tone begins inside the guard; no speech slips between them.
        g = new ToneGate();
        long t = 0;
        for (int key = 0; key < 4; key++) {
            g.begin(t);
            check(g.silent(t), "key " + key + " silent from its begin");
            t += 200 * MS;
            g.end(t);
            check(g.silent(t + GUARD / 2), "key " + key + ": silent between keys");
            t += GUARD / 2;
        }
        check(g.silent(t + GUARD / 2 - 1) && !g.silent(t + GUARD), "after the last key: the guard, then speech");

        // A key while no session runs: nothing to silence then, and a session started after the tone
        // and its guard speaks; one started during the tone is silent for the rest of it.
        g = new ToneGate();
        g.begin(0);
        boolean lateJoiner = g.silent(100 * MS);
        g.end(200 * MS);
        check(lateJoiner, "a session started during the tone is silent for the rest of it");
        check(!g.silent(200 * MS + GUARD), "a session started after the tone speaks");

        // The session ends in the middle of a tone: the gate keeps no session, the tone ends as usual,
        // the next session is not left silent.
        g = new ToneGate();
        g.begin(0);
        check(g.silent(50 * MS), "the session silent while the tone plays");
        // (the session closes here: it only ever asked silent())
        g.end(180 * MS);
        check(!g.silent(180 * MS + GUARD), "the next session speaks after the tone and its guard");

        // A tone that fails (route lost) still ends the silence: CallDaemon ends in finally.
        g = new ToneGate();
        g.begin(0);
        g.end(1 * MS);
        check(!g.silent(1 * MS + GUARD), "a failed tone does not keep the session silent");

        // Two tones at once (CallDaemon plays one at a time; the gate counts anyway): silent until both end.
        g = new ToneGate();
        g.begin(0); g.begin(10 * MS); g.end(100 * MS);
        check(g.silent(500 * MS), "one tone still playing keeps the speech silent");
        g.end(600 * MS);
        check(!g.silent(600 * MS + GUARD), "both ended: speech after the guard");
        g.end(700 * MS);                                  // an extra end changes nothing for later tones
        g.begin(800 * MS);
        check(g.silent(900 * MS), "the next tone silences again");
        System.out.println("ToneGateTest: ok");
    }
}
