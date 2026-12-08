package dev.perch.loader

import android.app.Activity
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.widget.Toast
import dev.perch.shell.wifi.ConnectAction
import dev.perch.shell.wifi.DeviceInfo
import dev.perch.shell.wifi.InstallIdStore
import dev.perch.shell.wifi.SessionStore
import dev.perch.shell.wifi.handleConnectLink
import dev.perch.shell.wifi.newAttemptId
import dev.perch.shell.wifi.pair
import java.io.File
import java.security.SecureRandom

/**
 * Opens `perch://connect?host=..&port=..&code=..` (the QR code of `perch
 * serve`, or its landing page's "Open <app>" button): pairs this app with that
 * `perch serve` ([handleConnectLink]), then starts the app afresh so it talks
 * to it; a failure is shown and the activity closes. Never logs the token.
 */
class PerchConnectActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val link = intent?.dataString
        val root = File(filesDir, "perch")
        val version = PerchProjectApp.versionName(this) ?: ""
        Thread({
            val action = handleConnectLink(link, SessionStore(root)) { target ->
                val device = DeviceInfo(
                    Build.MODEL ?: "Android",
                    Build.VERSION.SDK_INT,
                    version,
                    installId = InstallIdStore(root).get(),
                )
                pair(target.host, target.port, target.code, device, newAttemptId(SecureRandom()))
            }
            runOnUiThread { act(action) }
        }, "perch-pair").start()
    }

    private fun act(action: ConnectAction) {
        when (action) {
            is ConnectAction.Restart -> {
                Log.i(TAG, "Paired with ${action.serverName}")
                Toast.makeText(this, "Connected to ${action.serverName}", Toast.LENGTH_SHORT).show()
                PerchProjectApp.restart(this)
            }
            is ConnectAction.ShowError -> {
                Log.i(TAG, "Pairing failed: ${action.message}")
                Toast.makeText(this, action.message, Toast.LENGTH_LONG).show()
                finish()
            }
            ConnectAction.Ignore -> finish()
        }
    }

    private companion object {
        const val TAG = "Perch"
    }
}
