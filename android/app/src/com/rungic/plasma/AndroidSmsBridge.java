package com.rungic.plasma;

import android.Manifest;
import android.app.Activity;
import android.content.ContentValues;
import android.content.Context;
import android.app.PendingIntent;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.provider.ContactsContract;
import android.provider.Telephony;
import android.telephony.SmsManager;
import android.telephony.SubscriptionManager;
import android.telephony.SubscriptionInfo;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.ArrayList;

/** Text messages through Android's SIM for the Linux side (op sms): send, list, and marking received
 * ones read. Android keeps the messages (the system SMS provider; a message sent here is saved to
 * its sent box). SEND_SMS and READ_SMS are checked against the backend identity, never a foreground
 * Activity. Answered on its own thread: a send waits for the radio's result. */
final class AndroidSmsBridge {
    static final int MAX_TEXT=SmsState.MAX_TEXT;
    private static final long SENT_WAIT_MS=45000, DELIVERED_WAIT_MS=15000;
    /** Names from the phone's contacts, per address: a minute, so a contact saved meanwhile shows soon. */
    private final ContactNames contacts=new ContactNames(60000,512);
    private final Context context;
    private final AndroidNetworkBridge root;
    AndroidSmsBridge(Context context,AndroidNetworkBridge root) { this.context=context;this.root=root; }

    private void grant(String permission) throws Exception {
        if(context.checkSelfPermission(permission)!=PackageManager.PERMISSION_GRANTED)
            root.rootShell("/system/bin/pm grant "+context.getPackageName()+" "+permission,10000);
        if(context.checkSelfPermission(permission)!=PackageManager.PERMISSION_GRANTED)
            throw new SecurityException("Android did not grant "+permission);
    }

    JSONObject handle(JSONObject request) throws Exception {
        String action=request.optString("action");
        if(action.equals("send"))return send(request);
        if(action.equals("list"))return list(request);
        if(action.equals("read"))return read(request);
        throw new IllegalArgumentException("Unknown sms action");
    }

    private static String result(int code) {
        switch(code) {
            case Activity.RESULT_OK: return "sent";
            case SmsManager.RESULT_ERROR_NO_SERVICE: return "no-service";
            case SmsManager.RESULT_ERROR_RADIO_OFF: return "radio-off";
            case SmsManager.RESULT_ERROR_NULL_PDU: return "null-pdu";
            case SmsManager.RESULT_ERROR_LIMIT_EXCEEDED: return "limit-exceeded";
            case SmsManager.RESULT_ERROR_SHORT_CODE_NOT_ALLOWED: return "short-code-not-allowed";
            case SmsManager.RESULT_ERROR_SHORT_CODE_NEVER_ALLOWED: return "short-code-never-allowed";
            default: return "error-"+code;
        }
    }

    private JSONObject send(JSONObject request) throws Exception {
        String to=SmsState.number(request.getString("to"));
        String text=request.getString("text");
        SmsState.text(text);
        grant(Manifest.permission.SEND_SMS);
        grant(Manifest.permission.READ_PHONE_STATE);
        List<SubscriptionInfo> active=context.getSystemService(SubscriptionManager.class).getActiveSubscriptionInfoList();
        int subscription=request.optInt("subscription",SubscriptionManager.getDefaultSmsSubscriptionId());
        if(!request.has("subscription") && subscription<0 && active!=null && active.size()==1)
            subscription=active.get(0).getSubscriptionId();
        boolean found=false;
        if(active!=null)for(SubscriptionInfo sim:active)if(sim.getSubscriptionId()==subscription)found=true;
        if(!found)throw new IllegalStateException("No active default SMS SIM; select an active subscription");
        SmsManager sms=context.getSystemService(SmsManager.class).createForSubscriptionId(subscription);
        ArrayList<String> parts=sms.divideMessage(text);
        try(SmsCallbacks callbacks=new SmsCallbacks(parts.size())) {
            SmsState state=callbacks.state;
            ArrayList<PendingIntent> sentIntents=callbacks.sentIntents, deliveredIntents=callbacks.deliveredIntents;
            long started=System.currentTimeMillis();
            if(parts.size()==1)sms.sendTextMessage(to,null,text,sentIntents.get(0),deliveredIntents.get(0));
            else sms.sendMultipartTextMessage(to,null,parts,sentIntents,deliveredIntents);
            callbacks.awaitSent(SENT_WAIT_MS);
            long sentAt=System.currentTimeMillis();
            JSONObject reply=new JSONObject().put("parts",parts.size()).put("submittedAt",started)
                    .put("subscription",subscription).put("sentParts",state.sentParts()).put("status",state.status());
            if(state.status().equals("failed"))return reply.put("error",result(state.error()));
            if(state.status().equals("pending"))return reply.put("error","Radio result unknown; do not resend automatically");
            callbacks.awaitDelivered(DELIVERED_WAIT_MS);
            return reply.put("sentAt",sentAt).put("delivery",state.delivery())
                    .put("delivered",state.delivery().equals("delivered"));
        }
    }

