// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import com.rungic.services.Endpoint;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.TimeUnit;

/** A paired computer's files in the phone's shared storage (Rungic Link rl-file/1, docs/124 §7.4).
 * Reading (a directory, a file) is root reading /data/media/0: read-only, no ownership or label to
 * get wrong. Writing is Android shell (su 2000, as the screen server runs) through
 * /storage/emulated/0, so MediaProvider sees a normal file: `cat >` into Download, or `pm install
 * -S` reading the APK from its standard input. That is what adb push and adb install do. Never logs
 * a name, path or content. A backend that is shell itself (no root, docs/126) does both as shell. */
final class SharedFiles {
    private static final boolean AS_SHELL=android.os.Process.myUid()==com.rungic.services.ServiceMode.SHELL_UID;
    /** Where reads go: the backing directory as root, shell's view of it as shell. */
    private static final String READ_BASE=AS_SHELL?SharedPaths.SHELL:SharedPaths.BACKING;
    static final int LIST_MAX=2000;
    static final long SIZE_MAX=16L<<30;
    private static final long INSTALL_WAIT_S=300,WRITE_WAIT_S=60;

    /** files-list {path}: one level, directories first, then by name. */
    JSONObject list(JSONObject request) throws Exception {
        String relative=SharedPaths.relative(request.optString("path",""));
        File dir=SharedPaths.backing(relative,READ_BASE);
        File[] found=dir.listFiles();
        if(!dir.isDirectory() || found==null)throw new IllegalArgumentException("not_found: no such folder");
        Arrays.sort(found,(a,b)->a.isDirectory()!=b.isDirectory()?(a.isDirectory()?-1:1)
                :a.getName().compareToIgnoreCase(b.getName()));
        JSONArray entries=new JSONArray();
        for(int i=0;i<found.length && i<LIST_MAX;i++) {
            File f=found[i];
            boolean folder=f.isDirectory();
            entries.put(new JSONObject().put("name",f.getName()).put("dir",folder)
                    .put("size",folder?0:f.length()).put("mtime",f.lastModified()));
        }
        return new JSONObject().put("path",relative).put("entries",entries).put("truncated",found.length>LIST_MAX);
    }

    /** files-read {path}: a header line {ok, name, size}, then exactly size bytes. */
    void read(Endpoint.Client socket,JSONObject request) throws Exception {
        OutputStream out=socket.getOutputStream();
        File file;
        try {
            String relative=SharedPaths.relative(request.optString("path",""));
            if(relative.isEmpty())throw new IllegalArgumentException("invalid: a file path is needed");
            file=SharedPaths.backing(relative,READ_BASE);
            if(!file.isFile())throw new IllegalArgumentException("not_found: no such file");
        } catch(IllegalArgumentException e) {
            reply(out,new JSONObject().put("error",e.getMessage()));
            return;
        }
        try(InputStream in=new FileInputStream(file)) {
            long size=file.length();
            reply(out,new JSONObject().put("ok",true).put("name",file.getName()).put("size",size));
            byte[] buffer=new byte[1<<16];
            long left=size;
            while(left>0) {
                int n=in.read(buffer,0,(int)Math.min(buffer.length,left));
                if(n<0)break;                       // shrank while read: the computer sees it short
                out.write(buffer,0,n);left-=n;
            }
            out.flush();
        }
    }

    /** files-write {name, size, target}: `size` bytes follow the request. target download: a new
     * file in Download (never overwriting); install: an APK through pm. Then one result line. */
    void write(Endpoint.Client socket,JSONObject request) throws Exception {
        OutputStream out=socket.getOutputStream();
        String target=request.optString("target","download");
        long size=request.optLong("size",-1);
        String name=SharedPaths.fileName(request.optString("name"));
        if(size<0 || size>SIZE_MAX || !(target.equals("download") || target.equals("install"))
                || (target.equals("install") && !name.toLowerCase(java.util.Locale.ROOT).endsWith(".apk"))) {
            reply(out,new JSONObject().put("error","invalid: bad file request"));
            return;
        }
        String destination=null,command;
        if(target.equals("install")) {
            command="pm install -r -t -S "+size;
        } else {
            File folder=SharedPaths.backing("Download",READ_BASE);
            name=SharedPaths.unique(folder,name);
            destination=SharedPaths.SHELL+"/Download/"+name;
            command="mkdir -p "+SharedPaths.quote(SharedPaths.SHELL+"/Download")+" && cat > "+SharedPaths.quote(destination);
        }
        socket.setSoTimeout(60000);
        Process process=shell(command);
        Thread drain=null;
        ByteArrayOutputStream said=new ByteArrayOutputStream();
        drain=new Thread(()->{
            byte[] b=new byte[4096];int n;
            try(InputStream in=process.getInputStream()) {
                while((n=in.read(b))>0)if(said.size()<8192)said.write(b,0,n);
            } catch(IOException ignored) {}
        },"files-write-output");
        drain.start();
        boolean whole=false;
        try(OutputStream stdin=process.getOutputStream()) {
            InputStream in=socket.getInputStream();
            byte[] buffer=new byte[1<<16];
            long left=size;
            while(left>0) {
                int n=in.read(buffer,0,(int)Math.min(buffer.length,left));
                if(n<0)break;
                stdin.write(buffer,0,n);left-=n;
            }
            whole=left==0;
        } catch(IOException e) {
            whole=false;
        }
        if(!whole) {                                // the computer went away: drop what came
            process.destroy();
            if(destination!=null)shell("rm -f "+SharedPaths.quote(destination)).waitFor(10,TimeUnit.SECONDS);
            return;
        }
        boolean ended=process.waitFor(target.equals("install")?INSTALL_WAIT_S:WRITE_WAIT_S,TimeUnit.SECONDS);
        drain.join(2000);
        String output=said.toString("UTF-8").trim();
        if(!ended) {
            process.destroy();
            reply(out,new JSONObject().put("error","timed out"));
        } else if(target.equals("install")) {
            reply(out,output.contains("Success")?new JSONObject().put("ok",true).put("message","Success")
                    :new JSONObject().put("error",output.isEmpty()?"pm install failed":output));
        } else if(process.exitValue()==0) {
            reply(out,new JSONObject().put("ok",true).put("path","Download/"+name));
        } else {
            if(destination!=null)shell("rm -f "+SharedPaths.quote(destination)).waitFor(10,TimeUnit.SECONDS);
            reply(out,new JSONObject().put("error",output.isEmpty()?"the file was not written":output));
        }
    }

    private static Process shell(String command) throws IOException {
        ProcessBuilder builder=AS_SHELL?new ProcessBuilder("/system/bin/sh","-c",command):new ProcessBuilder(RootShell.su(),"2000","-c",command);
        builder.environment().remove("LD_PRELOAD");builder.environment().remove("LD_LIBRARY_PATH");
        return builder.redirectErrorStream(true).start();
    }

    private static void reply(OutputStream out,JSONObject reply) throws IOException {
        out.write((reply.toString()+"\n").getBytes(StandardCharsets.UTF_8));
        out.flush();
    }
}
