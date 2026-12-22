// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import java.util.LinkedHashMap;
import java.util.Map;

/** The name the phone's contacts give an SMS address, remembered per address: each address is
 * looked up at most once within the time-to-live, and at most `capacity` addresses are kept (the
 * least recently used goes first). An address that is not a phone number (a sender name such as a
 * bank's) is never looked up. No name, an empty one or a failed lookup all count as no name until
 * the entry expires. Without Android dependencies: the lookup is given. */
final class ContactNames {
    interface Lookup { String find(String number) throws Exception; }

    private static final class Entry {
        final String name;
        final long at;
        Entry(String name,long at) { this.name=name;this.at=at; }
    }

    private final long ttl;
    private final Map<String,Entry> known;

    ContactNames(long ttl,int capacity) {
        this.ttl=ttl;
        known=new LinkedHashMap<String,Entry>(16,0.75f,true) {
            @Override protected boolean removeEldestEntry(Map.Entry<String,Entry> eldest) { return size()>capacity; }
        };
    }

    /** [address]'s contact name at [now] (milliseconds), or null. */
    synchronized String name(String address,long now,Lookup lookup) {
        String number;
        try { number=SmsState.number(address); }
        catch(IllegalArgumentException notNumber) { return null; }
        Entry entry=known.get(number);
        if(entry!=null && now-entry.at<ttl)return entry.name;
        String found;
        try { found=lookup.find(number); }
        catch(Exception e) { found=null; }
        found=found==null || found.trim().isEmpty()?null:found.trim();
        known.put(number,new Entry(found,now));
        return found;
    }
}
