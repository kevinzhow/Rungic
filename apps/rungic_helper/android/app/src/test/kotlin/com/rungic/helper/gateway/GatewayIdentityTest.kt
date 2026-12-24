package com.rungic.helper.gateway

import org.bouncycastle.asn1.x509.Extension
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission

// The helper's gateway identity is what docs/129 §2 asks: P-256, self-signed, a CA certificate
// OpenSSL takes as a trust anchor, id = SHA-256(DER). Also writes a throwaway sample to
// build/gateway-sample/ for the gateway side's OpenSSL check.
class GatewayIdentityTest {
    @Test
    fun theCertificateIsASelfSignedP256CaForAHundredYears() {
        val now = 1_798_000_000_000L
        val identity = GatewayIdentity.generate(now)
        val cert = identity.certificate
        assertEquals("CN=rungic-helper", cert.subjectX500Principal.name)
        assertEquals(cert.subjectX500Principal, cert.issuerX500Principal)
        assertEquals("SHA256withECDSA", cert.sigAlgName)
        cert.verify(cert.publicKey)
        assertEquals(Int.MAX_VALUE, cert.basicConstraints) // CA:TRUE, no path length
        assertTrue("basicConstraints critical", Extension.basicConstraints.id in cert.criticalExtensionOIDs)
        val usage = cert.keyUsage
        assertTrue(usage[0]) // digitalSignature
        assertTrue(usage[5]) // keyCertSign
        assertEquals(now - 24L * 60 * 60 * 1000, cert.notBefore.time)
        val years = (cert.notAfter.time - now) / (365.2425 * 24 * 60 * 60 * 1000)
        assertEquals(100.0, years, 0.01)
        assertEquals("EC", cert.publicKey.algorithm)
        assertEquals(64, identity.id.length)
        assertEquals(sha256Hex(cert.encoded), identity.id)
        assertTrue(identity.id == identity.id.lowercase())
    }

    @Test
    fun theStoreKeepsOneIdentityInOwnerOnlyFiles() {
        val dir = Files.createTempDirectory("gw-id").toFile()
        try {
            val store = GatewayIdentityStore(dir)
            val first = store.loadOrCreate()
            val again = GatewayIdentityStore(dir).loadOrCreate()
            assertEquals(first.id, again.id)
            assertArrayEquals(first.privateKey.encoded, again.privateKey.encoded)
            for (name in listOf("gateway-key.pk8", "gateway-cert.der")) {
                val perms = Files.getPosixFilePermissions(File(dir, name).toPath())
                assertEquals(setOf(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE), perms)
            }
            store.forget()
            assertTrue(GatewayIdentityStore(dir).loadOrCreate().id != first.id)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun writesASampleForTheGatewaysOpenSslCheck() {
        val identity = GatewayIdentity.generate()
        val out = File("build/gateway-sample").apply { mkdirs() }
        File(out, "helper-cert.der").writeBytes(identity.der)
        File(out, "helper-key.pk8").writeBytes(identity.privateKey.encoded)
        File(out, "helper-id.txt").writeText(identity.id + "\n")
    }
}