    /** Messages of the SMS provider, newest first: {"box":"inbox"|"sent"|"all","from":"<number>","since":<ms>,"limit":<n>}.
     * Each carries the SIM it came in or went out on: its subscription id (the provider's sub_id),
     * -1 when Android did not record one; and `contact`, the name the phone's contacts give its
     * address, when they give one (ContactNames: one PhoneLookup per address a minute, none without
     * READ_CONTACTS). */
    private JSONObject list(JSONObject request) throws Exception {
        grant(Manifest.permission.READ_SMS);
        String box=request.optString("box","inbox");
        Uri uri;
        switch(box) {
            case "inbox": uri=Telephony.Sms.Inbox.CONTENT_URI;break;
            case "sent": uri=Telephony.Sms.Sent.CONTENT_URI;break;
            case "all": uri=Telephony.Sms.CONTENT_URI;break;
            default: throw new IllegalArgumentException("Unknown box");
        }
        int limit=Math.max(1,Math.min(100,request.optInt("limit",20)));
        StringBuilder where=new StringBuilder();
        ArrayList<String> args=new ArrayList<>();
        if(request.has("since") && request.getLong("since")<0)throw new IllegalArgumentException("Invalid since timestamp");
        if(request.has("since")) { where.append(Telephony.Sms.DATE+">=?");args.add(Long.toString(request.getLong("since"))); }
        String from=request.optString("from","");
        // Android stores the number as the network gave it (with or without +86): compare the
        // digits' end here rather than with SQL functions the provider may not accept.
        if(!from.isEmpty())SmsState.number(from);
        JSONArray messages=new JSONArray();
        SmsState.Scan scan=new SmsState.Scan(limit);
        boolean named=context.checkSelfPermission(Manifest.permission.READ_CONTACTS)==PackageManager.PERMISSION_GRANTED;
        try(PhoneBook book=new PhoneBook();SystemProvider provider=new SystemProvider(context,"sms");Cursor c=provider.query(uri,
                new String[]{Telephony.Sms._ID,Telephony.Sms.ADDRESS,Telephony.Sms.BODY,Telephony.Sms.DATE,Telephony.Sms.TYPE,Telephony.Sms.READ,
                        Telephony.Sms.SUBSCRIPTION_ID},
                where.length()==0?null:where.toString(),args.toArray(new String[0]),Telephony.Sms.DATE+" DESC")) {
            if(c==null)throw new IllegalStateException("SMS provider unavailable");
            while(c.moveToNext()) {
                boolean include=scan.accept(from.isEmpty() || SmsState.sameNumber(from,c.getString(1)));
                if(scan.stopped)break;
                if(!include)continue;
                int type=c.getInt(4);
                JSONObject message=new JSONObject().put("id",c.getLong(0)).put("address",c.getString(1)).put("text",c.getString(2))
                        .put("date",c.getLong(3)).put("box",type==Telephony.Sms.MESSAGE_TYPE_SENT?"sent":type==Telephony.Sms.MESSAGE_TYPE_INBOX?"inbox":"other")
                        .put("read",c.getInt(5)!=0).put("subscription",c.isNull(6)?-1:c.getInt(6));
                if(named)message.putOpt("contact",contacts.name(c.getString(1),System.currentTimeMillis(),book));
                messages.put(message);
            }
        }
        return new JSONObject().put("messages",messages).put("truncated",scan.truncated);
    }

    /** The contacts provider for one list, opened at the first address the cache does not know (and
     * not tried again in that list when it cannot be opened). */
    private final class PhoneBook implements ContactNames.Lookup,AutoCloseable {
        private SystemProvider provider;
        private boolean unavailable;
        @Override public String find(String number) throws Exception {
            if(unavailable)return null;
            if(provider==null)try { provider=new SystemProvider(context,ContactsContract.AUTHORITY); }
                catch(Exception e) { unavailable=true;throw e; }
            Uri lookup=Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI,Uri.encode(number));
            try(Cursor c=provider.query(lookup,new String[]{ContactsContract.PhoneLookup.DISPLAY_NAME},null,null,null)) {
                return c!=null && c.moveToFirst()?c.getString(0):null;
            }
        }
        @Override public void close() throws Exception { if(provider!=null)provider.close(); }
    }

    /** Marks received messages read, as the messaging app does when its conversation is opened:
     * {"ids":[<list's id>...]}, 1 to 100. Only inbox rows still unread change (read and seen become
     * 1); other ids are left alone. The provider drops a write without an error when the writer's
     * WRITE_SMS app-op is not allowed (only the default SMS app's is, and on Android 15+ root's), so
     * the rows are read back: any still unread is an error, never a success. */
    private JSONObject read(JSONObject request) throws Exception {
        grant(Manifest.permission.READ_SMS);
        JSONArray given=request.getJSONArray("ids");
        long[] ids=new long[given.length()];
        for(int i=0;i<ids.length;i++)ids[i]=given.getLong(i);
        String[] args=SmsState.readArgs(ids);
        String where=Telephony.Sms._ID+" IN ("+String.join(",",java.util.Collections.nCopies(args.length,"?"))+") AND "
                +Telephony.Sms.READ+"=0 AND "+Telephony.Sms.TYPE+"="+Telephony.Sms.MESSAGE_TYPE_INBOX;
        ContentValues values=new ContentValues();
        values.put(Telephony.Sms.READ,1);
        values.put(Telephony.Sms.SEEN,1);
        try(SystemProvider provider=new SystemProvider(context,"sms")) {
            int changed=provider.update(Telephony.Sms.CONTENT_URI,values,where,args);
            try(Cursor c=provider.query(Telephony.Sms.CONTENT_URI,new String[]{Telephony.Sms._ID},where,args,null)) {
                if(c==null)throw new IllegalStateException("SMS provider unavailable");
                if(c.getCount()>0)throw new IllegalStateException("Android did not mark "+c.getCount()+" messages read");
            }
            return new JSONObject().put("read",changed);
        }
    }
}
