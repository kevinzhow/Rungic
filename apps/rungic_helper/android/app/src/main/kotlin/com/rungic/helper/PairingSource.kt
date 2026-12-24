package com.rungic.helper

import android.content.Context
import com.rungic.helper.gateway.PairingDesk

/**
 * Who pairs Rungic Link computers with this phone and keeps the 配对连接 list: what the 配对新设备
 * page, the confirm page (in the app and in ConfirmActivity), the pairing notification and the 配对连接
 * rows use: GatewayHub, over rl-phone/1 to the gateway on another host. The pages see it only as
 * HelperChannel's "pairing" map ([pairingMap]).
 */
interface PairingSource {
    /** A gateway is set up (else the 配对连接 group says to fill one in). */
    fun configured(context: Context): Boolean

    /** Pairing can happen now: the gateway is reachable. */
    val available: Boolean

    /** The request waiting for 一致 / 不一致, how the last one ended, the pause. */
    val desk: PairingDesk

    /** What Rungic Link types to reach this phone ("192.0.2.5"). */
    fun address(context: Context): String?

    /** Whose gateway Rungic Link reaches, for the pages' sentences ("host-a"). */
    fun host(context: Context): String?

    /** link.peers' list, as the pages read it. */
    val peers: List<Map<String, Any?>>

    /** 一致 ([accept], with the grants ticked) or 不一致. The caller made sure the phone is unlocked for 一致. */
    fun confirm(request: Int, accept: Boolean, grants: List<String>)

    /** 恢复配对: lifts a pause. */
    fun resume()

    /** The outcome was seen (好 on the confirm page). */
    fun done()

    fun refreshPeers()
    fun forget(id: String)
    fun grant(id: String, grant: String, allow: Boolean)

    fun pairingMap(context: Context): Map<String, Any?> = desk.toMap() + mapOf(
        "configured" to configured(context),
        "available" to available,
        "address" to address(context),
        "host" to host(context),
        "peers" to peers,
    )
}

/** The one in use. */
object Pairing {
    val source: PairingSource get() = GatewayHub
}
