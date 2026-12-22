// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

/** Paths and names in the phone's shared storage for a paired computer's files (docs/124 §7.4).
 * Requests name a path relative to /storage/emulated/0; the device backend reads the same file
 * as root under BACKING and writes as Android shell under SHELL. Pure Java: tested off the phone. */
final class SharedPaths {
    private SharedPaths() {}

    static final String BACKING="/data/media/0";
    static final String SHELL="/storage/emulated/0";
    static final int NAME_BYTES=200;

    /** The canonical relative form: no leading or trailing '/', no empty, '.' or '..' segments,
     * no NUL, not under Android/data or Android/obb (shell cannot go there either). An empty
     * string is the root. Failures start with "invalid:" (the gateway keeps that code). */
    static String relative(String path) {
        if(path==null || path.indexOf('\0')>=0)throw new IllegalArgumentException("invalid: bad path");
        StringBuilder out=new StringBuilder();
        String[] parts=path.split("/");
        int kept=0;String first=null;
        for(String part:parts) {
            if(part.isEmpty())continue;
            if(part.equals(".") || part.equals(".."))throw new IllegalArgumentException("invalid: path leaves the shared storage");
            if(kept==1 && first.equalsIgnoreCase("Android") && (part.equalsIgnoreCase("data") || part.equalsIgnoreCase("obb")))
                throw new IllegalArgumentException("invalid: Android/data and Android/obb are not shared");
            if(kept==0)first=part;
            if(kept>0)out.append('/');
            out.append(part);kept++;
        }
        return out.toString();
    }

    /** The backing file of a relative path, refusing one whose real location (symbolic links
     * followed) is outside BACKING. */
    static File backing(String relative,String base) throws IOException {
        File root=new File(base).getCanonicalFile();
        File file=relative.isEmpty()?root:new File(root,relative);
        File real=file.getCanonicalFile();
        if(!real.equals(root) && !real.getPath().startsWith(root.getPath()+File.separator))
            throw new IllegalArgumentException("invalid: path leaves the shared storage");
        return file;
    }

    /** A dropped file's name as it may be stored: its last segment, no control characters, not
     * hidden (no leading dots), at most NAME_BYTES bytes of UTF-8 (keeping the extension). */
    static String fileName(String name) {
        if(name==null)name="";
        int slash=Math.max(name.lastIndexOf('/'),name.lastIndexOf('\\'));
        name=name.substring(slash+1);
        StringBuilder clean=new StringBuilder();
        for(int i=0;i<name.length();i++) {
            char c=name.charAt(i);
            if(c<0x20 || c==0x7f)continue;
            clean.append(c);
        }
        String out=clean.toString().trim();
        while(out.startsWith("."))out=out.substring(1).trim();
        if(out.isEmpty())out="file";
        if(out.getBytes(StandardCharsets.UTF_8).length>NAME_BYTES) {
            int dot=out.lastIndexOf('.');
            String ext=dot>0 && out.length()-dot<=16?out.substring(dot):"";
            String base=dot>0 && !ext.isEmpty()?out.substring(0,dot):out;
            while(!base.isEmpty() && (base+ext).getBytes(StandardCharsets.UTF_8).length>NAME_BYTES)
                base=base.substring(0,base.offsetByCodePoints(base.length(),-1));
            out=base+ext;
        }
        return out;
    }

    /** `name`, or "base (n).ext" with the first n that is free in `dir`: nothing is overwritten. */
    static String unique(File dir,String name) {
        if(!new File(dir,name).exists())return name;
        int dot=name.lastIndexOf('.');
        String base=dot>0?name.substring(0,dot):name,ext=dot>0?name.substring(dot):"";
        for(int i=1;i<10000;i++) {
            String candidate=base+" ("+i+")"+ext;
            if(!new File(dir,candidate).exists())return candidate;
        }
        throw new IllegalStateException("No free file name");
    }

    /** One POSIX shell word. */
    static String quote(String value) {
        return "'"+value.replace("'","'\\''")+"'";
    }
}
