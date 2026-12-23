package com.example.track_pro

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class AppLockBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == Intent.ACTION_BOOT_COMPLETED) {
            AppLockMonitorService.syncServiceState(context)
        }
    }
}
