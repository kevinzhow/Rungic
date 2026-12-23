package com.rungic.link

import android.media.AudioDeviceInfo
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ChunkerTest {
    private fun chunks(vararg reads: Int): Pair<MutableList<ByteArray>, Chunker> {
        val chunker = Chunker()
        val out = mutableListOf<ByteArray>()
        var next = 0
        for (size in reads) {
            val data = ByteArray(size) { (next++ and 0xff).toByte() }
            chunker.add(data) { out += it }
        }
        return out to chunker
    }

    @Test fun chunkIsTwentyMillisecondsOf24kMonoS16() = assertEquals(960, Chunker.CHUNK_BYTES)

    @Test fun exactReadsPassThrough() {
        val (out, chunker) = chunks(960, 960)
        assertEquals(2, out.size)
        assertTrue(out.all { it.size == 960 })
        assertEquals(0, chunker.pendingBytes)
    }

    @Test fun oddReadsAreCutIntoWholeChunksInOrder() {
        val (out, chunker) = chunks(500, 1000, 700, 3)
        assertEquals(2, out.size)
        assertEquals(2203 - 1920, chunker.pendingBytes)
        val joined = out.flatMap { it.toList() }
        assertArrayEquals(ByteArray(1920) { (it and 0xff).toByte() }, joined.toByteArray())
    }

    @Test fun emittedChunksAreNotReused() {
        val (out, _) = chunks(960 * 3)
        assertFalse(out[0] === out[1])
        assertEquals(0.toByte(), out[0][0])
        assertEquals((960 and 0xff).toByte(), out[1][0])
    }

    @Test fun resetDropsThePartialChunk() {
        val (out, chunker) = chunks(100)
        chunker.reset()
        chunker.add(ByteArray(960)) { out += it }
        assertEquals(1, out.size)
        assertTrue(out[0].all { it == 0.toByte() })
    }
}

class PresenceTextTest {
    @Test fun batteryGoesBesideTheName() {
        assertEquals("Rungic Link · 85%", PresenceText.title("85%"))
        assertEquals("Rungic Link", PresenceText.title(""))
        assertEquals("我的手机 · 局域网", PresenceText.text(" 我的手机 · 局域网 "))
    }

    @Test fun pairedDecidesWhenDartSendsIt() {
        assertTrue(PresenceText.keep(paired = true, online = false, wasKept = false))
        assertFalse(PresenceText.keep(paired = false, online = true, wasKept = true))
    }

    @Test fun withoutPairedTheFirstOnlineStartsItForGood() {
        assertFalse(PresenceText.keep(paired = null, online = false, wasKept = false))
        assertTrue(PresenceText.keep(paired = null, online = true, wasKept = false))
        assertTrue(PresenceText.keep(paired = null, online = false, wasKept = true))
    }
}

class DeviceNamesTest {
    @Test fun theSettingWins() = assertEquals("Kevin 的平板", DeviceNames.of(" Kevin 的平板 ", "Xiaomi", "23046RP50C"))

    @Test fun makerAndModelTidied() {
        assertEquals("Samsung SM-S918B", DeviceNames.of(null, "samsung", "SM-S918B"))
        assertEquals("Google Pixel 8", DeviceNames.of("", "Google", "Pixel 8"))
        assertEquals("OnePlus 12", DeviceNames.of(null, "OnePlus", "OnePlus 12"))
        assertEquals("Android", DeviceNames.of(null, "", ""))
    }
}

class AudioTransportTest {
    @Test fun namesLikeCoreAudio() {
        assertEquals("builtIn", AudioTransport.of(AudioDeviceInfo.TYPE_BUILTIN_MIC))
        assertEquals("usb", AudioTransport.of(AudioDeviceInfo.TYPE_USB_HEADSET))
        assertEquals("bluetooth", AudioTransport.of(AudioDeviceInfo.TYPE_BLUETOOTH_SCO))
        assertEquals("virtual", AudioTransport.of(AudioDeviceInfo.TYPE_REMOTE_SUBMIX))
        assertEquals("type999", AudioTransport.of(999))
    }

    private val builtIn = AudioDeviceInfo.TYPE_BUILTIN_MIC
    private val sco = AudioDeviceInfo.TYPE_BLUETOOTH_SCO
    private val wired = AudioDeviceInfo.TYPE_WIRED_HEADSET
    private val telephony = AudioDeviceInfo.TYPE_TELEPHONY

    @Test fun followsTheCallsOutput() {
        assertEquals(1, AudioTransport.pickDefault(listOf(builtIn, sco), AudioDeviceInfo.TYPE_BLUETOOTH_SCO))
        assertEquals(0, AudioTransport.pickDefault(listOf(builtIn, sco), AudioDeviceInfo.TYPE_BUILTIN_EARPIECE))
        assertEquals(0, AudioTransport.pickDefault(listOf(builtIn, wired), AudioDeviceInfo.TYPE_BUILTIN_SPEAKER))
    }

    @Test fun withoutTheOutputAHeadsetFirst() {
        assertEquals(1, AudioTransport.pickDefault(listOf(builtIn, wired), null))
        assertEquals(0, AudioTransport.pickDefault(listOf(builtIn, sco), null))
    }

    @Test fun noMicrophoneIsNull() {
        assertNull(AudioTransport.pickDefault(listOf(telephony), null))
        assertNull(AudioTransport.pickDefault(emptyList(), AudioDeviceInfo.TYPE_BUILTIN_SPEAKER))
    }
}

class EdgeBandsTest {
    @Test fun portraitPhoneMiddleOfBothEdges() {
        // 1080x2400 at density 2.625: 200dp is 525px.
        val bands = EdgeBands.of(1080, 2400, 525)
        assertEquals(2, bands.size)
        assertArrayEquals(intArrayOf(0, 937, 360, 1462), bands[0])
        assertArrayEquals(intArrayOf(720, 937, 1080, 1462), bands[1])
    }

    @Test fun landscapeBandIsTheEdgeTallAndAtMostItsDepth() {
        val bands = EdgeBands.of(2400, 1080, 525)
        assertArrayEquals(intArrayOf(0, 277, 525, 802), bands[0])
        assertArrayEquals(intArrayOf(1875, 277, 2400, 802), bands[1])
    }

    @Test fun shortViewIsCoveredTopToBottom() {
        assertArrayEquals(intArrayOf(0, 0, 100, 300), EdgeBands.of(300, 300, 525)[0])
    }

    @Test fun nothingBeforeLayout() {
        assertTrue(EdgeBands.of(0, 2400, 525).isEmpty())
        assertTrue(EdgeBands.of(1080, 0, 525).isEmpty())
    }
}
