// SPDX-License-Identifier: MIT
package com.rungic.plasma;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/** covers: desktop.rungic-link-android/E7
 * SharedPaths: what a paired computer may name in the phone's shared storage (docs/124 §7.4). */
public final class SharedPathsTest {
    private static void check(boolean condition,String what) {
        if(!condition)throw new AssertionError(what);
    }

    private static void refused(String path) {
        try {
            SharedPaths.relative(path);
        } catch(IllegalArgumentException e) {
            check(e.getMessage().startsWith("invalid:"),"refusal keeps the invalid code: "+path);
            return;
        }
        throw new AssertionError("accepted "+path);
    }

    public static void main(String[] args) throws Exception {
        check(SharedPaths.relative("").equals(""),"the root");
        check(SharedPaths.relative("/DCIM//Camera/").equals("DCIM/Camera"),"slashes collapse");
        check(SharedPaths.relative("Android/media").equals("Android/media"),"Android/media is shared");
        for(String bad:new String[]{"..","a/../b","./a","Android/data","android/OBB/x","a\0b",null})refused(bad);

        File root=Files.createTempDirectory(new File(args[0]).toPath(),"shared").toFile();
        File outside=Files.createTempDirectory(new File(args[0]).toPath(),"outside").toFile().getAbsoluteFile();
        new File(root,"Download").mkdir();
        Files.createSymbolicLink(new File(root,"escape").toPath(),outside.toPath());
        check(SharedPaths.backing("Download",root.getPath()).getCanonicalFile().equals(new File(root,"Download").getCanonicalFile()),"inside");
        try {
            SharedPaths.backing("escape",root.getPath());
            throw new AssertionError("a link out of the storage was followed");
        } catch(IllegalArgumentException expected) {}

        check(SharedPaths.fileName("../../etc/passwd").equals("passwd"),"last segment only");
        check(SharedPaths.fileName("C:\\Users\\me\\a.txt").equals("a.txt"),"either separator");
        check(SharedPaths.fileName("..hidden").equals("hidden"),"not hidden");
        check(SharedPaths.fileName("a\nb\u0007.pdf").equals("ab.pdf"),"no control characters");
        check(SharedPaths.fileName("  ").equals("file"),"never empty");
        String longName="照片".repeat(80)+".jpeg";
        String cut=SharedPaths.fileName(longName);
        check(cut.endsWith(".jpeg") && cut.getBytes(StandardCharsets.UTF_8).length<=SharedPaths.NAME_BYTES,"cut, extension kept");

        File download=new File(root,"Download");
        check(SharedPaths.unique(download,"a.pdf").equals("a.pdf"),"free name kept");
        new File(download,"a.pdf").createNewFile();
        new File(download,"a (1).pdf").createNewFile();
        check(SharedPaths.unique(download,"a.pdf").equals("a (2).pdf"),"nothing overwritten");
        check(SharedPaths.unique(download,"README").equals("README"),"no extension");

        check(SharedPaths.quote("it's").equals("'it'\\''s'"),"one shell word");
        System.out.println("SharedPathsTest: ok");
    }
}
