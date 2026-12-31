package sub.thewyj.uk.meridian

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Android Quick Settings tile synced strictly to real [VpnRuntimeState].
 */
class MeridianTileService : TileService() {
    private val stateListener: (VpnRunState, String) -> Unit = { state, _ ->
        updateTile(state)
    }

    override fun onStartListening() {
        super.onStartListening()
        VpnRuntimeState.addListener(stateListener)
        updateTile(VpnRuntimeState.runState)
    }

    override fun onStopListening() {
        VpnRuntimeState.removeListener(stateListener)
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()
        if (VpnRuntimeState.runState == VpnRunState.STARTED) {
            val stopIntent = Intent(this, MeridianVpnService::class.java).apply {
                action = MeridianVpnService.ACTION_STOP
            }
            startService(stopIntent)
            return
        }
        openToggleActivity()
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun openToggleActivity() {
        val intent = Intent(this, MainActivity::class.java).apply {
            action = MainActivity.ACTION_TOGGLE_VPN
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pending = PendingIntent.getActivity(
                this,
                4002,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            startActivityAndCollapse(pending)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private fun updateTile(runState: VpnRunState) {
        val tile = qsTile ?: return
        tile.state = when (runState) {
            VpnRunState.STARTED -> Tile.STATE_ACTIVE
            VpnRunState.STARTING, VpnRunState.STOPPING -> Tile.STATE_UNAVAILABLE
            VpnRunState.STOPPED, VpnRunState.REVOKED, VpnRunState.ERROR -> Tile.STATE_INACTIVE
        }
        tile.label = "Meridian VPN"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when (runState) {
                VpnRunState.STARTED -> "已连接"
                VpnRunState.STARTING -> "连接中"
                VpnRunState.STOPPING -> "停止中"
                VpnRunState.REVOKED -> "权限被收回"
                VpnRunState.ERROR -> "启动失败"
                VpnRunState.STOPPED -> "已断开"
            }
        }
        tile.updateTile()
    }
}
