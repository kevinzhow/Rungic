// Ported from Myoland/RemoteSurface, android/app/src/main/kotlin/dev/kevinzhow/rdp_client/RdpTexturePlugin.kt
// at commit ef31d89bb0802c76e6580324ec17fc170198924b, unchanged below this header. Package and class
// names must stay as they are: librdpbridge.so binds its JNI exports to them
// (Java_dev_kevinzhow_rdp_1client_...). Rungic Link registers it once on its cached engine
// (com.rungic.link.LinkApplication) instead of per activity; see that file.

package dev.kevinzhow.rdp_client

import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterView
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

/**
 * Hands a Surface to native code, which then writes decoded frames into it
 * directly. Two destinations are supported and use the same native renderer:
 * the Activity's SurfaceView, which SurfaceFlinger scans out on its own layer
 * (the default for desktops), and a Flutter external texture, which Flutter
 * samples during its own frame.
 *
 * Application sessions use neither: the shared Flutter GPU compositor drains
 * the bridge's owned graphics updates after a native wake, exactly as on Linux
 * and macOS, and composes the windows itself. This plugin watches the bridge's
 * wake descriptor for it, answers the capability query, and turns the
 * bridge's decoded pictures into Flutter image textures (VideoTextures).
 *
 * Nothing here touches pixels. The fallback path this replaces copied every frame
 * into Dart and decoded it, which measured 130% CPU with roughly two thirds spent
 * in binder moving those buffers.
 */
