// Ported from Myoland/RemoteSurface, android/app/src/main/kotlin/dev/kevinzhow/rdp_client/VideoTextures.kt
// at commit ef31d89bb0802c76e6580324ec17fc170198924b, unchanged below this header. Package and class
// names must stay as they are: librdpbridge.so binds its JNI exports to them
// (Java_dev_kevinzhow_rdp_1client_...). Rungic Link registers it once on its cached engine
// (com.rungic.link.LinkApplication) instead of per activity; see that file.

package dev.kevinzhow.rdp_client

import android.graphics.PixelFormat
import android.hardware.HardwareBuffer
import android.media.Image
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.Surface
import io.flutter.view.TextureRegistry

/** Swift owns decoding and journal references; Dart owns submitted GPU work.
 * Images return to their reader only after both consumers release them. */
class VideoTextures(
    private val textures: TextureRegistry,
    private val nativeOwner: Long,
    private val attach: (Long, Long, Int, Surface?) -> Boolean,
) {
    private class Stream(val session: Long, val watch: Long, val id: Int, val reader: ImageReader)
    private class Picture(val pts: Long, val image: Image, val reader: ImageReader) {
        var slot: Slot? = null
        var leases = 0
        var nativeHeld = true
        // Cancellation may call released() during the JNI handoff.
        var handingOff = true
    }
    private class Slot(val entry: TextureRegistry.ImageTextureEntry) { var picture: Picture? = null }
    private val lock = Any()
    private val pictures = HashMap<Long, Picture>()
    private val slots = ArrayList<Slot>()
    private val byTexture = HashMap<Long, Slot>()
    private val streams = HashMap<Int, Stream>()
    private val retired = ArrayList<ImageReader>()
    private val thread = HandlerThread("rdp-video").apply { start() }
    private val handler = Handler(thread.looper)
    private val platformHandler = Handler(Looper.getMainLooper())
    private var closed = false
    private var engineDestroyed = false
    private var fullLogged = false

    fun status(): Map<String, Int> = synchronized(lock) {
        mapOf("streams" to streams.size, "retiredReaders" to retired.size,
            "pictures" to pictures.size, "leasedPictures" to pictures.values.count { it.leases > 0 },
            "nativeHeldPictures" to pictures.values.count { it.nativeHeld },
            "handoffs" to pictures.values.count { it.handingOff },
            "pooledEntries" to slots.size, "readerWorkers" to if (thread.isAlive) 1 else 0)
    }

    /** Platform thread. Detach acknowledgment precedes reader retirement. */
    fun createOutput(session: Long, watch: Long, id: Int, width: Int, height: Int) {
        if (synchronized(lock) { closed }) return
        synchronized(lock) { streams[id] }?.let { removeOutput(it) }
        if (width <= 0 || height <= 0) return
        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, MAX_IMAGES,
            HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE or HardwareBuffer.USAGE_GPU_COLOR_OUTPUT)
        val stream = Stream(session, watch, id, reader)
        synchronized(lock) { streams[id] = stream }
        reader.setOnImageAvailableListener({ drain(stream) }, handler)
        if (!attach(session, watch, id, reader.surface)) {
            synchronized(lock) { streams.remove(id); retire(reader) }
        }
    }

    fun retireSession(session: Long, watch: Long) {
        val selected = synchronized(lock) { streams.values.filter { it.session == session && it.watch == watch } }
        selected.forEach { removeOutput(it) }
    }

    private fun removeOutput(stream: Stream) {
        // No Java lock while Swift joins GL work or calls released().
        check(attach(stream.session, stream.watch, stream.id, null)) { "Video output did not acknowledge detach" }
        synchronized(lock) {
            if (streams[stream.id] === stream) streams.remove(stream.id)
            retire(stream.reader)
        }
    }

    /** Native has stopped writing. Leased Images keep their reader alive. */
    private fun retire(reader: ImageReader) {
        reader.setOnImageAvailableListener(null, null)
        if (pictures.values.any { it.reader === reader }) {
            if (!retired.contains(reader)) retired.add(reader)
        } else { retired.remove(reader); reader.close() }
    }

    private fun drain(stream: Stream) {
        while (true) {
            val picture = synchronized(lock) {
                if (closed || streams[stream.id] !== stream) return
                val image = try { stream.reader.acquireNextImage() } catch (e: IllegalStateException) {
                    if (!fullLogged) { fullLogged = true; Diagnostics.w(TAG, "reader full; consumers retain its pictures") }
                    handler.postDelayed({ drain(stream) }, 5)
                    return
                } ?: return
                fullLogged = false
                val pts = image.timestamp
                // A duplicate cannot evict another consumer's storage.
                if (pictures.containsKey(pts)) { image.close(); return }
                Picture(pts, image, stream.reader).also { pictures[pts] = it }
            }
            var accepted = false
            try {
                picture.image.hardwareBuffer?.use { buffer ->
                    accepted = nativeVideoArrived(nativeOwner, stream.session, stream.watch, picture.pts, buffer)
                }
            } finally {
                synchronized(lock) {
                    picture.handingOff = false
                    if (!accepted) picture.nativeHeld = false
                    closeIfUnused(picture)
                }
            }
        }
    }

    fun create(pts: Long): Long? = synchronized(lock) {
        if (closed) return null
        val picture = pictures[pts] ?: return null
        val slot = picture.slot ?: (slots.firstOrNull { it.picture == null }
            ?: Slot(textures.createImageTexture()).also { slots.add(it); byTexture[it.entry.id()] = it })
            .also { it.picture = picture; picture.slot = it; it.entry.pushImage(picture.image) }
        picture.leases++
        slot.entry.id()
    }

    fun dispose(texture: Long) = synchronized(lock) {
        val picture = byTexture[texture]?.picture ?: return
        if (picture.leases > 0) picture.leases--
        closeIfUnused(picture)
    }

    /** Still receives the original frame's callback after plugin close. */
    fun released(pts: Long) = synchronized(lock) {
        val picture = pictures[pts] ?: return
        picture.nativeHeld = false
        closeIfUnused(picture)
    }

    private fun closeIfUnused(picture: Picture) {
        if (picture.nativeHeld || picture.handingOff || picture.leases != 0 || pictures[picture.pts] !== picture) return
        picture.slot?.let { slot ->
            // Clear any unconsumed entry reference before closing the Image.
            (slot.entry as TextureRegistry.ImageConsumer).acquireLatestImage()
            slot.picture = null
            if (closed) releaseSlot(slot)
        }
        picture.image.close()
        picture.slot = null
        pictures.remove(picture.pts)
        for (reader in retired.toList()) if (pictures.values.none { it.reader === reader }) {
            retired.remove(reader); reader.close()
        }
    }

    private fun releaseSlot(slot: Slot) {
        // release() closes an Image not yet acquired by Flutter's raster thread.
        // Clear that queued reference first; this class owns the Image's close.
        slots.remove(slot); byTexture.remove(slot.entry.id())
        val release = Runnable {
            if (!synchronized(lock) { engineDestroyed }) slot.entry.release()
        }
        if (Looper.myLooper() == Looper.getMainLooper()) release.run() else platformHandler.post(release)
    }

    /** Native producers have stopped. Submitted GPU leases remain valid. */
    fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            for (stream in streams.values) retire(stream.reader)
            streams.clear()
            for (slot in slots.toList()) if (slot.picture == null) releaseSlot(slot)
        }
        handler.removeCallbacksAndMessages(null)
        thread.quitSafely()
        thread.join()
    }

    /** Only after Flutter's synchronous native engine teardown returns. */
    fun flutterEngineDestroyed() = synchronized(lock) {
        engineDestroyed = true
        for (picture in pictures.values.toList()) {
            picture.leases = 0
            picture.slot?.let {
                (it.entry as TextureRegistry.ImageConsumer).acquireLatestImage()
                releaseSlot(it)
            }
            picture.slot = null
            closeIfUnused(picture)
        }
        for (slot in slots.toList()) releaseSlot(slot)
    }

    private external fun nativeVideoArrived(owner: Long, session: Long, watch: Long, pts: Long, buffer: HardwareBuffer): Boolean
    companion object { private const val MAX_IMAGES = 10; private const val TAG = "rdpvideo" }
}
