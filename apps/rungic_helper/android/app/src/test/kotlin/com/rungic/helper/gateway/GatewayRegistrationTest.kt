package com.rungic.helper.gateway

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom
import java.util.Base64
import java.util.Collections

// 登记 against a fake gateway that plays docs/129 §3.1 by the letter: the helper commits before it
// sees the gateway's nonce, reveals only after, shows no client certificate, and keeps nothing
// before the gateway's y.
class GatewayRegistrationTest {
    private val phone = PhoneInfo("X70", "motorola X70", "0.1.0")
    private val identity = GatewayIdentity.generate()
    private val tls = GatewayTls(identity)

    private fun registration() = GatewayRegistration(tls, identity, phone, SecureRandom(), routes = { listOf(Route.wifi(it)) })

    /** A gateway that registers; [confirm] is what it answers to register.confirm. */
    private class Script(val confirm: String? = """{"id":4,"ok":true,"name":"host-a"}""") {
        val ops: MutableList<String> = Collections.synchronizedList(ArrayList())
        @Volatile var code: String? = null
        @Volatile var commitMatched = false
        @Volatile var clientCertShown: String? = "unset"
        @Volatile var begin: JSONObject? = null
    }

    private fun gateway(script: Script, beginError: String? = null, host: String? = null) = FakeGateway { conn ->
        script.clientCertShown = conn.clientId
        val nG = ByteArray(32).also(SecureRandom()::nextBytes)
        var commit = ""
        var phoneId = ByteArray(0)
        while (true) {
            val frame = conn.read() ?: break
            val op = frame.optString("op")
            script.ops += op
            when (op) {
                "info" -> conn.write(JSONObject().put("id", 1).put("ok", true).put("v", 1).put("product", "rungic-gateway")
                    .put("name", "host-a").put("gatewayId", id).put("registering", true).put("phone", JSONObject.NULL)
                    .apply { host?.let { put("host", it) } })
                "register.begin" -> {
                    script.begin = frame
                    if (beginError != null) {
                        conn.write(beginError)
                        continue
                    }
                    commit = frame.getString("commit")
                    phoneId = sha256(Base64.getDecoder().decode(frame.getString("cert")))
                    conn.write(JSONObject().put("id", 2).put("ok", true).put("nonce", nG.toHex()))
                }
                "register.reveal" -> {
                    val nH = frame.getString("nonce").hexBytes()
                    script.commitMatched = sha256Hex(nH) == commit
                    script.code = registerCode(id.hexBytes(), phoneId, nG, nH)
                    conn.write("""{"id":3,"ok":true}""")
                }
                "register.confirm" -> {
                    script.confirm?.let { conn.write(it) }
                    conn.close()
                    break
                }
            }
        }
    }

    @Test
    fun commitThenNonceThenRevealAndBothSidesShowTheSameDigits() {
        val script = Script()
        gateway(script).use { gw ->
            val pending = registration().begin(gw.address)
            assertEquals(listOf("info", "register.begin", "register.reveal"), script.ops.toList())
            assertTrue("SHA-256(nH) is the commit", script.commitMatched)
            assertEquals(script.code, pending.code)
            assertEquals(6, pending.code.length)
            assertEquals("host-a", pending.gatewayName)
            assertEquals(gw.id, pending.gatewayId)
            assertNull("登记 shows no client certificate", script.clientCertShown)
            val begin = script.begin!!
            assertEquals("X70", begin.getString("name"))
            assertEquals("motorola X70", begin.getString("model"))
            assertEquals(identity.id, sha256Hex(Base64.getDecoder().decode(begin.getString("cert"))))
            val registered = pending.confirm(now = 42)
            assertEquals(listOf("info", "register.begin", "register.reveal", "register.confirm"), script.ops.toList())
            assertEquals(Registered(gw.address, gw.id, "host-a", 42), registered)
        }
    }

    @Test
    fun yzSayingNIsDeclinedAndNothingIsKept() {
        val script = Script(confirm = """{"ok":false,"error":{"code":"declined","message":"no"}}""")
        gateway(script).use { gw ->
            val pending = registration().begin(gw.address)
            val failure = runCatching { pending.confirm() }.exceptionOrNull() as GatewayException
            assertEquals(Problem.Declined, failure.problem)
        }
    }

    @Test
    fun theUsersNotTheSameHangsUpWithoutConfirming() {
        val script = Script()
        gateway(script).use { gw ->
            registration().begin(gw.address).cancel()
            Thread.sleep(200)
            assertTrue("register.confirm" !in script.ops)
        }
    }

    @Test
    fun beginErrorsBecomeTheDesignsReasons() {
        val cases = mapOf(
            """{"id":2,"ok":false,"error":{"code":"not_pairing","message":"x"}}""" to Problem.NotPairing,
            """{"id":2,"ok":false,"error":{"code":"has_phone","message":"x","phone":"X60"}}""" to Problem.HasPhone("X60"),
            """{"id":2,"ok":false,"error":{"code":"busy","message":"x"}}""" to Problem.Busy,
        )
        for ((answer, problem) in cases) {
            gateway(Script(), beginError = answer).use { gw ->
                val failure = runCatching { registration().begin(gw.address) }.exceptionOrNull() as GatewayException
                assertEquals(problem, failure.problem)
            }
        }
    }

    @Test
    fun theGatewayHostsOwnNameIsKeptNotTheNameItGoesByAfterwards() {
        // The real gateway's info: name (its Link name) and host (socket.gethostname()); after 登记
        // its name becomes the phone's own (bug 2).
        val script = Script(confirm = """{"id":4,"ok":true,"name":"X70"}""")
        gateway(script, host = "host-a-pc").use { gw ->
            val pending = registration().begin(gw.address)
            assertEquals("host-a-pc", pending.gatewayHost)
            val registered = pending.confirm(now = 42)
            assertEquals("host-a-pc", registered.host)
            assertEquals("X70", registered.name)
            assertEquals("host-a-pc", gatewayHostName(null, registered))
            assertEquals("hello's host first", "host-a-pc2", gatewayHostName("host-a-pc2", registered))
            assertEquals("without one: the address", "127.0.0.1", gatewayHostName(null, registered.copy(host = null)))
        }
        assertNull(gatewayHostName(null, null))
    }
}
