package com.rungic.helper

import android.accessibilityservice.AccessibilityService
import android.service.notification.NotificationListenerService
import android.view.accessibility.AccessibilityEvent

/** Debug builds only (debug AndroidManifest.xml): empty services for the restricted-settings check. */
object RestrictedSettingsProbe {
    class Notifications : NotificationListenerService()

    class Accessibility : AccessibilityService() {
        override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit
        override fun onInterrupt() = Unit
    }
}
