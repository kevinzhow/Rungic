package com.rungic.shareprobe.clock;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.os.Bundle;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;

/**
 * Probe only: every frame shows the wall clock (System.currentTimeMillis at draw) as a barcode the
 * computer reads back from the decoded video, and a block that flips black/white on each touch down
 * (the input loop). Layout in screen pixels (1080 wide): start bits + 32 bits of the time in ms
 * (mod 2^32), 30 px each from x = 30, at y 200-300; the same bits inverted at y 300-400 (check);
 * the block at y 450-950, which also flips on each key down (key and text injection). Redrawn on
 * every vsync, so the encoder always has new frames. The extra int "noise" draws that many random
 * coloured rectangles below y 1200 on every frame: content the encoder cannot compress (bit rate).
 */
public final class ClockActivity extends Activity {
    static final int X0 = 30, BIT = 30, ROW1 = 200, ROW2 = 300, ROW_END = 400, BLOCK_TOP = 450, BLOCK_END = 950;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        Clock clock = new Clock(this, getIntent().getIntExtra("noise", 0));
        setContentView(clock);
        clock.requestFocus();
    }

    static final class Clock extends View {
        private final Paint paint = new Paint();
        private boolean flipped;
        private long frames;
        private final int noise;
        private final java.util.Random random = new java.util.Random();

        Clock(Context context, int noise) {
            super(context);
            this.noise = noise;
            setFocusable(true);
            setFocusableInTouchMode(true);
            paint.setTextSize(64);
            paint.setAntiAlias(false);
        }

        @Override public boolean onTouchEvent(MotionEvent e) {
            if (e.getActionMasked() == MotionEvent.ACTION_DOWN) {
                flipped = !flipped;
                invalidate();
            }
            return true;
        }

        @Override public boolean onKeyDown(int keyCode, android.view.KeyEvent e) {
            if (keyCode == android.view.KeyEvent.KEYCODE_BACK) {
                return super.onKeyDown(keyCode, e);
            }
            flipped = !flipped;
            invalidate();
            return true;
        }

        @Override protected void onDraw(Canvas canvas) {
            long now = System.currentTimeMillis();
            frames++;
            canvas.drawColor(Color.rgb(128, 128, 128));
            long bits = (0b10L << 32) | (now & 0xffffffffL);      // start bits 1,0 then 32 bits
            for (int i = 0; i < 34; i++) {
                boolean one = ((bits >> (33 - i)) & 1) == 1;
                paint.setColor(one ? Color.WHITE : Color.BLACK);
                canvas.drawRect(X0 + i * BIT, ROW1, X0 + (i + 1) * BIT, ROW2, paint);
                paint.setColor(one ? Color.BLACK : Color.WHITE);
                canvas.drawRect(X0 + i * BIT, ROW2, X0 + (i + 1) * BIT, ROW_END, paint);
            }
            paint.setColor(flipped ? Color.WHITE : Color.BLACK);
            canvas.drawRect(0, BLOCK_TOP, getWidth(), BLOCK_END, paint);
            for (int i = 0; i < noise; i++) {
                paint.setColor(0xff000000 | random.nextInt(0x1000000));
                int x = random.nextInt(getWidth()), y = 1200 + random.nextInt(Math.max(1, getHeight() - 1200));
                canvas.drawRect(x, y, x + 20 + random.nextInt(120), y + 20 + random.nextInt(120), paint);
            }
            paint.setColor(Color.BLACK);
            canvas.drawText(String.format("%tT.%03d  frame %d", now, now % 1000, frames), 40, 1100, paint);
            postInvalidateOnAnimation();
        }
    }
}
