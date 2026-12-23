package com.rungic.link

import android.app.Activity
import android.graphics.Rect
import android.view.View
import io.flutter.embedding.android.FlutterActivity

/**
 * The system's back gesture at the left and right edges, kept for the remote desktop's picture
 * only while Dart's DesktopPage is on screen (docs/123 “边到边”, Kevin 2026-12-23): Dart turns it
 * on when the page appears or the app comes back to it, and off when the page leaves or the app
 * goes to the background (`edgeGestures` on `rungic_link/native`). Every other page keeps the
 * system's edge swipe, as on iOS.
 *
 * The rects go on the activity's FlutterView, the view RemoteSurface's RdpTexturePlugin also puts
 * them on while its video shows, so turning off clears those as well. They follow the view's size
 * (rotation, a fold) while on.
 */
class EdgeGestures {
    private var view: View? = null
    private val follow = View.OnLayoutChangeListener { v, _, _, _, _, _, _, _, _ -> exclude(v) }

    fun set(activity: Activity?, on: Boolean) {
        val target = activity?.findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID)
        for (v in setOfNotNull(view, target)) {
            v.removeOnLayoutChangeListener(follow)
            v.systemGestureExclusionRects = emptyList()
        }
        view = null
        if (!on || target == null) return
        view = target
        target.addOnLayoutChangeListener(follow)
        exclude(target)
    }

    private fun exclude(v: View) {
        val edge = (EdgeBands.EDGE_DP * v.resources.displayMetrics.density).toInt()
        v.systemGestureExclusionRects = EdgeBands.of(v.width, v.height, edge).map { Rect(it[0], it[1], it[2], it[3]) }
    }
}
