package com.rungic.telephony;

/** A DTMF digit as call-uplink audio (Dtmf), what the call backend as Android shell plays for
 * `dtmf`: a Goertzel detector, as a receiver uses, finds exactly the digit's two frequencies. */
public final class DtmfTest {
    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    static final int[] FREQUENCIES = {697, 770, 852, 941, 1209, 1336, 1477, 1633};

    static double[] samples(byte[] pcm) {
        double[] x = new double[pcm.length / 2];
        for (int i = 0; i < x.length; i++) x[i] = (short) ((pcm[2 * i] & 255) | (pcm[2 * i + 1] << 8)) / 32768.0;
        return x;
    }

    /** Goertzel power at `frequency` over x[from, to). */
    static double power(double[] x, int from, int to, int rate, double frequency) {
        double k = 2 * Math.cos(2 * Math.PI * frequency / rate), s1 = 0, s2 = 0;
        for (int i = from; i < to; i++) { double s = x[i] + k * s1 - s2; s2 = s1; s1 = s; }
        return s1 * s1 + s2 * s2 - k * s1 * s2;
    }

    /** The digit a receiver hears: the strongest low and high frequency, each at least 10 times
     * (10 dB) the next in its group; '?' otherwise. */
    static char detect(double[] x, int from, int to, int rate) {
        double[] p = new double[FREQUENCIES.length];
        for (int i = 0; i < p.length; i++) p[i] = power(x, from, to, rate, FREQUENCIES[i]);
        int low = strongest(p, 0, 4), high = strongest(p, 4, 8);
        if (low < 0 || high < 0 || high == 7) return '?';
        return "123456789*0#".charAt(low * 3 + high - 4);
    }

    static int strongest(double[] p, int from, int to) {
        int best = from;
        for (int i = from; i < to; i++) if (p[i] > p[best]) best = i;
        for (int i = from; i < to; i++) if (i != best && p[i] * 10 > p[best]) return -1;
        return best;
    }

    // covers: desktop.rungic-link-nonroot/E3
    public static void main(String[] args) {
        for (int rate : new int[]{24000, 16000, 8000}) {
            for (char digit : "0123456789*#".toCharArray()) {
                byte[] pcm = Dtmf.pcm(digit, rate);
                double[] x = samples(pcm);
                check(x.length == rate * 180 / 1000, digit + ": 180 ms at " + rate + " Hz, not " + x.length + " samples");
                int edge = rate * 10 / 1000;
                check(detect(x, edge, x.length - edge, rate) == digit, digit + " at " + rate + " Hz is heard as "
                        + detect(x, edge, x.length - edge, rate));
                double peak = 0;
                for (double v : x) peak = Math.max(peak, Math.abs(v));
                check(peak > 0.3 && peak < 0.46, digit + ": peak " + peak + " (both tones, below full scale)");
                check(Math.abs(x[0]) < 0.01 && Math.abs(x[x.length - 1]) < 0.01, digit + ": starts and ends at silence");
                double lowPower = power(x, edge, x.length - edge, rate, Dtmf.LOW["123456789*0#".indexOf(digit) / 3]);
                double highPower = power(x, edge, x.length - edge, rate, Dtmf.HIGH["123456789*0#".indexOf(digit) % 3]);
                check(highPower > lowPower, digit + ": the high tone is the louder (twist)");
            }
        }
        for (char wrong : "AD+ x".toCharArray()) {
            try {
                Dtmf.pcm(wrong, 24000);
                throw new AssertionError("'" + wrong + "' is no DTMF digit");
            } catch (IllegalArgumentException expected) {
                check("invalid-dtmf".equals(expected.getMessage()), "the error InCallBridge gives");
            }
        }
        System.out.println("DtmfTest: ok");
    }
}
