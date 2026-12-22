// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import android.content.ContentProviderClient;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.Binder;
import android.os.IBinder;

/** One of Android's own content providers (the SMS provider, the contacts provider) for the device
 * backend. app_process has no AMS application record: acquire only that provider via the
 * framework's external-provider API, with a bounded token lifetime. No Binder transaction numbers.
 * The one write is AndroidSmsBridge's read flag. */
final class SystemProvider implements AutoCloseable {
    private final ContentResolver resolver;
    private final String authority;
    private ContentProviderClient client;
    private Object manager;
    private IBinder token;
    SystemProvider(Context context,String authority) throws Exception {
        resolver=context.getContentResolver();
        this.authority=authority;
        if(android.os.Process.myUid()!=0)return;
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
