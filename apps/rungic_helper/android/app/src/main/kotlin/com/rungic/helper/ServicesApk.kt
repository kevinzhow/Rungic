package com.rungic.helper

import android.content.Context
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/**
 * The 本机服务 this build carries (app/build.gradle.kts, -Prungic.servicesApk): Rungic's APK with
 * the services launcher, as the asset rungic-services.apk, and its size and SHA-256 fixed at
 * build time (BuildConfig) for [FixedUpload.SERVICES_APK].
 */
object ServicesApk {
    val bundled: Boolean get() = BuildConfig.SERVICES_APK_SHA256.isNotEmpty()

    fun open(context: Context): InputStream = context.assets.open(ASSET)

    /**
     * Whether something listens on each of the 本机服务's ports on 127.0.0.1 (docs/126 §3); a
     * plain connect, closed at once without the token, which the services' accept loop drops
     * without a word. It shows the services are up while the helper keeps wireless debugging
     * off (it cannot ask the launcher then); it does not prove who listens.
     */
    fun listening(): Boolean = RungicServices.PORTS.all { port ->
        runCatching {
            Socket().use { it.connect(InetSocketAddress(HOST, port), PROBE_TIMEOUT_MS) }
        }.isSuccess
    }

    /**
     * 127.0.0.1, where the services listen (docs/126 §3, Endpoint.HOST), and only there. Not
     * InetAddress.getLoopbackAddress(): on Android that is ::1, refused on these ports, so every
     * look found them quiet (X70 2026-12-23: the watch "restarted" running services every 2m15s).
     */
    val HOST: InetAddress = InetAddress.getByAddress("localhost", byteArrayOf(127, 0, 0, 1))

    private const val ASSET = "rungic-services.apk"
    private const val PROBE_TIMEOUT_MS = 1_000
}
