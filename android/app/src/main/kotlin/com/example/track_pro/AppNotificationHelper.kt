package com.example.track_pro

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat

object AppNotificationHelper {

    const val EXTRA_NAV_TARGET = "pvault_nav_target"
    const val EXTRA_DOC_ID = "pvault_doc_id"

    const val CHANNEL_UPLOADS_PROGRESS = "pvault_uploads_progress"
    const val CHANNEL_UPLOADS_ALERTS = "pvault_uploads_alerts"
    const val CHANNEL_DOWNLOADS_PROGRESS = "pvault_downloads_progress"
    const val CHANNEL_DOWNLOADS_ALERTS = "pvault_downloads_alerts"
    const val CHANNEL_BACKUPS_PROGRESS = "pvault_backups_progress"
    const val CHANNEL_BACKUPS_ALERTS = "pvault_backups_alerts"
    const val CHANNEL_APPLOCK_EVENTS = "pvault_applock_events"

    @Volatile
    private var channelsCreated = false

    fun ensureChannels(context: Context) {
        if (channelsCreated || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channels = listOf(
            NotificationChannel(
                CHANNEL_UPLOADS_PROGRESS,
                "Upload Progress",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Real-time file upload progress notifications"
                setShowBadge(false)
            },
            NotificationChannel(
                CHANNEL_UPLOADS_ALERTS,
                "Upload Alerts",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "Upload completion and failure alerts"
            },
            NotificationChannel(
                CHANNEL_DOWNLOADS_PROGRESS,
                "Download Progress",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Real-time file download progress notifications"
                setShowBadge(false)
            },
            NotificationChannel(
                CHANNEL_DOWNLOADS_ALERTS,
                "Download Alerts",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "Download completion and error alerts"
            },
            NotificationChannel(
                CHANNEL_BACKUPS_PROGRESS,
                "Backup & Restore Progress",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Ongoing backup and restore progress"
                setShowBadge(false)
            },
            NotificationChannel(
                CHANNEL_BACKUPS_ALERTS,
                "Backup & Restore Status",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "Backup started, completed, failed, and restore alerts"
            },
            NotificationChannel(
                CHANNEL_APPLOCK_EVENTS,
                "AppLock Security Events",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "Security notifications for AppLock protection and unlock events"
            },
        )
        for (ch in channels) {
            nm.createNotificationChannel(ch)
        }
        channelsCreated = true
    }

    fun canPostNotifications(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.POST_NOTIFICATIONS,
                ) != PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
        }
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            nm.areNotificationsEnabled()
        } else {
            true
        }
    }

    private fun buildTapPendingIntent(
        context: Context,
        notificationId: Int,
        navTarget: String,
        docId: Int?,
    ): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_NAV_TARGET, navTarget)
            if (docId != null && docId > 0) {
                putExtra(EXTRA_DOC_ID, docId)
            }
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        return PendingIntent.getActivity(context, notificationId, intent, flags)
    }

    private fun progressChannelForCategory(category: String): String = when (category) {
        "download" -> CHANNEL_DOWNLOADS_PROGRESS
        "backup" -> CHANNEL_BACKUPS_PROGRESS
        "applock" -> CHANNEL_APPLOCK_EVENTS
        else -> CHANNEL_UPLOADS_PROGRESS
    }

    private fun alertChannelForCategory(category: String): String = when (category) {
        "download" -> CHANNEL_DOWNLOADS_ALERTS
        "backup" -> CHANNEL_BACKUPS_ALERTS
        "applock" -> CHANNEL_APPLOCK_EVENTS
        else -> CHANNEL_UPLOADS_ALERTS
    }

    private fun iconForCategory(category: String, ongoing: Boolean): Int = when (category) {
        "download" -> if (ongoing) android.R.drawable.stat_sys_download else android.R.drawable.stat_sys_download_done
        "upload" -> if (ongoing) android.R.drawable.stat_sys_upload else android.R.drawable.stat_sys_upload_done
        "applock" -> android.R.drawable.ic_lock_lock
        else -> android.R.drawable.ic_popup_sync
    }

    fun showProgressNotification(
        context: Context,
        notificationId: Int,
        category: String,
        title: String,
        description: String,
        fileName: String?,
        status: String,
        progress: Int,
        maxProgress: Int,
        indeterminate: Boolean,
        navTarget: String,
    ) {
        if (!canPostNotifications(context)) return
        ensureChannels(context)
        val channelId = progressChannelForCategory(category)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val detailLines = buildString {
            if (!fileName.isNullOrBlank()) {
                append("File: ").append(fileName).append('\n')
            }
            append("Status: ").append(status)
            if (description.isNotBlank()) {
                append('\n').append(description)
            }
        }
        val compactLine = if (!fileName.isNullOrBlank()) {
            "$fileName • $status"
        } else {
            "$status • $description"
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }

        builder
            .setSmallIcon(iconForCategory(category, ongoing = true))
            .setContentTitle(title)
            .setContentText(compactLine)
            .setStyle(Notification.BigTextStyle().bigText(detailLines))
            .setSubText(status)
            .setProgress(maxProgress.coerceAtLeast(1), progress.coerceIn(0, maxProgress.coerceAtLeast(1)), indeterminate)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(buildTapPendingIntent(context, notificationId, navTarget, null))

        nm.notify(notificationId, builder.build())
    }

    fun showStatusNotification(
        context: Context,
        notificationId: Int,
        category: String,
        title: String,
        description: String,
        fileName: String?,
        status: String,
        navTarget: String,
        docId: Int? = null,
    ) {
        if (!canPostNotifications(context)) return
        ensureChannels(context)
        val channelId = alertChannelForCategory(category)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val detailLines = buildString {
            if (!fileName.isNullOrBlank()) {
                append("File: ").append(fileName).append('\n')
            }
            append("Status: ").append(status)
            if (description.isNotBlank()) {
                append('\n').append(description)
            }
        }
        val compactLine = if (!fileName.isNullOrBlank()) {
            "$fileName • $status"
        } else if (description.isNotBlank()) {
            description
        } else {
            status
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }

        builder
            .setSmallIcon(iconForCategory(category, ongoing = false))
            .setContentTitle(title)
            .setContentText(compactLine)
            .setStyle(Notification.BigTextStyle().bigText(detailLines))
            .setSubText(status)
            .setOngoing(false)
            .setAutoCancel(true)
            .setContentIntent(buildTapPendingIntent(context, notificationId, navTarget, docId))

        nm.notify(notificationId, builder.build())
    }

    fun cancel(context: Context, notificationId: Int) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(notificationId)
    }
}
