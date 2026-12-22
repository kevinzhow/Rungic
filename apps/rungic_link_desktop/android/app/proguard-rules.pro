# From Myoland/RemoteSurface android/app/proguard-rules.pro at ef31d89bb0802c76e6580324ec17fc170198924b,
# unchanged below: Rungic Link carries the same JNI peer (dev.kevinzhow.rdp_client.RdpTexturePlugin).

# The native bridge reaches back into this plugin by name, through JNI, so no
# Java or Kotlin code refers to these members and R8 removes them. A release
# build then dies the moment a session starts, with NoSuchMethodError raised
# from inside nativeWatchWake; debug and profile builds never see it because
# they are not shrunk.
#
# The plugin is this application's JNI peer, so it is kept whole rather than
# member by member: a callback added on the native side must not have to
# remember to come back here before a release build stops working.
-keep class dev.kevinzhow.rdp_client.RdpTexturePlugin { *; }
-keep class dev.kevinzhow.rdp_client.RdpTexturePlugin$* { *; }

# A native method's name is its JNI symbol, so it cannot be renamed either.
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
