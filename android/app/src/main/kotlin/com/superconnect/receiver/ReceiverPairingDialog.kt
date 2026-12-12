package com.superconnect.receiver

import android.app.Activity
import android.app.AlertDialog

/** Owns the one native pairing prompt without coupling WirelessService to an Activity view. */
internal class ReceiverPairingDialog(private val activity: Activity) {
    private var dialog: AlertDialog? = null

    fun show(deviceName: String, promptId: Int, respond: (Int, Boolean) -> Unit) {
        if (activity.isFinishing || activity.isDestroyed) {
            respond(promptId, false)
            return
        }
        dialog?.dismiss()
        var decided = false
        dialog = AlertDialog.Builder(activity)
            .setTitle("允许连接？")
            .setMessage("“$deviceName” 想连接到本机投屏。请核对设备后再允许。\n允许后将记住该设备。")
            .setCancelable(false)
            .setPositiveButton("允许") { _, _ ->
                if (!decided) { decided = true; respond(promptId, true) }
            }
            .setNegativeButton("拒绝") { _, _ ->
                if (!decided) { decided = true; respond(promptId, false) }
            }
            .show()
    }

    fun dismiss() {
        dialog?.dismiss()
        dialog = null
    }
}
