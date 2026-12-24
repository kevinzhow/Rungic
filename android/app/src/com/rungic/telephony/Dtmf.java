// SPDX-License-Identifier: MIT
package com.rungic.telephony;

/** A DTMF digit as call-uplink audio, for the call backend as Android shell (docs/126 §7): without an
 * InCallService there is no Call.playDtmfTone, so the digit's two tones go into the uplink for as
 * long as InCallBridge plays one (MS). Frequencies: ITU-T Q.23. Pure Java (tests/DtmfTest). */
final class Dtmf {
    static final int MS=180;                               // InCallBridge stops the tone after 180 ms
    static final int[] LOW={697,770,852,941}, HIGH={1209,1336,1477};
    /** Each tone's peak, a fraction of full scale; the high group 2 dB above the low (Q.24 twist). */
    static final double LOW_LEVEL=0.2, HIGH_LEVEL=0.25;
    private static final String KEYS="123456789*0#";        // row by row: LOW[key/3], HIGH[key%3]
    private static final int RAMP_MS=5;                    // raised-cosine edges: no clicks
    private Dtmf() {}

    /** The digit's tone pair, MS long: 16-bit little-endian mono PCM at `rate`. */
    static byte[] pcm(char digit,int rate) {
        int key=KEYS.indexOf(digit);
        if(key<0)throw new IllegalArgumentException("invalid-dtmf");
        double low=LOW[key/3],high=HIGH[key%3];
        int n=rate*MS/1000,ramp=rate*RAMP_MS/1000;
        byte[] out=new byte[2*n];
        for(int i=0;i<n;i++) {
            double t=(double)i/rate,edge=Math.min(1.0,Math.min(i,n-1-i)/(double)ramp);
            double gain=0.5-0.5*Math.cos(Math.PI*edge);
            int sample=(int)Math.round(32767*gain*(LOW_LEVEL*Math.sin(2*Math.PI*low*t)+HIGH_LEVEL*Math.sin(2*Math.PI*high*t)));
            out[2*i]=(byte)sample;
            out[2*i+1]=(byte)(sample>>8);
        }
        return out;
    }
}
