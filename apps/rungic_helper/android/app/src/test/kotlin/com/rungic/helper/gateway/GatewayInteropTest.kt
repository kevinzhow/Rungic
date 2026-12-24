package com.rungic.helper.gateway

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.security.SecureRandom
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * The JVM core against the real Python gateway (tools/rungic_gateway.py, docs/129), run by hand
 * with a gateway already serving on 127.0.0.1:$RUNGIC_INTEROP_PORT under $RUNGIC_INTEROP_HOME and
 * $RUNGIC_INTEROP_RUNTIME (its XDG_RUNTIME_DIR); $RUNGIC_INTEROP_REPO is the gateway's checkout.
 * Skipped without them. Only the address route (no 127.0.0.1:47398). Also a Rungic Link computer's
 * always-open pairing (the Python Link client): the gateway's confirm reaches the helper, link.confirm
 * with the ticked grants pairs it (docs/129 §3.4). gateway_id is Android's (GrantProvider), not here.
 */
class GatewayInteropTest {
    private val env = System.getenv()
    private val port = env["RUNGIC_INTEROP_PORT"]?.toIntOrNull()
    private val home = env["RUNGIC_INTEROP_HOME"]
    private val runtime = env["RUNGIC_INTEROP_RUNTIME"]
    private val repo = env["RUNGIC_INTEROP_REPO"]

    private val started = mutableListOf<Process>()

    @org.junit.After
    fun stopWhatWasStarted() = started.forEach { if (it.isAlive) it.destroy() }

    private fun python(vararg args: String): Process = ProcessBuilder(listOf("python3", *args)).apply {
        environment()["HOME"] = home
        environment()["XDG_RUNTIME_DIR"] = runtime
        environment()["PYTHONDONTWRITEBYTECODE"] = "1"
        environment()["PYTHONUNBUFFERED"] = "1"
        environment().remove("XDG_CONFIG_HOME")
        environment().remove("XDG_STATE_HOME")
        redirectErrorStream(true)
    }.start().also { started += it }

    private fun gatewayCli(vararg args: String) = python("$repo/tools/rungic_gateway.py", "--port", "$port", *args)

