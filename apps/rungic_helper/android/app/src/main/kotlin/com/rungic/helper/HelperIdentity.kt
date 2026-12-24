package com.rungic.helper

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64
import java.util.Date
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The helper's own adb identity: the RSA key this phone's adbd trusts after pairing, and the
 * self-signed certificate adbd's TLS asks for (it checks only the public key against the paired
 * keys). Whoever holds the private key gets a shell on this phone, so it is sealed with AES-GCM
 * under a key that lives in the Android Keystore and never leaves it (as Rungic Link's
 * SecretStore does); the sealed bytes sit in app-private SharedPreferences, excluded from backup
 * and device transfer (AndroidManifest). The certificate is public and kept as it is.
 *
 * The RSA key itself is a software key because the TLS stack libadb-android uses signs with it
 * directly; Keystore-resident RSA keys work only through the platform's own TLS.
 */
class HelperIdentity(context: Context) {
    class Loaded(val privateKey: PrivateKey, val certificate: X509Certificate)

    private val prefs = context.getSharedPreferences("adb_identity", Context.MODE_PRIVATE)

    fun exists(): Boolean = prefs.contains(SEALED_KEY)

    fun loadOrCreate(): Loaded = load() ?: create()

    /** The stored identity; null when there is none or the Keystore key that seals it is gone. */
    fun load(): Loaded? {
        val sealed = prefs.getString(SEALED_KEY, null) ?: return null
        val certificate = prefs.getString(CERTIFICATE, null) ?: return null
        val pkcs8 = try {
            open(sealed)
        } catch (e: Exception) {
            return null
        }
        val key = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(pkcs8))
        val cert = CertificateFactory.getInstance("X.509")
            .generateCertificate(Base64.getDecoder().decode(certificate).inputStream()) as X509Certificate
        return Loaded(key, cert)
    }

    /** Forgets the identity: the sealed key, the certificate and the Keystore key that sealed it. */
    fun forget() {
        check(prefs.edit().clear().commit()) { "SharedPreferences commit failed" }
        KeyStore.getInstance(KEYSTORE).apply { load(null) }.deleteEntry(ALIAS)
    }

    private fun create(): Loaded {
        val pair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
        val certificate = selfSigned(pair)
        check(prefs.edit()
            .putString(SEALED_KEY, seal(pair.private.encoded))
            .putString(CERTIFICATE, Base64.getEncoder().encodeToString(certificate.encoded))
            .commit()) { "SharedPreferences commit failed" }
        return Loaded(pair.private, certificate)
    }

    private fun selfSigned(pair: KeyPair): X509Certificate {
        val now = System.currentTimeMillis()
        val name = X500Name("CN=Rungic Helper")
        val builder = JcaX509v3CertificateBuilder(name, BigInteger.valueOf(now), Date(now - DAY_MS),
            Date(now + 30 * 365 * DAY_MS), name, pair.public)
        val signer = JcaContentSignerBuilder("SHA256withRSA").build(pair.private)
        return JcaX509CertificateConverter().getCertificate(builder.build(signer))
    }

    private fun sealingKey(): SecretKey {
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

    private fun seal(plain: ByteArray): String {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, sealingKey())
        cipher.updateAAD(SEALED_KEY.toByteArray(Charsets.UTF_8))
        val sealed = cipher.doFinal(plain)
        val encoder = Base64.getEncoder()
        return "$VERSION:${encoder.encodeToString(cipher.iv)}:${encoder.encodeToString(sealed)}"
    }

    private fun open(stored: String): ByteArray {
        val parts = stored.split(':')
        require(parts.size == 3 && parts[0] == VERSION) { "unknown format" }
        val decoder = Base64.getDecoder()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, sealingKey(), GCMParameterSpec(TAG_BITS, decoder.decode(parts[1])))
        cipher.updateAAD(SEALED_KEY.toByteArray(Charsets.UTF_8))
        return cipher.doFinal(decoder.decode(parts[2]))
    }

    private companion object {
        const val KEYSTORE = "AndroidKeyStore"
        const val ALIAS = "rungic_helper_adb_key"
        const val SEALED_KEY = "adb_private_key"
        const val CERTIFICATE = "adb_certificate"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val TAG_BITS = 128
        const val VERSION = "v1"
        const val DAY_MS = 24L * 60 * 60 * 1000
    }
}
