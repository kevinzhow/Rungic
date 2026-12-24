// SPDX-License-Identifier: MIT
package android.telephony;

/** The framework's PreciseCallState, a system API the SDK's android.jar leaves out: declared here so
 * that javac can check com.rungic.telephony.ShellCalls, which receives it. Compile-time only
 * (build-apk.sh: -sourcepath stubs -implicit:none), never in the APK: the phone's own class is used. */
public final class PreciseCallState {
    public int getRingingCallState() { throw new RuntimeException("Stub!"); }
    public int getForegroundCallState() { throw new RuntimeException("Stub!"); }
    public int getBackgroundCallState() { throw new RuntimeException("Stub!"); }
}
