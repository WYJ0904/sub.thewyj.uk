package sub.thewyj.uk.meridian

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Dedicated exported entry point for external VPN control intents
 * (`ACTION_START`, `ACTION_STOP`, `ACTION_TOGGLE`).
 *
 * Protected by the signature-level permission
 * `sub.thewyj.uk.meridian.permission.CONTROL_VPN` declared in
 * `AndroidManifest.xml`, preventing arbitrary third-party apps from
 * starting, stopping, or toggling the VPN tunnel.
 */
class ExternalControlActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val action = intent?.action
        if (action == MainActivity.ACTION_START_VPN ||
            action == MainActivity.ACTION_STOP_VPN ||
            action == MainActivity.ACTION_TOGGLE_VPN
        ) {
            val token = VpnRuntimeState.issueInternalIntentToken()
            val forward = Intent(this, MainActivity::class.java).apply {
                this.action = action
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_NEW_TASK
                putExtra(MainActivity.EXTRA_INTERNAL_TOKEN, token)
            }
            startActivity(forward)
        }
        finish()
    }
}
