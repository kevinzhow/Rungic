// SPDX-License-Identifier: MIT
package com.rungic.plasma;

/** Display 0 while a computer views Android's screen (docs/124 §9): what to do when it is not on.
 *
 * Android can leave display 0 OFF while the phone is awake: after a call, the dialer's proximity wake
 * lock is released "wait for no proximity", and a proximity sensor that keeps reading near keeps the
 * display off (G100, 2026-12-22: OFF from before 15:25 to 15:56 local, wakefulness Awake). Nothing is
 * composed then: the mirror shows its last frame and input is not dispatched. KEYCODE_WAKEUP and
 * `cmd power wakeup` do nothing (the phone is awake); the power key does: with the display off
 * because of proximity, Android ignores the sensor until it changes and turns the display on, it
 * does not go to sleep. So the power key is pressed only in that case, never on a display that is on
 * or off for a reason this cannot tell, and never during a call (the phone may be at someone's ear:
 * that is what the proximity sensor is for). */
final class DisplayPower {
    enum Action { NONE, WAKE_UP, POWER_KEY, UNKNOWN }

    // android.view.Display.STATE_*
    static final int STATE_ON=2, STATE_VR=5, STATE_ON_SUSPEND=6;

    private DisplayPower() {}

    static boolean on(int displayState) {
        return displayState==STATE_ON || displayState==STATE_VR || displayState==STATE_ON_SUSPEND;
    }

    static Action action(boolean interactive,boolean displayOn,boolean offForProximity,boolean inCall) {
        if(!interactive)return Action.WAKE_UP;               // asleep (or dozing): an ordinary wake-up
        if(displayOn)return Action.NONE;
        return offForProximity && !inCall?Action.POWER_KEY:Action.UNKNOWN;
    }

    /** `dumpsys display` (or the lines of it with DisplayPowerProximityStateController:, mDisplayId= and
     * mScreenOffBecauseOfProximity=): whether display [displayId] is off because of the proximity
     * sensor. Each controller's block names its display first, then the flag. */
    static boolean offForProximity(String dumpsys,int displayId) {
        boolean inBlock=false;
        int id=Integer.MIN_VALUE;
        for(String raw:dumpsys.split("\n")) {
            String line=raw.trim();
            if(line.startsWith("DisplayPowerProximityStateController:")) {
                inBlock=true;
                id=Integer.MIN_VALUE;
            } else if(inBlock && id==Integer.MIN_VALUE && line.startsWith("mDisplayId=")) {
                try { id=Integer.parseInt(line.substring("mDisplayId=".length()).trim()); }
                catch(NumberFormatException e) { inBlock=false; }
            } else if(inBlock && line.startsWith("mScreenOffBecauseOfProximity=")) {
                if(id==displayId)return line.endsWith("=true");
                inBlock=false;
            }
        }
        return false;
    }
}
