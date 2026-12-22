package com.rungic.link

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The counterpart of the macOS keychain item (RungicLinkNative.swift's Keychain): this device's
 * identity (docs/123 §1) and whatever else Dart keeps through SecretStore. Each value is sealed
 * with AES-GCM under one key that lives in the Android Keystore and never leaves it; the sealed
 * bytes and their IV sit in app-private SharedPreferences. The value's name is the GCM associated
 * data, so a sealed value cannot be moved under another name. Backup and device transfer exclude
 * the app's data (AndroidManifest allowBackup, res/xml/data_extraction_rules.xml): the Keystore
 * key would not come along anyway.
 *
 * Framework crypto only (javax.crypto with the AndroidKeyStore provider).
 */
class SecretStore(context: Context) {
    private val prefs = context.getSharedPreferences("secrets", Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        generator.init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build())
        return generator.generateKey()
    }

    /** The value stored under [name]; null when there is none or it cannot be opened any more
     * (the Keystore key was lost), as the keychain answers nil. */
    fun read(name: String): String? {
        val stored = prefs.getString(name, null) ?: return null
        return try {
            val parts = stored.split(':')
            require(parts.size == 3 && parts[0] == VERSION) { "unknown format" }
            val decoder = Base64.getDecoder()
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, decoder.decode(parts[1])))
            cipher.updateAAD(name.toByteArray(Charsets.UTF_8))
            String(cipher.doFinal(decoder.decode(parts[2])), Charsets.UTF_8)
        } catch (e: Exception) {
            Log.w(TAG, "cannot open $name: $e")
            null
        }
    }

    /** Seals [value] under [name], replacing what was there; written to disk before it returns. */
    fun write(name: String, value: String) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(name.toByteArray(Charsets.UTF_8))
        val sealed = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val encoder = Base64.getEncoder()
        val stored = "$VERSION:${encoder.encodeToString(cipher.iv)}:${encoder.encodeToString(sealed)}"
        check(prefs.edit().putString(name, stored).commit()) { "SharedPreferences commit failed" }
    }

    private companion object {
        const val TAG = "rl-secrets"
        const val KEYSTORE = "AndroidKeyStore"
        const val ALIAS = "rungic_link_secrets"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val TAG_BITS = 128
        const val VERSION = "v1"
    }
}
