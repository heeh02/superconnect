package com.superconnect.receiver

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.provider.Settings

/** The notification belongs to one capture. A queued Stop from an older capture is harmless. */
internal object StandardProjectionNotification {
    const val STOP = "com.superconnect.receiver.standard.PROJECTION_STOP"
    const val HANDOFF = "handoff"
    private const val CHANNEL = "superconnect_standard_projection"
    private const val ID = 8601
    private const val NOTIFICATION_PERMISSION = 0x5c32

    fun start(service: Service, handoff: Long) {
        val manager = checkNotNull(service.getSystemService(NotificationManager::class.java))
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel(
            CHANNEL, "Superconnect 投屏", NotificationManager.IMPORTANCE_LOW,
        ))
        val open = PendingIntent.getActivity(
            service, 0, Intent(service, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            service, 0,
            Intent(service, StandardMediaProjectionService::class.java)
                .setAction(STOP)
                .setData(Uri.parse("superconnect://projection/stop/$handoff"))
                .putExtra(HANDOFF, handoff),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT,
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(service, CHANNEL)
            else @Suppress("DEPRECATION") Notification.Builder(service)
        builder.setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("Superconnect 正在共享屏幕")
            .setContentText("点按返回应用，或直接停止共享")
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(
                Icon.createWithResource(service, android.R.drawable.ic_media_pause),
                "停止共享", stop,
            ).build())
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        if (Build.VERSION.SDK_INT >= 29) service.startForeground(
            ID, builder.build(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
        ) else service.startForeground(ID, builder.build())
    }

    fun enabled(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        if (!manager.areNotificationsEnabled()) return false
        return Build.VERSION.SDK_INT < 26 ||
            manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    /** Optional, deliberately separate from screen-capture permission. */
    fun configure(context: Context) {
        val activity = context as? Activity ?: return
        if (Build.VERSION.SDK_INT >= 33 &&
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED) {
            val preferences = activity.getSharedPreferences("projection-notifications", Context.MODE_PRIVATE)
            if (!preferences.getBoolean("asked", false) ||
                activity.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)) {
                activity.requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION,
                )
                preferences.edit().putBoolean("asked", true).apply()
                return
            }
        }
        val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", context.packageName, null))
        val intent = if (Build.VERSION.SDK_INT >= 26) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        } else details
        runCatching { activity.startActivity(intent) }
            .recoverCatching { activity.startActivity(details) }
    }
}
