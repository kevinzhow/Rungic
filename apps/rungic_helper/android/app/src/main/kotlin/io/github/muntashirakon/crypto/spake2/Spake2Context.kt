package io.github.muntashirakon.crypto.spake2

import javax.security.auth.Destroyable

// libadb-android's pairing (PairingAuthCtx) uses spake2-android's Spake2Context and Spake2Role
// (LGPL-3.0, excluded in app/build.gradle.kts); these two keep that API and its package, so
// libadb-android stays as published, but run BoringSSL's SPAKE2 (cpp/spake2_jni.c), the
// implementation adbd uses (coordinator 2026-12-23: own JNI to BoringSSL, as Shizuku does).

enum class Spake2Role { Alice, Bob }

/** One SPAKE2 exchange: [generateMessage] once, then [processMessage] with the other side's. */
class Spake2Context(role: Spake2Role, myName: ByteArray, theirName: ByteArray) : Destroyable {
    private var handle: Long = nativeNew(role == Spake2Role.Alice, myName, theirName)
        .also { check(it != 0L) { "SPAKE2_CTX_new failed" } }

    fun generateMessage(password: ByteArray): ByteArray {
        check(handle != 0L) { "destroyed" }
        return nativeGenerateMessage(handle, password) ?: throw IllegalStateException("SPAKE2_generate_msg failed")
    }

    /** The key material, or null when their message does not check out (a wrong pairing code). */
    fun processMessage(theirMessage: ByteArray): ByteArray? {
        check(handle != 0L) { "destroyed" }
        return nativeProcessMessage(handle, theirMessage)
    }

    override fun isDestroyed(): Boolean = handle == 0L

    override fun destroy() {
        if (handle != 0L) nativeFree(handle)
        handle = 0L
    }

    private companion object {
        init {
            System.loadLibrary("rungic_spake2")
        }

        @JvmStatic external fun nativeNew(alice: Boolean, myName: ByteArray, theirName: ByteArray): Long
        @JvmStatic external fun nativeGenerateMessage(handle: Long, password: ByteArray): ByteArray?
        @JvmStatic external fun nativeProcessMessage(handle: Long, theirMessage: ByteArray): ByteArray?
        @JvmStatic external fun nativeFree(handle: Long)
    }
}