    /** The process's output, chunk by chunk, as it comes (prompts end without a newline). */
    private fun follow(process: Process, log: String): StringBuffer {
        val out = StringBuffer()
        thread(isDaemon = true) {
            val input = process.inputStream.bufferedReader(Charsets.UTF_8)
            val buffer = CharArray(256)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                val chunk = String(buffer, 0, n)
                out.append(chunk)
                print("[$log] $chunk")
            }
        }
        return out
    }

    private class Echo : AutoCloseable {
        val server = ServerSocket(0, 10, InetAddress.getLoopbackAddress())
        val received = CopyOnWriteArrayList<String>()

        init {
            thread(isDaemon = true) {
                while (true) {
                    val s = runCatching { server.accept() }.getOrNull() ?: break
                    thread(isDaemon = true) {
                        runCatching {
                            val line = LineChannel.readRaw(s.getInputStream(), 1000) ?: return@runCatching
                            received += line
                            s.getOutputStream().write("echo:$line\n".toByteArray())
                            s.getInputStream().read() // until the other side closes
                        }
                        s.close()
                    }
                }
            }
        }

        override fun close() = server.close()
    }

    @Test
    fun registerConnectRelayAndForgetAgainstThePythonGateway() {
        assumeTrue("set RUNGIC_INTEROP_PORT/HOME/RUNTIME/REPO", port != null && home != null && runtime != null && repo != null)
        val address = GatewayAddress("127.0.0.1", port!!)
        val identity = GatewayIdentity.generate()
        val tls = GatewayTls(identity)
        val phone = PhoneInfo("X70-interop", "motorola interop", "interop")

        // 登记: pair-phone waits and asks y/N on its digits; the helper's must be the same.
        val pairPhone = gatewayCli("pair-phone")
        val pairOut = follow(pairPhone, "pair-phone")
        assertTrue("pair-phone waits", eventually(15_000) { pairOut.contains("等手机来登记") })
        val pending = GatewayRegistration(tls, identity, phone, SecureRandom(), routes = { listOf(Route.wifi(it)) }).begin(address)
        println("helper shows ${pending.code}, gateway ${pending.gatewayName} ${pending.gatewayId}")
        assertTrue("the gateway asks", eventually(15_000) { Regex("核对数字：\\s*\\d{3}\\s?\\d{3}").containsMatchIn(pairOut) })
        val shownThere = Regex("核对数字：\\s*(\\d{3})\\s?(\\d{3})").find(pairOut)!!.groupValues.let { it[1] + it[2] }
        assertEquals("the same six digits on both sides", pending.code, shownThere)
        pairPhone.outputStream.write("y\n".toByteArray())
        pairPhone.outputStream.flush()
        val registered = pending.confirm()
        assertTrue(pairPhone.waitFor(15, TimeUnit.SECONDS))
        assertEquals(0, pairPhone.exitValue())
        println("registered: $registered")

        // 网关连接: hello, the token handed over once, data connections, a stream through the gateway.
        val token = "interop-" + ByteArray(16).also(SecureRandom()::nextBytes).toHex()
        val statuses = LinkedBlockingQueue<LinkStatus>()
        val events = CopyOnWriteArrayList<JSONObject>()
        val desk = PairingDesk()
        val echo = Echo()
        val link = GatewayLink(tls, registered, object : GatewayEnv {
            override val phone = phone
            override fun token() = token
        }, object : LinkListener {
            override fun status(status: LinkStatus) { statuses += status; println("status: $status") }
            override fun event(frame: JSONObject) { events += frame; desk.event(frame); println("event: $frame") }
            override fun log(message: String) = println("link: $message")
        }, routes = listOf(Route.wifi(address)), services = SERVICE_PORTS + ("com.rungic.device.v1" to echo.server.localPort))
        try {
            link.start()
            assertTrue(eventually(15_000) { link.status.phase == LinkPhase.CONNECTED })
            assertTrue("token handed over", eventually(10_000) { link.status.token == TokenState.SENT })
            val tokenFile = File(home, ".local/share/rungic-gateway/$port/phone/token")
            assertTrue("the gateway wrote the token", eventually(5_000) { tokenFile.isFile && tokenFile.readText().trim() == token })
            assertTrue("two idle data connections", eventually(10_000) { link.idleDataConnections == 2 })

            val sock = "$runtime/rungic-gateway-$port/phone-link.sock"
            val stream = python("-c", """
import sys; sys.path.insert(0, '$repo/shared/platform')
import rungic_services
s = rungic_services.through_link('$sock', 'com.rungic.device.v1', 5)
s.sendall(b'hello-from-the-gateway\n')
print('got', s.recv(100))
try:
    rungic_services.through_link('$sock', 'adbd', 5)
    print('adbd: opened?!')
except Exception as e:
    print('adbd refused:', e)
""".trimIndent())
            val streamOut = follow(stream, "through_link")
            assertTrue(stream.waitFor(20, TimeUnit.SECONDS))
            Thread.sleep(200)
            assertTrue(streamOut.toString(), streamOut.contains("got b'echo:hello-from-the-gateway\\n'"))
            assertEquals(listOf("hello-from-the-gateway"), echo.received.toList())
            assertTrue(streamOut.toString(), streamOut.contains("adbd refused"))
            assertTrue("the used one replaced", eventually(10_000) { link.idleDataConnections >= 2 })

            // link.* on the control connection.
            val answer = LinkedBlockingQueue<Any>()
            link.request("link.status") { answer += it ?: "none" }
            val status = answer.poll(10, TimeUnit.SECONDS)
            println("link.status: $status")
            assertTrue(status is JSONObject && status.optBoolean("ok"))
            link.request("link.peers") { answer += it ?: "none" }
            val peers = answer.poll(10, TimeUnit.SECONDS)
            println("link.peers: $peers")
            assertTrue(peers is JSONObject && peers.optBoolean("ok"))

            // hello's host is the gateway's host (bug 2), its pairing open: the first event.
            val hostName = python("-c", "import socket; print(socket.gethostname())").inputStream.bufferedReader().readText().trim()
            assertEquals(hostName, link.status.host)
            // hello's name is what the gateway goes by in Link (here the interop config's "name"), not the host.
            println("hello: name ${link.status.gatewayName}, host ${link.status.host}")
            val hello = events.first { it.optString("event") == "pairing" }
            assertTrue(hello.toString(), hello.optString("event") == "pairing" && hello.optBoolean("hello") && hello.optString("state") == "open")
            assertEquals(PairingDesk.Gate.OPEN, desk.state().gate)

            // A Link computer pairs, nothing opened on the phone first: confirm → 一致 with 短信 and 电话.
            val computer = python("-c", """
import json, sys
for folder in ('shared/platform', 'agent/assistant', 'agent/workspace', 'tools'):
    sys.path.insert(0, '$repo/' + folder)
from rungic_link.client import Client
paired = Client('$home/interop-computer').pair(('127.0.0.1', $port), 'host-b-interop-computer', confirm=lambda code, info: True)
print('PAIRED ' + json.dumps(paired))
""".trimIndent())
            val computerOut = follow(computer, "link-client")
            assertTrue("the confirm event", eventually(15_000) { desk.state().request != null })
            val request = desk.state().request!!
            assertEquals("host-b-interop-computer", request.name)
            assertEquals(6, request.code.length)
            assertTrue(request.grants.toString(), request.grants.containsAll(listOf("sms", "calls")))
            assertTrue(desk.accept(request.id))
            link.request("link.confirm", mapOf("request" to request.id, "accept" to true, "grants" to listOf("sms", "calls"))) {
                answer += it ?: "none"
            }
            val confirmed = answer.poll(10, TimeUnit.SECONDS)
            println("link.confirm: $confirmed")
            assertTrue("$confirmed", confirmed is JSONObject && confirmed.optBoolean("ok"))
            assertTrue(computer.waitFor(30, TimeUnit.SECONDS))
            Thread.sleep(200)
            val pairedLine = computerOut.lines().firstOrNull { it.startsWith("PAIRED ") }
            assertNotNull(computerOut.toString(), pairedLine)
            val paired = JSONObject(pairedLine!!.removePrefix("PAIRED "))
            assertEquals("the same six digits on both sides", request.code, paired.getString("code"))
            assertEquals("only the ticked grants", listOf("sms", "calls"), (0 until paired.getJSONArray("grants").length()).map {
                paired.getJSONArray("grants").getString(it)
            })
            assertTrue("paired event", eventually(10_000) { desk.state().outcome?.end == PairingDesk.End.PAIRED })
            assertEquals(null, desk.state().request)
            // The same request again: it has ended.
            link.request("link.confirm", mapOf("request" to request.id, "accept" to true, "grants" to listOf("sms"))) { answer += it ?: "none" }
            val again = answer.poll(10, TimeUnit.SECONDS)
            assertTrue("$again", again is JSONObject && again.errorCode() == "invalid")
            link.request("link.peers") { answer += it ?: "none" }
            val peersNow = answer.poll(10, TimeUnit.SECONDS) as JSONObject
            println("link.peers after pairing: $peersNow")
            val names = (0 until peersNow.getJSONArray("peers").length()).map { peersNow.getJSONArray("peers").getJSONObject(it).getString("name") }
            assertTrue(names.toString(), "host-b-interop-computer" in names)
            link.request("link.pair.resume") { answer += it ?: "none" }
            val resumed = answer.poll(10, TimeUnit.SECONDS)
            println("link.pair.resume: $resumed")
            assertTrue("$resumed", resumed is JSONObject && resumed.optBoolean("ok") &&
                resumed.optJSONObject("pairing")?.optString("state") == "open")

            // Reconnect: hello again, the token now matches (not sent again).
            link.routeChanged()
            assertTrue(eventually(15_000) { statuses.any { it.phase == LinkPhase.CONNECTED && it.token == TokenState.MATCHES } })

            // forget-phone on the gateway's computer: `forgotten`, no reconnect.
            val forget = gatewayCli("forget-phone")
            follow(forget, "forget-phone")
            assertTrue(forget.waitFor(15, TimeUnit.SECONDS))
            assertTrue(eventually(15_000) { link.status.phase == LinkPhase.NOT_RECOGNIZED })
        } finally {
            link.stop()
            echo.close()
        }

        // A new try with the forgotten certificate: the gateway turns the TLS down.
        val again = runCatching { tls.connect(Route.wifi(address), ALPN_CONTROL, registered.gatewayId) }
        val refused = if (again.isSuccess) {
            val ch = LineChannel(again.getOrThrow().socket)
            ch.write(requestFrame(1, "hello", mapOf("name" to "x", "via" to "wifi", "tokenHash" to null)))
            runCatching { ch.read() }.let { r -> r.exceptionOrNull()?.let { "error: $it" } ?: "line: ${r.getOrNull()}" }
        } else "handshake: ${again.exceptionOrNull()}"
        println("after forget-phone: $refused")
        assertNotNull(refused)
    }
}
