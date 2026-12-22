package com.rungic.telephony;

/** The call uplink's bounded queue (JitterBuffer): what the phone keeps waiting for AudioTrack.
 * Every 16-bit sample carries its own sequence number, so order, alignment and what was dropped
 * can be read back from the audio itself. 24 kHz mono s16le: 48 bytes a millisecond. */
public final class JitterBufferTest {
    static final int MS = 48;
    static final long NS = 1_000_000L;
    static int next;                      // the next sequence number to put

    static byte[] samples(int bytes) {
        byte[] b = new byte[bytes];
        for (int i = 0; i + 1 < bytes; i += 2) { b[i] = (byte) next; b[i + 1] = (byte) (next >> 8); next = (next + 1) & 0xffff; }
        return b;
    }

    static int sample(byte[] b, int i) { return (b[i] & 255) | ((b[i + 1] & 255) << 8); }

    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    /** Takes [bytes] and checks the samples follow each other from [expected]; the next expected. */
    static int takeInOrder(JitterBuffer q, int bytes, int expected) throws Exception {
        byte[] out = new byte[bytes];
        int n = q.take(out, bytes);
        check(n == bytes, "took " + n + " of " + bytes);
        for (int i = 0; i < n; i += 2) { check(sample(out, i) == expected, "sample " + sample(out, i) + " expected " + expected); expected = (expected + 1) & 0xffff; }
        return expected;
    }

    // covers: desktop.rungic-link/E10
    public static void main(String[] args) throws Exception {
        // Steady 20 ms in, 20 ms out for 10 s: nothing dropped, every sample in order.
        next = 0;
        JitterBuffer q = new JitterBuffer(40 * MS, 160 * MS, 1000 * NS, 40 * MS);
        int expected = 0;
        for (int t = 0; t < 10_000; t += 20) {
            q.put(samples(20 * MS), 0, 20 * MS, t * NS);
            expected = takeInOrder(q, 20 * MS, expected);
        }
        check(q.dropped() == 0 && q.level() == 0, "steady stream dropped " + q.dropped());

        // A capture that delivers 100 ms at a time, played 20 ms at a time: the burst drains by
        // itself before the next one, so nothing is dropped.
        next = 0;
        q = new JitterBuffer(40 * MS, 160 * MS, 1000 * NS, 40 * MS);
        expected = 0;
        for (int t = 0; t < 10_000; t += 100) {
            for (int c = 0; c < 5; c++) { byte[] b = samples(20 * MS); q.put(b, 0, b.length, t * NS); }
            for (int c = 0; c < 5; c++) expected = takeInOrder(q, 20 * MS, expected);
        }
        check(q.dropped() == 0 && q.peak() == 100 * MS, "bursty stream: dropped " + q.dropped() + ", peak " + q.peak());

        // A Wi-Fi stall: 1 s arrives at once. Past the limit the queue is cut back to the target,
        // the oldest audio going, so what plays next is the newest 40 ms (and whole samples).
        next = 0;
        q = new JitterBuffer(40 * MS, 160 * MS, 1000 * NS, 40 * MS);
        for (int c = 0; c < 50; c++) { byte[] b = samples(20 * MS); q.put(b, 0, b.length, 0); }
        check(q.level() <= 160 * MS && q.peak() <= 160 * MS + 20 * MS, "level " + q.level() + " peak " + q.peak());
        int level = q.level();
        int firstKept = (next - level / 2) & 0xffff;
        takeInOrder(q, level, firstKept);
        check(q.dropped() == 1000 * MS - level && q.drops() >= 1, "dropped " + q.dropped());

        // A standing queue: 100 ms queued while input and output keep pace. At the end of the
        // window (the first one that never saw it lower) the oldest 60 ms go; after that it holds at
        // the target with no more drops.
        next = 0;
        q = new JitterBuffer(40 * MS, 160 * MS, 1000 * NS, 40 * MS);
        for (int c = 0; c < 5; c++) { byte[] b = samples(20 * MS); q.put(b, 0, b.length, 0); }
        expected = 0;
        long droppedAt = -1;
        for (int t = 20; t <= 3000; t += 20) {
            byte[] b = samples(20 * MS);
            long before = q.dropped();
            q.put(b, 0, b.length, t * NS);
            if (q.dropped() != before) {
                check(droppedAt < 0, "dropped twice");
                droppedAt = t;
                expected = (expected + (int) (q.dropped() - before) / 2) & 0xffff;
            }
            expected = takeInOrder(q, 20 * MS, expected);
        }
        check(droppedAt >= 1000 && droppedAt <= 2000, "standing queue cut at " + droppedAt + " ms");
        check(q.dropped() == 60 * MS && q.level() == 40 * MS, "dropped " + q.dropped() + ", level " + q.level());

        // Odd-sized reads keep the samples whole, also across drops.
        next = 0;
        q = new JitterBuffer(4, 10, 1000 * NS, 7);
        byte[] all = samples(40);
        int at = 0;
        for (int n : new int[]{3, 5, 1, 7, 7, 7, 5, 5}) { q.put(all, at, n, 0); at += n; }
        byte[] out = new byte[64];
        int got = q.take(out, 64);
        check(got % 2 == 0 && got <= 10, "took " + got);
        for (int i = 2; i < got; i += 2) check(sample(out, i) == sample(out, i - 2) + 1, "misaligned at " + i);
        check(sample(out, got - 2) <= 19, "past the end");

        // Closing wakes a waiting writer.
        JitterBuffer idle = new JitterBuffer(40 * MS, 160 * MS, 1000 * NS, 40 * MS);
        int[] result = {0};
        Thread writer = new Thread(() -> { try { result[0] = idle.take(new byte[960], 960); } catch (InterruptedException e) { result[0] = -2; } });
        writer.start();
        Thread.sleep(50);
        idle.close();
        writer.join(2000);
        check(!writer.isAlive() && result[0] == -1, "close did not end take: " + result[0]);
        System.out.println("PASS steady, bursty, stall, standing queue, odd reads and close");
    }
}
