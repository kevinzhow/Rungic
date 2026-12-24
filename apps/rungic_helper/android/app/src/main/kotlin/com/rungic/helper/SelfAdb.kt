package com.rungic.helper

import android.content.Context
import android.os.Build
import io.github.muntashirakon.adb.AbsAdbConnectionManager
import io.github.muntashirakon.adb.AdbStream
import io.github.muntashirakon.adb.android.AdbMdns
import java.net.InetAddress
import java.security.PrivateKey
import java.security.cert.Certificate
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicReference

/**
 * The helper's adb session to this phone's own adbd, through libadb-android: pairing with a
 * wireless-debugging pairing code, and the TLS connection afterwards. Both ports are found the way
 * adb itself finds them, by mDNS (`_adb-tls-pairing._tcp`, `_adb-tls-connect._tcp`, through
 * NsdManager); libadb-android's AdbMdns keeps only services whose address is one of this phone's
 * own and whose port is in use here, so another phone on the same Wi-Fi is never paired or used.
 *
 * Commands go only through [run] and [upload], which take a [FixedCommand] or [FixedUpload].
 */
class SelfAdb(private val context: Context, private val identity: HelperIdentity.Loaded) : AbsAdbConnectionManager() {
    init {
        setApi(Build.VERSION.SDK_INT)
        setTimeout(15, TimeUnit.SECONDS)
        // An unpaired key fails at once instead of waiting for a USB-style "allow" prompt.
        setThrowOnUnauthorised(true)
    }

    override fun getPrivateKey(): PrivateKey = identity.privateKey
    override fun getCertificate(): Certificate = identity.certificate
    override fun getDeviceName(): String = context.getString(R.string.device_name)

    /** This phone's own pairing port while the "Pair with pairing code" dialog is open; null after [timeoutMs]. */
    fun findPairingPort(timeoutMs: Long): Pair<InetAddress, Int>? = discover(AdbMdns.SERVICE_TYPE_TLS_PAIRING, timeoutMs)

    /** Watches for this phone's pairing port, which is advertised only while Settings' "Pair with
     * pairing code" dialog is open; [changed] gets the port, or null when the dialog has closed,
     * on NsdManager's thread. Stop the returned AdbMdns. */
    fun watchPairingPort(changed: (Pair<InetAddress, Int>?) -> Unit): AdbMdns =
        AdbMdns(context, AdbMdns.SERVICE_TYPE_TLS_PAIRING) { host, port -> changed(if (host != null && port > 0) host to port else null) }
            .also { it.start() }

    /** Pairs with this phone's adbd; throws with adb's reason when the code or the port is wrong. */
    fun pairWith(host: InetAddress, port: Int, code: String) {
        pair(host.hostAddress!!, port, code)
    }

    /** Connects over TLS to this phone's own wireless-debugging port; false when it is not found within [timeoutMs]. */
    fun connectSelf(timeoutMs: Long): Boolean {
        if (isConnected) return true
        val (host, port) = discover(AdbMdns.SERVICE_TYPE_TLS_CONNECT, timeoutMs) ?: return false
        return connect(host.hostAddress!!, port)
    }

    /**
     * Runs one fixed command and waits at most [COMMAND_TIMEOUT_MS] for it to finish; [NoAnswer]
     * after that. libadb-android 3.1.1's open() waits for adbd's OKAY with one bare wait() and can
     * miss it (upstream PR #36, not merged); on the X70 a start after boot hung there for good. The
     * command may have run all the same, so every fixed command is safe to repeat.
     */
    fun run(command: FixedCommand): CommandResult {
        val call = FutureTask { openStream(command.destination).use(::readToEnd) }
        Thread(call, "rungic-helper-${command.name.lowercase()}").start()
        val raw = try {
            call.get(COMMAND_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (e: TimeoutException) {
            call.cancel(true) // interrupts the wait() it is stuck in
            throw NoAnswer(command)
        } catch (e: ExecutionException) {
            throw e.cause ?: e
        }
        return CommandResult.parse(raw)
    }

    /**
     * Streams [data] ([size] bytes) to [upload]'s stdin and returns what it printed, its exit status
     * last; the command reads exactly [size] bytes and exits by itself. Writes go in pieces of at
     * most adbd's packet size, one at a time: libadb-android sends one WRTE per piece after adbd's
     * OKAY for the last one.
     */
    fun upload(upload: FixedUpload, data: InputStream, size: Long): CommandResult {
        val call = FutureTask {
            openStream(upload.destination).use { stream ->
                val output = stream.openOutputStream()
                val buffer = ByteArray(UPLOAD_PIECE)
                var left = size
                while (left > 0) {
                    val read = data.read(buffer, 0, minOf(buffer.size.toLong(), left).toInt())
                    if (read < 0) throw IOException("the services APK ended $left bytes early")
                    output.write(buffer, 0, read)
                    output.flush()
                    left -= read
                }
                readToEnd(stream)
            }
        }
        Thread(call, "rungic-helper-${upload.name.lowercase()}").start()
        val raw = try {
            call.get(UPLOAD_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (e: TimeoutException) {
            call.cancel(true)
            throw IOException("no answer to ${upload.name} within $UPLOAD_TIMEOUT_MS ms")
        } catch (e: ExecutionException) {
            throw e.cause ?: e
        }
        return CommandResult.parse(raw)
    }

    /** The command's whole output. libadb-android 3.1.1 reports adbd's close as "Stream closed."
     * instead of the end when the data was read before the close came (upstream PR #35). */
    private fun readToEnd(stream: AdbStream): String {
        val input = stream.openInputStream()
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(4096)
        while (true) {
            val read = try {
                input.read(buffer)
            } catch (e: IOException) {
                if (stream.isClosed) -1 else throw e
            }
            if (read < 0) return String(output.toByteArray(), Charsets.UTF_8)
            output.write(buffer, 0, read)
        }
    }

    class NoAnswer(command: FixedCommand) : IOException("no answer to ${command.name} within ${COMMAND_TIMEOUT_MS} ms")

    private fun discover(type: String, timeoutMs: Long): Pair<InetAddress, Int>? {
        val found = AtomicReference<Pair<InetAddress, Int>?>()
        val latch = CountDownLatch(1)
        val mdns = AdbMdns(context, type) { host, port ->
            if (host != null && port > 0) {
                found.set(host to port)
                latch.countDown()
            }
        }
        mdns.start()
        try {
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        } finally {
            mdns.stop()
        }
        return found.get()
    }

    private companion object {
        const val COMMAND_TIMEOUT_MS = 10_000L
        const val UPLOAD_TIMEOUT_MS = 60_000L
        /** adb's classic packet payload (MAX_PAYLOAD_V1); adbd takes at least this much. */
        const val UPLOAD_PIECE = 4096
    }
}
