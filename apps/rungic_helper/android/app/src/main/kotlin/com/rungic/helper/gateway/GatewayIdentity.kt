package com.rungic.helper.gateway

import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.asn1.x509.BasicConstraints
import org.bouncycastle.asn1.x509.Extension
import org.bouncycastle.asn1.x509.KeyUsage
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter
import org.bouncycastle.cert.jcajce.JcaX509ExtensionUtils
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder
import java.io.File
import java.math.BigInteger
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Calendar
import java.util.Date
import java.util.TimeZone

/**
 * The helper's identity towards a Rungic gateway (docs/129 §2): a P-256 key and a self-signed
 * certificate the app makes once, as Rungic Link's identities are (docs/123 §1). The gateway uses
 * the certificate itself as its trust anchor for this phone, so it is a CA certificate OpenSSL
 * accepts as one: SHA256withECDSA, basicConstraints CA:TRUE (critical), keyUsage
 * digitalSignature + keyCertSign, valid from a day ago for 100 years, CN=rungic-helper.
 * id = SHA-256 of the certificate's DER, lower-case hex.
 *
 * Not the adb identity (HelperIdentity, RSA): that one gives a shell on this phone and is sealed
 * by the Android Keystore; this one only lets the registered gateway know the phone again.
 */
class GatewayIdentity(val privateKey: PrivateKey, val certificate: X509Certificate) {
    val der: ByteArray get() = certificate.encoded
    val id: String get() = sha256Hex(der)

    companion object {
        const val CN = "rungic-helper"
        private const val DAY_MS = 24L * 60 * 60 * 1000

        fun generate(now: Long = System.currentTimeMillis()): GatewayIdentity {
            val pair = KeyPairGenerator.getInstance("EC").apply {
                initialize(ECGenParameterSpec("secp256r1"), SecureRandom())
            }.generateKeyPair()
            val name = X500Name("CN=$CN")
            val until = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
                timeInMillis = now
                add(Calendar.YEAR, 100)
            }.time
            val serial = BigInteger(63, SecureRandom()).add(BigInteger.ONE)
            val ext = JcaX509ExtensionUtils()
            val builder = JcaX509v3CertificateBuilder(name, serial, Date(now - DAY_MS), until, name, pair.public)
                .addExtension(Extension.basicConstraints, true, BasicConstraints(true))
                .addExtension(Extension.keyUsage, true, KeyUsage(KeyUsage.digitalSignature or KeyUsage.keyCertSign))
                .addExtension(Extension.subjectKeyIdentifier, false, ext.createSubjectKeyIdentifier(pair.public))
                .addExtension(Extension.authorityKeyIdentifier, false, ext.createAuthorityKeyIdentifier(pair.public))
            val signer = JcaContentSignerBuilder("SHA256withECDSA").build(pair.private)
            return GatewayIdentity(pair.private, JcaX509CertificateConverter().getCertificate(builder.build(signer)))
        }

        fun decode(pkcs8: ByteArray, certDer: ByteArray): GatewayIdentity {
            val key = KeyFactory.getInstance("EC").generatePrivate(PKCS8EncodedKeySpec(pkcs8))
            return GatewayIdentity(key, certificate(certDer))
        }

        fun certificate(der: ByteArray): X509Certificate =
            CertificateFactory.getInstance("X.509").generateCertificate(der.inputStream()) as X509Certificate
    }
}

/**
 * The identity as two files in [dir] (Context.getNoBackupFilesDir() on the phone: never backed up,
 * allowBackup stays off): the PKCS#8 key and the certificate's DER, each 0600. Written to a
 * temporary file first and renamed, so a half-written identity is never read.
 */
class GatewayIdentityStore(private val dir: File) {
    private val keyFile = File(dir, "gateway-key.pk8")
    private val certFile = File(dir, "gateway-cert.der")

    fun exists(): Boolean = keyFile.isFile && certFile.isFile

    fun load(): GatewayIdentity? = if (!exists()) null else runCatching {
        GatewayIdentity.decode(keyFile.readBytes(), certFile.readBytes())
    }.getOrNull()

    @Synchronized
    fun loadOrCreate(): GatewayIdentity = load() ?: GatewayIdentity.generate().also { save(it) }

    fun save(identity: GatewayIdentity) {
        dir.mkdirs()
        writePrivate(keyFile, identity.privateKey.encoded)
        writePrivate(certFile, identity.der)
    }

    /** Forgets the identity (停用网关模式): the next registration makes a new one. */
    fun forget() {
        keyFile.delete()
        certFile.delete()
    }

    companion object {
        fun writePrivate(file: File, bytes: ByteArray) {
            val tmp = File(file.parentFile, ".${file.name}.tmp")
            tmp.delete()
            tmp.createNewFile()
            ownerOnly(tmp)
            tmp.writeBytes(bytes)
            check(tmp.renameTo(file)) { "rename ${tmp.name} failed" }
        }

        fun ownerOnly(file: File) {
            runCatching {
                Files.setPosixFilePermissions(file.toPath(), setOf(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE))
            }.onFailure {
                file.setReadable(false, false); file.setReadable(true, true)
                file.setWritable(false, false); file.setWritable(true, true)
            }
        }
    }
}

fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

fun sha256Hex(bytes: ByteArray): String = sha256(bytes).toHex()

fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }

fun String.hexBytes(): ByteArray {
    require(length % 2 == 0 && all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) { "not hex" }
    return ByteArray(length / 2) { i -> substring(2 * i, 2 * i + 2).toInt(16).toByte() }
}
