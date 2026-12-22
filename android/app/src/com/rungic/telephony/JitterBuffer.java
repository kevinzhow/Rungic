// SPDX-License-Identifier: MIT
package com.rungic.telephony;

/** A call uplink's PCM between the computer's socket and AudioTrack (docs/123 §6, 通话延迟).
 *
 * The socket is read as fast as bytes arrive and everything goes in here, so no backlog can wait
 * in the sockets upstream (the unix socket, the gateway, TLS/TCP, the computer's send buffer).
 * What waits here is the only queued audio, and it is bounded:
 * <ul>
 * <li>a standing queue, the least this held during a {@code window}, above {@code target} is
 *     latency that is never needed again: at the end of the window the oldest audio beyond the
 *     target is dropped;
 * <li>above {@code limit} at any moment (a burst after a Wi-Fi stall) it is cut back to
 *     {@code target} at once.
 * </ul>
 * Bursts that drain by themselves (a capture that delivers 100 ms at a time) are kept. Drops are
 * whole 16-bit samples from the oldest end and are counted. Pure Java: tested off the phone
 * (android/app/tests/JitterBufferTest.java). */
final class JitterBuffer {
    private final byte[] ring;
    private final int target, limit;
    private final long window;
    private int head, size;
    private long windowStart = Long.MIN_VALUE;
    private int windowMin = Integer.MAX_VALUE;
    private boolean closed;
    /** Bytes put in, bytes dropped, how many times audio was dropped, the most ever held. */
    private long received, dropped;
    private int drops, peak;

    /** {@code target} and {@code limit} in bytes (rounded down to whole samples), {@code window}
     * in nanoseconds; {@code chunk}: the most one {@link #put} brings. */
    JitterBuffer(int target, int limit, long window, int chunk) {
        if (target < 0 || limit < target || window <= 0 || chunk <= 0) throw new IllegalArgumentException();
        this.target = target & ~1;
        this.limit = limit & ~1;
        this.window = window;
        ring = new byte[this.limit + chunk + 2];
    }

    /** Appends {@code length} bytes read at {@code now} (nanoseconds, any monotonic clock). */
    synchronized void put(byte[] data, int offset, int length, long now) {
        if (length < 0 || length > ring.length - limit - 2) throw new IllegalArgumentException("more than one chunk");
        if (closed) return;
        if (windowStart == Long.MIN_VALUE) windowStart = now;
        windowMin = Math.min(windowMin, size);
        int tail = (head + size) % ring.length;
        int first = Math.min(length, ring.length - tail);
        System.arraycopy(data, offset, ring, tail, first);
        System.arraycopy(data, offset + first, ring, 0, length - first);
        size += length;
        received += length;
        if (size > limit) {
            drop(size - target);
        } else if (now - windowStart >= window) {
            if (windowMin > target) drop(Math.min(size, windowMin - target));
            windowStart = now;
            windowMin = size;
        }
        peak = Math.max(peak, size);
        notifyAll();
    }

    /** Up to {@code max} bytes (whole samples) of the oldest audio into {@code out}; waits while
     * there is less than one sample. -1 once closed. */
    synchronized int take(byte[] out, int max) throws InterruptedException {
        while (size < 2 && !closed) wait();
        if (closed) return -1;
        int count = Math.min(max, size) & ~1;
        int first = Math.min(count, ring.length - head);
        System.arraycopy(ring, head, out, 0, first);
        System.arraycopy(ring, 0, out, first, count - first);
        head = (head + count) % ring.length;
        size -= count;
        windowMin = Math.min(windowMin, size);
        return count;
    }

    private void drop(int count) {
        count &= ~1;
        if (count <= 0) return;
        head = (head + count) % ring.length;
        size -= count;
        dropped += count;
        drops++;
        windowMin = Math.min(windowMin, size);
    }

    synchronized void close() {
        closed = true;
        notifyAll();
    }

    synchronized int level() { return size; }
    synchronized int peak() { return peak; }
    synchronized long received() { return received; }
    synchronized long dropped() { return dropped; }
    synchronized int drops() { return drops; }
}
