// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.content.ContentProviderClient;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.Binder;
import android.os.Bundle;
import android.os.IBinder;

/** A content provider for an app_process: Android's own (the SMS provider, the contacts provider) for
 * the device backend, Rungic 助手's for the launcher's token (docs/126 §10). app_process has no AMS
 * application record: acquire only that provider via the framework's external-provider API, with a
 * bounded token lifetime (as root, and as Android shell without root:
 * ACCESS_CONTENT_PROVIDERS_EXTERNALLY, docs/126). No Binder transaction numbers. The writes are
 * AndroidSmsBridge's read flag and the launcher's call. */
public final class SystemProvider implements AutoCloseable {
    private final ContentResolver resolver;
    private final String authority;
    private ContentProviderClient client;
    private Object manager;
    private IBinder token;
    public SystemProvider(Context context,String authority) throws Exception {
        resolver=context.getContentResolver();
        this.authority=authority;
        int uid=android.os.Process.myUid();
        if(uid!=0 && uid!=com.rungic.services.ServiceMode.SHELL_UID)return;     // the app: its own resolver
        manager=Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null);
        token=new Binder();
        try {
            Object holder=manager.getClass().getMethod("getContentProviderExternal",String.class,int.class,IBinder.class,String.class)
                    .invoke(manager,authority,0,token,"rungic-device-"+authority);
            if(holder==null)throw new IllegalStateException("Provider "+authority+" unavailable");
            Object provider=holder.getClass().getField("provider").get(holder);
            Class<?> type=Class.forName("android.content.IContentProvider");
            client=ContentProviderClient.class.getConstructor(ContentResolver.class,type,boolean.class)
                    .newInstance(resolver,provider,false);
        } catch(Exception e) { close();throw e; }
    }
    Cursor query(Uri uri,String[] columns,String selection,String[] args,String order) throws Exception {
        return client==null?resolver.query(uri,columns,selection,args,order):client.query(uri,columns,selection,args,order);
    }
    int update(Uri uri,ContentValues values,String selection,String[] args) throws Exception {
        return client==null?resolver.update(uri,values,selection,args):client.update(uri,values,selection,args);
    }
    /** The provider's call(); the authority named, as the provider checks it. */
    public Bundle call(String method,String arg,Bundle extras) throws Exception {
        return client==null?resolver.call(authority,method,arg,extras):client.call(authority,method,arg,extras);
    }
    @Override public void close() throws Exception {
        try {if(client!=null) {client.close();client=null;}}
        finally {
            if(token!=null) {
                IBinder acquired=token;token=null;
                manager.getClass().getMethod("removeContentProviderExternal",String.class,IBinder.class)
                        .invoke(manager,authority,acquired);
            }
        }
    }
}
