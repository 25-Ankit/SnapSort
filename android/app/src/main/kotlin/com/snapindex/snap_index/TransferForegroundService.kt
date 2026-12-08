package com.snapindex.snap_index

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * Android [dataSync] foreground service for LAN/hotspot transfers.
 *
 * Dart owns the transfer itself; this service only guarantees the process
 * stays alive and renders a silent, progress-only notification with a
 * Cancel action. Selecting Cancel invokes [cancelListener], which MainActivity
 * forwards to Dart over an EventChannel.
 */
class TransferForegroundService : Service() {
    companion object {
        const val METHOD_CHANNEL = "com.snapindex.snap_index/transfer_foreground"
        const val CANCEL_CHANNEL = "com.snapindex.snap_index/transfer_cancel"

        const val ACTION_UPDATE = "com.snapindex.snap_index.transfer.UPDATE"
        const val ACTION_CANCEL = "com.snapindex.snap_index.transfer.CANCEL"

        const val EXTRA_TRANSFER_ID = "transfer_id"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_PROGRESS = "progress"
        const val EXTRA_MAX_PROGRESS = "max_progress"
        const val EXTRA_INDETERMINATE = "indeterminate"
        const val EXTRA_CANCELLABLE = "cancellable"

        /** Set by MainActivity while Dart is listening for cancellations. */
        var cancelListener: ((String) -> Unit)? = null

        private const val NOTIFICATION_ID = 2001
        private const val CHANNEL_ID = "snapsort_transfers"
    }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_CANCEL -> {
                val id = intent.getStringExtra(EXTRA_TRANSFER_ID).orEmpty()
                cancelListener?.invoke(id)
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            else -> {
                val id = intent?.getStringExtra(EXTRA_TRANSFER_ID).orEmpty()
                val title = intent?.getStringExtra(EXTRA_TITLE) ?: "SnapSort transfer"
                val text = intent?.getStringExtra(EXTRA_TEXT) ?: ""
                val progress = intent?.getIntExtra(EXTRA_PROGRESS, 0) ?: 0
                val maxProgress = intent?.getIntExtra(EXTRA_MAX_PROGRESS, 0) ?: 0
                val indeterminate =
                    intent?.getBooleanExtra(EXTRA_INDETERMINATE, false) ?: false
                val cancellable =
                    intent?.getBooleanExtra(EXTRA_CANCELLABLE, true) ?: true

                val notification = buildNotification(
                    id = id,
                    title = title,
                    text = text,
                    progress = progress,
                    maxProgress = maxProgress,
                    indeterminate = indeterminate,
                    cancellable = cancellable,
                )
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopForegroundCompat()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun buildNotification(
        id: String,
        title: String,
        text: String,
        progress: Int,
        maxProgress: Int,
        indeterminate: Boolean,
        cancellable: Boolean,
    ): Notification {
        val max = if (maxProgress > 0) maxProgress else 100
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_snapsort)
            .setContentTitle(title)
            .setContentText(text)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setProgress(
                max,
                progress.coerceIn(0, max),
                indeterminate || maxProgress <= 0,
            )

        if (cancellable) {
            val cancelIntent = Intent(this, TransferForegroundService::class.java).apply {
                action = ACTION_CANCEL
                putExtra(EXTRA_TRANSFER_ID, id)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    PendingIntent.FLAG_IMMUTABLE
                } else {
                    0
                })
            val pendingIntent = PendingIntent.getService(
                this,
                NOTIFICATION_ID,
                cancelIntent,
                flags,
            )
            builder.addAction(0, "Cancel", pendingIntent)
        }
        return builder.build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager =
                getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                CHANNEL_ID,
                "SnapSort transfers",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Silent progress for LAN and hotspot transfers"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }
}
