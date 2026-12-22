// SPDX-License-Identifier: MIT
package com.rungic.plasma;

/** covers: desktop.rungic-link-android/E8
 * DisplayPower: display 0 off while the phone is awake (G100 2026-12-22, proximity) gets the power
 * key; a display that is on, or off for a reason it cannot tell, never does. */
public final class DisplayPowerTest {
    private static void check(boolean condition,String what) {
        if(!condition)throw new AssertionError(what);
    }

    // `dumpsys display | grep -E 'DisplayPowerProximityStateController:|mDisplayId=|mScreenOffBecauseOfProximity='`
    // as the G100 (Android 16) prints it, display 0 and a scrcpy virtual display; other mDisplayId= lines
    // (the logical displays, the brightness controllers) come before and after the blocks.
    private static String dumpsys(boolean display0,boolean virtual) {
        return "    mDisplayId=0\n    mDisplayId=14\n"
            +"DisplayPowerProximityStateController:\n  mDisplayId=0\n"
            +"  mScreenOffBecauseOfProximity="+display0+"\n"
            +"DisplayPowerProximityStateController:\n  mDisplayId=14\n"
            +"  mScreenOffBecauseOfProximity="+virtual+"\n"
            +"  mDisplayId=0\n  mDisplayId=0\n";
    }

    public static void main(String[] args) {
        check(DisplayPower.offForProximity(dumpsys(true,false),0),"display 0 off for proximity");
        check(!DisplayPower.offForProximity(dumpsys(false,false),0),"display 0 not off for proximity");
        check(!DisplayPower.offForProximity(dumpsys(false,true),0),"another display's flag is not display 0's");
        check(DisplayPower.offForProximity(dumpsys(false,true),14),"the virtual display's own block");
        check(!DisplayPower.offForProximity("",0),"no dumpsys: not proximity");
        check(!DisplayPower.offForProximity("DisplayPowerProximityStateController:\n  mScreenOffBecauseOfProximity=true\n",0),
                "a block without its display is nobody's");

        check(DisplayPower.on(2) && DisplayPower.on(5) && DisplayPower.on(6),"ON, VR, ON_SUSPEND are on");
        check(!DisplayPower.on(0) && !DisplayPower.on(1) && !DisplayPower.on(3) && !DisplayPower.on(4),
                "UNKNOWN, OFF, DOZE, DOZE_SUSPEND are not");

        check(DisplayPower.action(true,true,false,false)==DisplayPower.Action.NONE,"awake and on: nothing");
        check(DisplayPower.action(true,true,true,false)==DisplayPower.Action.NONE,"on: never the power key");
        check(DisplayPower.action(false,false,false,false)==DisplayPower.Action.WAKE_UP,"asleep: wake up");
        check(DisplayPower.action(false,true,false,false)==DisplayPower.Action.WAKE_UP,"dozing on: wake up, not the key");
        check(DisplayPower.action(true,false,true,false)==DisplayPower.Action.POWER_KEY,"awake, off for proximity: the key");
        check(DisplayPower.action(true,false,true,true)==DisplayPower.Action.UNKNOWN,"in a call the phone may be at an ear: no key");
        check(DisplayPower.action(true,false,false,false)==DisplayPower.Action.UNKNOWN,"awake, off for another reason: nothing pressed");
        System.out.println("DisplayPowerTest passed");
    }
}