class RdpTexturePlugin(
    private val textures: TextureRegistry,
    private val host: VideoViewHost,
    private val textureChannel: MethodChannel,
    private val wakeChannel: MethodChannel,
    private val directAllowed: Boolean = true,
    private val compositorForDesktops: Boolean = false,
) : MethodChannel.MethodCallHandler {

    /** The Activity owns the view hierarchy; the plugin asks for a video view when a session needs one. */
    interface VideoViewHost {
        fun createVideoView(): SurfaceView
        fun destroyVideoView(view: SurfaceView)
    }

    private var entry: TextureRegistry.SurfaceTextureEntry? = null
    private var surface: Surface? = null
    private var directView: SurfaceView? = null
    private var directSession: Long = 0
    private var directReady = false
    private var wakeSession: Long = 0
    private var wakeToken: Long = 0
    private var directCallback: SurfaceHolder.Callback? = null
    @Volatile private var closed = false
    // Shared-compositor sessions being watched, with whether a "graphicsReady"
    // is in flight. One notification at a time: Dart drains, reports idle, and
    // only then can the next wake reach it, so a busy producer never floods.
    private class Watch(val token: Long, var pending: Boolean = false)
    private val graphicsWatches = HashMap<Long, Watch>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val nativeOwner = nativeCreate().also { check(it != 0L) { "Cannot create Android bridge owner" } }
    private val videos = VideoTextures(textures, nativeOwner) { session, watch, stream, output ->
        nativeAttachVideoOutput(nativeOwner, session, watch, stream, output)
    }

    private external fun nativeCreate(): Long
    private external fun nativeDestroy(owner: Long)
    private external fun nativeAttachSurface(owner: Long, session: Long, surface: Surface): Boolean
    private external fun nativeDetachSurface(owner: Long)
    private external fun nativeSetSmooth(owner: Long, session: Long, smooth: Boolean)
    private external fun nativeSetVideoProbe(owner: Long, session: Long, enabled: Boolean)
    private external fun nativeSetVideoCrop(owner: Long, session: Long, originX: Float, originY: Float, width: Float, height: Float)
    private external fun nativeWatchWake(owner: Long, session: Long, kind: Int): Long
    private external fun nativeStopWake(owner: Long, session: Long, watch: Long)
    private external fun nativeAttachVideoOutput(owner: Long, session: Long, watch: Long, stream: Int, surface: Surface?): Boolean
    private external fun nativeVideoLeasePts(owner: Long, lease: Long): Long
    private external fun nativeVideoStatus(): String
    private external fun nativeBridgeStatus(): String

    /** Called from the bridge: one decoder stream needs an RGBA surface of this size. */
    @Suppress("unused")
    fun onVideoOutputNeeded(session: Long, watch: Long, stream: Int, width: Int, height: Int) {
        mainHandler.post {
            if (!closed && graphicsWatches[session]?.token == watch) videos.createOutput(session, watch, stream, width, height)
        }
    }

    /** Called from the bridge when nothing holds a decoded picture any more. */
    @Suppress("unused")
    fun onVideoFrameReleased(session: Long, pts: Long) {
        videos.released(pts)
    }

    /** Called from a native wake thread. Forwards the wake to Dart on the platform thread. */
    @Suppress("unused")
    fun onSessionWake(session: Long, watch: Long, kind: Int) {
        mainHandler.post {
            if (closed) return@post
            if (kind == KIND_GRAPHICS) {
                val current = graphicsWatches[session]
                if (current?.token == watch && !current.pending) {
                    current.pending = true
                    textureChannel.invokeMethod("graphicsReady", session)
                }
            } else if (wakeSession == session && wakeToken == watch) {
                wakeChannel.invokeMethod("wake", session)
            }
        }
    }

    private fun watchWake(session: Long): Boolean {
        if (closed || wakeSession != 0L || session == 0L) return false
        val token = nativeWatchWake(nativeOwner, session, KIND_SESSION)
        if (token == 0L) return false
        wakeSession = session; wakeToken = token
        return true
    }

    private fun stopWake() {
        if (wakeSession == 0L) return
        val session = wakeSession; val token = wakeToken
        wakeSession = 0; wakeToken = 0
        nativeStopWake(nativeOwner, session, token)
    }

    private fun attachDirectView(view: SurfaceView) {
        directView = view
        val callback = object : SurfaceHolder.Callback {
                override fun surfaceCreated(holder: SurfaceHolder) {
                    if (closed || directView !== view) return
                    directReady = true
                    // A fresh surface after a return to the app: have the
                    // window lay the view out again so its region is current.
                    view.requestLayout(); (view.parent as? View)?.requestLayout()
                    // The session may have asked before the surface existed.
                    val frame = holder.surfaceFrame
                    val ok = if (directSession != 0L) nativeAttachSurface(nativeOwner, directSession, holder.surface) else null
                    Diagnostics.i(TAG, "surfaceCreated session=$directSession frame=${frame.width()}x${frame.height()} view=${view.width}x${view.height} attached=$ok")
                }

                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                    if (closed || directView !== view) return
                    // The surface's buffers were remade at a new size (the
                    // fixed size posted after layout, or a fold). The native
                    // presenter's layer came from the old surface; give it
                    // this one, or it presents into buffers nobody shows.
                    val ok = if (directSession != 0L) {
                        nativeDetachSurface(nativeOwner)
                        nativeAttachSurface(nativeOwner, directSession, holder.surface)
                    } else null
                    Diagnostics.i(TAG, "surfaceChanged session=$directSession size=${width}x${height} format=$format view=${view.width}x${view.height} reattached=$ok")
                    flutterViewOf(view)?.let { applyEdgeGestureExclusion(it) }
                }

                override fun surfaceDestroyed(holder: SurfaceHolder) {
                    if (directView !== view) return
                    Diagnostics.i(TAG, "surfaceDestroyed session=$directSession")
                    // Native must stop rendering before the buffers go away.
                    if (directSession != 0L) nativeDetachSurface(nativeOwner)
                    directReady = false
                }
            }
        directCallback = callback
        view.holder.addCallback(callback)
        flutterViewOf(view)?.let { applyEdgeGestureExclusion(it) }
    }

    private fun jsonValue(value: Any?): Any? = when (value) {
        is org.json.JSONObject -> value.keys().asSequence().associateWith { jsonValue(value.get(it)) }
        is org.json.JSONArray -> (0 until value.length()).map { jsonValue(value.get(it)) }
        org.json.JSONObject.NULL -> null
        else -> value
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (closed && call.method != "disposeVideoTexture") {
            result.error("bridge_closed", "Android bridge is closed", null); return
        }
        when (call.method) {
            "nativeRunnerStatus" -> {
                val video = org.json.JSONObject(nativeVideoStatus())
                val resources = video.getJSONObject("resources")
                val desktop = video.optJSONObject("desktop")
                val bridge = org.json.JSONObject(nativeBridgeStatus())
                val bridgeResources = bridge.getJSONObject("resources")
                result.success(mapOf(
                    "backend" to "android",
                    "graphicsWatches" to graphicsWatches.size,
                    "bridge" to mapOf(
                        "implementation" to bridge.getString("implementation"),
                        "version" to bridge.getInt("version"),
                        "resources" to bridgeResources.keys().asSequence().associateWith { bridgeResources.getLong(it) },
                    ),
                    "video" to mapOf(
                        "implementation" to video.getString("implementation"),
                        "version" to video.getInt("version"),
                        "resources" to resources.keys().asSequence().associateWith { resources.getLong(it) },
                        "desktop" to desktop?.let { value ->
                            val nativeResources = value.getJSONObject("resources")
                            mapOf(
                                "resources" to nativeResources.keys().asSequence().associateWith { nativeResources.getLong(it) },
                                "presented" to value.getLong("presented"),
                                "bufferWaits" to value.getLong("bufferWaits"),
                                "presentation" to value.optJSONObject("presentation")?.let { jsonValue(it) },
                            )
                        },
                    ),
                    "textures" to videos.status(),
                ))
            }
            "createTexture" -> {
                val session = (call.arguments as Number).toLong()
                release()
                if (!watchWake(session)) { result.error("bridge_unavailable", "Session bridge unavailable", null); return }
                val e = textures.createSurfaceTexture()
                // Geometry is set natively once the first frame reports its size.
                val s = Surface(e.surfaceTexture())
                entry = e
                surface = s
                if (!nativeAttachSurface(nativeOwner, session, s)) {
                    release(); result.error("surface_unavailable", "Native surface unavailable", null); return
                }
                result.success(e.id())
            }
            "createDirect" -> {
                if (!directAllowed) {
                    result.success(false)
                } else {
                    val session = (call.arguments as Number).toLong()
                    release()
                    if (!watchWake(session)) { result.success(false); return }
                    directSession = session
                    val view = host.createVideoView()
                    attachDirectView(view)
                    if (directReady && !nativeAttachSurface(nativeOwner, session, view.holder.surface)) {
                        release(); result.success(false); return
                    }
                    result.success(true)
                }
            }
            "setDirectRect" -> {
                val view = directView
                val args = call.arguments as? Map<*, *>
                if (view != null && args != null) {
                    val ratio = (args["pixelRatio"] as? Number)?.toFloat()?.takeIf { it > 0f }
                        ?: view.resources.displayMetrics.density
                    fun px(key: String) = ((args[key] as? Number)?.toFloat() ?: 0f) * ratio
                    fun unit(key: String, fallback: Float) = (args[key] as? Number)?.toFloat() ?: fallback
                    val session = (args["session"] as? Number)?.toLong() ?: 0L
                    if (session != 0L) nativeSetVideoCrop(
                        nativeOwner, session,
                        unit("srcX", 0f), unit("srcY", 0f),
                        unit("srcW", 1f), unit("srcH", 1f),
                    )
                    val parent = view.parent as? ViewGroup
                    val flutter = flutterViewOf(view)
                    val origin = originInParent(flutter, parent)
                    val logicalW = (args["width"] as? Number)?.toFloat() ?: 0f
                    val logicalH = (args["height"] as? Number)?.toFloat() ?: 0f
                    val w = px("width").toInt().coerceAtLeast(1)
                    val h = px("height").toInt().coerceAtLeast(1)
                    val params = FrameLayout.LayoutParams(w, h)
                    params.leftMargin = origin.first + px("x").toInt()
                    params.topMargin = origin.second + px("y").toInt()
                    view.layoutParams = params
                    // An orientation flip must drop the locked buffer first.
                    // Otherwise ANativeWindow keeps the previous width/height
                    // and a present into that dead surface kills the desktop.
                    val flipped = view.width > 0 && view.height > 0 &&
                        ((w > view.height * 2 && h * 2 < view.width) ||
                            (h > view.width * 2 && w * 2 < view.height))
                    if (logicalW < 1f || logicalH < 1f || flipped) {
                        view.holder.setSizeFromLayout()
                    }
                    parent?.requestLayout()
                    view.post {
                        if (directView !== view) return@post
                        val laidW = view.width.coerceAtLeast(1)
                        val laidH = view.height.coerceAtLeast(1)
                        if (logicalW >= 1f && logicalH >= 1f) {
                            view.holder.setFixedSize(laidW, laidH)
                        }
                        flutterViewOf(view)?.let { applyEdgeGestureExclusion(it) }
                    }
                }
                result.success(null)
            }
            // The desktop presenter's measured ledger (`nativeRunnerStatus`
            // → video.desktop.presentation): per present, the path, the
            // buffer handed to SurfaceFlinger and the picture's luma as the
            // GPU read it back, plus idle re-reads of the picture on screen.
            "setVideoProbe" -> {
                val args = call.arguments as? Map<*, *>
                val session = (args?.get("session") as? Number)?.toLong() ?: 0L
                if (session != 0L) nativeSetVideoProbe(nativeOwner, session, args?.get("enabled") == true)
                result.success(null)
            }
            "setPresentationMode" -> {
                val args = call.arguments as? Map<*, *>
                val session = (args?.get("session") as? Number)?.toLong() ?: 0L
                if (session != 0L) nativeSetSmooth(nativeOwner, session, args?.get("mode") == "smooth")
                result.success(null)
            }
            "disposeDirect", "disposeTexture" -> {
                release()
                result.success(null)
            }
            // Shared Flutter GPU compositor. Application windows always use it;
            // a desktop does only when the launch intent asks, for comparison,
            // because its SurfaceControl layer reaches the screen without a
            // Flutter frame.
            "graphicsCapabilities" -> {
                val applications = (call.arguments as? Map<*, *>)?.get("applications") == true
                result.success(applications || compositorForDesktops)
            }
            "watchGraphics" -> {
                val session = (call.arguments as Number).toLong()
                val token = graphicsWatches[session]?.token ?: nativeWatchWake(nativeOwner, session, KIND_GRAPHICS)
                if (token != 0L) {
                    graphicsWatches.putIfAbsent(session, Watch(token))
                    result.success(null)
                } else {
                    result.error("bridge_unavailable", "Graphics bridge unavailable", null)
                }
            }
            "graphicsIdle" -> {
                val session = (call.arguments as Number).toLong()
                graphicsWatches[session]?.pending = false
                result.success(null)
            }
            "unwatchGraphics" -> {
                val session = (call.arguments as Number).toLong()
                graphicsWatches.remove(session)?.let { watch ->
                    videos.retireSession(session, watch.token)
                    nativeStopWake(nativeOwner, session, watch.token)
                }
                result.success(null)
            }
            // A decoded picture as a Flutter image texture: see VideoTextures.
            "createVideoTexture" -> {
                val lease = (call.arguments as Number).toLong()
                val texture = videos.create(nativeVideoLeasePts(nativeOwner, lease))
                if (texture != null) result.success(texture)
                else result.error("video_unavailable", "Decoded frame unavailable", null)
            }
            "disposeVideoTexture" -> {
                videos.dispose((call.arguments as Number).toLong())
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun flutterViewOf(view: View): FlutterView? {
        fun search(node: View): FlutterView? {
            if (node is FlutterView) return node
            if (node is ViewGroup) {
                for (i in 0 until node.childCount) {
                    search(node.getChildAt(i))?.let { return it }
                }
            }
            return null
        }
        return search(view.rootView)
    }

    private fun originInParent(child: View?, parent: View?): Pair<Int, Int> {
        if (child == null || parent == null) return 0 to 0
        val childLoc = IntArray(2)
        val parentLoc = IntArray(2)
        child.getLocationInWindow(childLoc)
        parent.getLocationInWindow(parentLoc)
        return (childLoc[0] - parentLoc[0]) to (childLoc[1] - parentLoc[1])
    }

    private fun applyEdgeGestureExclusion(target: View) {
        val w = target.width
        val h = target.height
        if (w <= 0 || h <= 0) return
        // Android only honours 200dp of exclusion per edge. Cover the middle
        // of the left and right edges so a landscape pinch from the thumbs is
        // not taken as a back gesture.
        val edge = (200f * target.resources.displayMetrics.density).toInt().coerceAtLeast(1)
        val band = edge.coerceAtMost(h)
        val top = ((h - band) / 2).coerceAtLeast(0)
        val thickness = edge.coerceAtMost(w / 3).coerceAtLeast(1)
        target.systemGestureExclusionRects = listOf(
            Rect(0, top, thickness, top + band),
            Rect((w - thickness).coerceAtLeast(0), top, w, top + band),
        )
    }

    private fun release() {
        nativeDetachSurface(nativeOwner)
        stopWake()
        directSession = 0
        directReady = false
        surface?.release()
        surface = null
        entry?.release()
        entry = null
        directView?.let { view ->
            directCallback?.let { view.holder.removeCallback(it) }
            host.destroyVideoView(view)
        }
        directCallback = null
        directView = null
    }

    fun excludeEdgeGesturesFrom(root: View) {
        flutterViewOf(root)?.let { applyEdgeGestureExclusion(it) }
    }

    fun close() {
        if (closed) return
        closed = true
        mainHandler.removeCallbacksAndMessages(null)
        // Stops producers before Java readers; old native frames retain this
        // plugin solely to deliver their final Image release.
        nativeDestroy(nativeOwner)
        release()
        graphicsWatches.clear()
        videos.close()
    }

    fun flutterEngineDestroyed() { videos.flutterEngineDestroyed() }

    companion object {
        private const val TAG = "rdpvideo"
        const val CHANNEL = "remote_surface/texture"
        const val WAKE_CHANNEL = "remote_surface/wake"
        private const val KIND_SESSION = 0
        private const val KIND_GRAPHICS = 1
    }
}
