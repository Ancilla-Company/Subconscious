package company.ancilla.subconscious

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.view.accessibility.AccessibilityEvent

/**
 * The AI device-control accessibility service.
 *
 * It does nothing on its own: the app's Flutter side registers the `android` tool group with the
 * engine while this service is connected, and every tool call goes through [AutomationTools],
 * which only acts while the user has granted a control session ([AutomationHost.session]).
 * Configured in `res/xml/accessibility_service_config.xml`.
 */
class SubconsciousAccessibilityService : AccessibilityService() {

    override fun onServiceConnected() {
        super.onServiceConnected()
        AutomationHost.attach(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event != null) AutomationHost.onEvent(event)
    }

    override fun onInterrupt() {
        // Nothing to interrupt: the service gives no feedback of its own.
    }

    override fun onUnbind(intent: Intent?): Boolean {
        AutomationHost.detach(this)
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        AutomationHost.detach(this)
        super.onDestroy()
    }
}
