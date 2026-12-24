package com.rungic.helper.gateway

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.net.UnknownHostException
import kotlin.random.Random

// docs/129 §3.1's six digits, the address field, the backoff, and the TCP-level reasons of design §2.3.
class GatewayWireTest {
    @Test
    fun theCodeMatchesTheGatewaysVectors() {
        // Vectors from the gateway side (its code and hashlib, 2026-12-23 ~10:05Z), checked again
        // with Python's hashlib on a Linux host.
        val gatewayId = sha256("phone".toByteArray())
        val phoneId = sha256("mac".toByteArray())
        val nG = ByteArray(32) { it.toByte() }
        val nH = ByteArray(32) { (it + 32).toByte() }
        assertEquals("575980", registerCode(gatewayId, phoneId, nG, nH))
        val zero = ByteArray(32)
        assertEquals("786313", registerCode(zero, zero, zero, zero))
        // Link's label (rungic-link-pair-v1) gives 821944 on the first inputs: the two never agree.
        assertNotEquals("821944", registerCode(gatewayId, phoneId, nG, nH))
    }

    @Test
    fun theAddressFieldTakesAnIpOrANameWithAnOptionalPort() {
        assertEquals(GatewayAddress("192.0.2.5", 47390), GatewayAddress.parse(" 192.0.2.5 "))
        assertEquals(GatewayAddress("192.0.2.5", 47391), GatewayAddress.parse("192.0.2.5:47391"))
        assertEquals(GatewayAddress("host-a.example", 47390), GatewayAddress.parse("host-a.example"))
        assertEquals(GatewayAddress("fe80::1", 47390), GatewayAddress.parse("fe80::1"))
        assertEquals(GatewayAddress("fe80::1", 5), GatewayAddress.parse("[fe80::1]:5"))
        assertEquals("192.0.2.5", GatewayAddress.parse("192.0.2.5")!!.shown)
        assertEquals("192.0.2.5:47390", GatewayAddress.parse("192.0.2.5")!!.full)
        assertEquals("host-a:47391", GatewayAddress.parse("host-a:47391")!!.shown)
        for (bad in listOf("", "  ", "a b", "host-a:", "host-a:0", "host-a:70000", "host-a:12a", ":47390", "http://host-a", "[::1")) {
            assertNull(bad, GatewayAddress.parse(bad))
        }
    }

    @Test
    fun theCableComesFirstThenTheAddress() {
        val routes = Route.all(GatewayAddress("192.0.2.5"))
        assertEquals(listOf(Route(Via.USB, "127.0.0.1", 47398), Route(Via.WIFI, "192.0.2.5", 47390)), routes)
    }

    @Test
    fun backoffIs1To60SecondsCappedWithJitterAndStartsAgainAfterReset() {
        val middle = object : Random() {
            override fun nextBits(bitCount: Int) = 0
            override fun nextDouble() = 0.5
        }
        val backoff = Backoff(middle)
        assertEquals(listOf(1_000L, 2_000, 4_000, 8_000, 15_000, 30_000, 60_000, 60_000, 60_000), List(9) { backoff.next() })
        backoff.reset()
        assertEquals(1_000L, backoff.next())
        // With real randomness: within ±20 %, never above the cap.
        val jittered = Backoff(Random(7))
        for ((i, base) in (Backoff.STEPS_MS.toList() + 60_000L + 60_000L).withIndex()) {
            val d = jittered.next()
            assertTrue("step $i: $d", d >= (base * 0.8).toLong() && d <= minOf(60_000L, (base * 1.2).toLong()))
        }
    }

    private val tls = GatewayTls(GatewayIdentity.generate())

    @Test
    fun aClosedPortIsRefused() {
        val port = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort }
        val problem = runCatching { tls.connect(Route(Via.WIFI, "127.0.0.1", port), ALPN_CONTROL, null) }
            .exceptionOrNull() as GatewayException
        assertEquals(Problem.Refused("127.0.0.1", port), problem.problem)
    }

    @Test
    fun aNameThatDoesNotResolveIsNameNotFound() {
        val noDns = GatewayTls(GatewayIdentity.generate()) { throw UnknownHostException(it) }
        val problem = runCatching { noDns.connect(Route(Via.WIFI, "host-a.example", 47390), ALPN_PAIR, null) }
            .exceptionOrNull() as GatewayException
        assertEquals(Problem.NameNotFound("host-a.example"), problem.problem)
    }

    @Test
    fun noTcpInTimeIsNoAnswer() {
        // A listener whose backlog is full never completes another handshake.
        val server = ServerSocket(0, 1, InetAddress.getLoopbackAddress())
        val fillers = List(8) { runCatching { java.net.Socket().apply { connect(server.localSocketAddress, 200) } }.getOrNull() }
        try {
            val problem = runCatching { tls.connect(Route(Via.WIFI, "127.0.0.1", server.localPort), ALPN_CONTROL, null, connectTimeoutMs = 300) }
                .exceptionOrNull() as GatewayException
            // Linux may still accept into the SYN queue: then TLS times out instead, which is not a gateway either.
            assertTrue(problem.problem.toString(), problem.problem == Problem.NoAnswer("127.0.0.1") ||
                problem.problem == Problem.NotPhoneGateway("127.0.0.1", server.localPort))
        } finally {
            fillers.forEach { runCatching { it?.close() } }
            server.close()
        }
    }

    @Test
    fun aGatewayWithoutThePhoneAlpnsIsNotAPhoneGateway() {
        FakeGateway(alpns = listOf("rl-pair/1", "rl-ctl/1")) { }.use { gw ->
            val problem = runCatching { tls.connect(gw.route, ALPN_PAIR, null) }.exceptionOrNull() as GatewayException
            assertEquals(Problem.NotPhoneGateway("127.0.0.1", gw.port), problem.problem)
        }
    }

    @Test
    fun aPlainTcpServiceIsNotAPhoneGateway() {
        val server = ServerSocket(0, 5, InetAddress.getLoopbackAddress())
        Thread {
            runCatching { server.accept().use { it.getOutputStream().write("SSH-2.0-OpenSSH\r\n".toByteArray()) } }
        }.start()
        server.use {
            val problem = runCatching { tls.connect(Route(Via.WIFI, "127.0.0.1", it.localPort), ALPN_PAIR, null) }
                .exceptionOrNull() as GatewayException
            assertEquals(Problem.NotPhoneGateway("127.0.0.1", it.localPort), problem.problem)
        }
    }

    @Test
    fun anotherGatewayOnTheRegisteredAddressIsAMismatch() {
        FakeGateway { }.use { gw ->
            val problem = runCatching { tls.connect(gw.route, ALPN_CONTROL, pinned = "00".repeat(32)) }
                .exceptionOrNull() as GatewayException
            assertEquals(Problem.Mismatch, problem.problem)
            // The registered one passes, and the connection shows the helper's certificate.
            val ok = tls.connect(gw.route, ALPN_CONTROL, pinned = gw.id)
            assertEquals(gw.id, ok.gatewayId)
            ok.close()
        }
    }
}
