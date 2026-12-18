package com.safeher.safeher

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Re-arms the SOS shortcuts after the phone restarts or SafeHer updates. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_LOCKED_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> try {
                SosTriggerService.startFromSaved(context)
            } catch (_: Exception) {
                // Some OEMs refuse a foreground start here; the next app open re-arms.
            }
        }
    }
}
