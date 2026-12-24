// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.content.AttributionSource;
import android.content.Context;
import android.content.ContextWrapper;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

/** A real framework package context for a root process, unrelated to the desktop app's UID.
 * Framework/AppOps attribution names an existing framework package and the actual UID 0. */
public final class DeviceContext {
    private static final String SHELL="com.android.shell";
    private DeviceContext() {}
    public static Context create() throws Exception {
        Class<?> at=Class.forName("android.app.ActivityThread");
        Context system=(Context)at.getMethod("getSystemContext").invoke(at.getMethod("systemMain").invoke(null));
        return wrap(system.createPackageContext(SHELL,Context.CONTEXT_IGNORE_SECURITY));
    }

    /** The context of a service run as Android shell (docs/126 §2), scrcpy's Workarounds plus one
     * step. The process reports com.android.shell before its first Context is made: framework
     * objects built without a Context (AudioRecord, AudioTrack) name ActivityThread's package, and
     * audioserver refuses uid 2000 under any other. The context is an app context of
     * com.android.shell: one made from the system context keeps the system context's package for
     * AppOps ("Package android does not belong to 2000", TelephonyRegistry, X70 2026-12-23).
     * A system thread (isSystem) as systemMain makes it: app processes read caches that the
     * system shares with them at bind time (SystemFeaturesCache), which app_process has not. */
    public static Context shell() throws Exception {
        Class<?> at=Class.forName("android.app.ActivityThread");
        Object thread=construct(at,new Class<?>[0]);
        field(at,"sCurrentActivityThread").set(null,thread);
        field(at,"mSystemThread").setBoolean(thread,true);
        Class<?> controller=Class.forName("android.app.ConfigurationController");   // displays need it (API 31+)
        field(at,"mConfigurationController").set(thread,
                construct(controller,new Class<?>[]{Class.forName("android.app.ActivityThreadInternal")},thread));
        Class<?> bound=Class.forName("android.app.ActivityThread$AppBindData");
        Object data=construct(bound,new Class<?>[0]);
        android.content.pm.ApplicationInfo info=new android.content.pm.ApplicationInfo();
        info.packageName=SHELL;
        field(bound,"appInfo").set(data,info);
        field(at,"mBoundApplication").set(thread,data);
        Context system=(Context)at.getMethod("getSystemContext").invoke(thread);
        Class<?> impl=Class.forName("android.app.ContextImpl");
        Object apk=field(impl,"mPackageInfo").get(system.createPackageContext(SHELL,Context.CONTEXT_IGNORE_SECURITY));
        Method app=impl.getDeclaredMethod("createAppContext",at,Class.forName("android.app.LoadedApk"),String.class);
        app.setAccessible(true);
        Context context=wrap((Context)app.invoke(null,thread,apk,SHELL));
        android.app.Application application=new android.app.Application();
        field(ContextWrapper.class,"mBase").set(application,context);
        field(at,"mInitialApplication").set(thread,application);
        primeWindowManager();
        return context;
    }

    /** WindowManagerGlobal keeps the window manager, then (Android 17) reads the animator scale from
     * the memory the system shares with app processes, which app_process has not, and throws
     * IllegalStateException; from then on it answers from what it kept. Once, before anything else
     * asks it (KeyguardManager, displays). Nothing here draws, so the scale does not matter. */
    public static void primeWindowManager() throws Exception {
        try {
            Class.forName("android.view.WindowManagerGlobal").getMethod("getWindowManagerService").invoke(null);
        } catch(InvocationTargetException e) {
            if(!(e.getCause() instanceof IllegalStateException))throw e;
        }
    }

    private static Context wrap(Context shell) {
        return new ContextWrapper(shell) {
            @Override public String getOpPackageName() { return SHELL; }
            @Override public Context getApplicationContext() { return this; }
            @Override public AttributionSource getAttributionSource() {
                return new AttributionSource.Builder(android.os.Process.myUid()).setPackageName(SHELL).build();
            }
        };
    }

    private static Object construct(Class<?> type,Class<?>[] parameters,Object... args) throws Exception {
        Constructor<?> constructor=type.getDeclaredConstructor(parameters);
        constructor.setAccessible(true);
        return constructor.newInstance(args);
    }

    private static Field field(Class<?> type,String name) throws Exception {
        Field field=type.getDeclaredField(name);
        field.setAccessible(true);
        return field;
    }
}
